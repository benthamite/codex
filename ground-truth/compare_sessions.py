"""Compare an interactive Codex CLI session with a native Codex.el session.

The real clients receive the same loopback Responses stream. Render both PTYs
with Eat, including the cursor. See README.md for the prerequisites.
"""

import argparse
import difflib
import errno
import fcntl
import http.server
import json
import os
from pathlib import Path
import pty
import re
import select
import shutil
import struct
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
PROMPT = "Compare the output"
LONG_PROMPT = "Compare the output with a longer first message to check the title cutoff"
END = "End of comparison."
FOLLOW_UP = "Second visible reply."
ROWS = 96

CASES = {
    "commands": (
        ["ls sample.txt", "rg sample sample.txt", "cat sample.txt",
         "head -n 2 sample.txt", "true", "echo failure; exit 7",
         "seq 1 4", "seq 1 5", "seq 1 100", r"printf '%01000d\n' 1",
         "echo " + "abcdefghij " * 50],
        "## Results\n\n**Ready** with `sample.txt`.",
    ),
    "markdown": ([], r"""# Top

Intro **bold** and *italic* with [a site](https://example.org) and [sample](sample.txt).

- One
- Two
  - Nested
  - More

1. First
2. Next

> Quote
> continued

| Name | Value | Notes |
|:-----|------:|:-----:|
| alpha | 1 | `x` |
| **B** | 123 | longer |
| foo | 9 | A \| B |

A table below.

A | B
--- | ---
a | b
c | d

---

```text
- skip
a | b
--- | ---
```"""),
    "wide": ([], "| Red | Blue | Green |\n|---|---|---|\n| Name | "
             + "Longer text " * 12 + " | Details |\n| Other | "
             + "0123456789" * 15 + " | --- |"),
    "math": ([], r"""## A quantity

\[
\underbrace{vH}_{\text{First quantity}}
+
\underbrace{sS}_{\text{Second quantity}}
+
\underbrace{B}_{\text{Additional benefits}}
-
\underbrace{cC}_{\text{Direct cost}}
-
\underbrace{vT}_{\text{Time deducted}}
\]

- \(H\) is a number.
- \(v_i\) is another.

Inline \(a_1 + x^2 = c^3\). Normal *emphasis* and **bold**.


| Supported | Literal |
|---|---|
| \(\bar{x}_1\) | \(\unknown{x_i}\) |

\[\frac{1}{2} + \frac{2}{3}\]

`\(x_i\)` and $100 or $200."""),
    "reflow": ([], """## A comparison

- **The first example** is long enough to take two lines on a smaller terminal and one on a wide one.
- The other example should start after a gap only when the first item wraps.

| Which group handles the task? | What alternative would be displaced? | Would the result apply to the whole team? |
|---|---|---|
| An engineer who would otherwise have time for a separate project | New work | Yes, approximately |
| A colleague who would otherwise spend the time on another team | Existing work | Generally much less |
| An organisation paying for this work | Maintenance | Potentially much more |"""),
    "no-delta": ([], "Plain answer.\nNext line."),
    "long-title": ([], "Short reply."),
    "follow-up": ([], "## Top\n\nA [link](https://example.org) and **bold**."),
}


class Provider(http.server.BaseHTTPRequestHandler):
    """Send only the fixed read-only commands above, never request-derived code."""

    def log_message(self, *args):
        pass

    def do_POST(self):
        items = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["input"]
        commands, answer = CASES[self.server.case]
        index = sum(item.get("type") == "function_call_output" for item in items)
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def event(kind, **fields):
            data = json.dumps(dict(type="response." + kind, **fields))
            self.wfile.write(f"data: {data}\n\n".encode())

        prompt = PROMPT in str(items)
        second = self.server.case == "follow-up" and "draft?" in str(items)
        response_id = "r-next" if second else f"r{index}"
        event("created", response={"id": response_id})
        if prompt and index < len(commands):
            event("output_item.done", item=dict(
                type="function_call", name="exec_command", call_id=f"call_{index}",
                arguments=json.dumps(dict(cmd=commands[index]))))
        else:
            text = answer + "\n\n" + END if prompt else PROMPT
            if second:
                text = FOLLOW_UP
            msg = dict(id="m2" if second else "m1", type="message",
                       role="assistant", content=[])
            event("output_item.added", item=msg, output_index=0)
            if self.server.case != "no-delta":
                event("output_text.delta", item_id=msg["id"], content_index=0,
                      output_index=0, delta=text)
            msg["content"] = [dict(type="output_text", text=text)]
            event("output_item.done", item=msg, output_index=0)
        event("completed", response=dict(id=response_id, status="completed"))


START = """(progn
  (require 'codex)
  (setq codex-enable-hooks nil codex-program (getenv "TEST_CODEX")
        codex-hooks-config-path (expand-file-name "config.toml" (getenv "CODEX_HOME")))
  (switch-to-buffer
   (codex-start-session :directory default-directory :instance-name "comparison"
                        :terminal-backend 'app-server :initial-prompt (getenv "TEST_PROMPT"))))"""

# Eat treats LF as CR+LF. A raw terminal's LF preserves the column, like VT.
RENDER = r"""(progn
  (require 'eat)
  (dolist (file command-line-args-left)
    (with-temp-buffer
      (let ((term (eat-term-make (current-buffer) (point-min)))
            (data (with-temp-buffer
                    (let ((coding-system-for-read 'utf-8-unix)) (insert-file-contents file))
                    (subst-char-in-string ?\n ?\v (buffer-string)))))
        (eat-term-resize term (string-to-number (getenv "TEST_COLS"))
                         (string-to-number (getenv "TEST_ROWS")))
        (eat-term-process-output term data)
        (eat-term-redisplay term)
        (goto-char (eat-term-display-cursor term))
        (insert "▮")
        (write-region (point-min) (point-max) (concat file ".txt") nil 'silent))))
  (setq command-line-args-left nil))"""


def capture(argv, env, work, cols, native, server, files):
    """Run the provider and drain the terminal on the same thread."""
    pid, fd = pty.fork()
    if not pid:
        os.chdir(work)
        size = struct.pack("HHHH", ROWS, cols, 0, 0)
        fcntl.ioctl(0, termios.TIOCSWINSZ, size)
        os.execve(argv[0], argv, env)

    data = bytearray()

    def drain(seconds, until=None):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            ready, _, _ = select.select([fd, server], [], [], 0.05)
            if server in ready:
                server.handle_request()
            if fd in ready:
                try:
                    chunk = os.read(fd, 65536)
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
                    break
                if not chunk:
                    break
                data.extend(chunk)
                if server.background and not server.answered and b"]11;?" in data:
                    server.answered = True
                    channel = b"ffff" if server.background == "light" else b"0000"
                    os.write(fd, b"\x1b]11;rgb:" + b"/".join([channel] * 3) + b"\x1b\\")
                if b"\x1b[6n" in chunk:
                    os.write(fd, b"\x1b[1;1R")
                if until and until in data:
                    return
        if until:
            raise RuntimeError(f"{argv[0]} never displayed {until!r}: {data[-400:]!r}")

    try:
        drain(45, END.encode())
        drain(0.8)
        files[0].write_bytes(data)
        os.write(fd, b"draft?")
        drain(0.6)
        files[1].write_bytes(data)
        if server.case == "follow-up":
            os.write(fd, b"\r")
            drain(45, FOLLOW_UP.encode())
            drain(0.8)
            files[2].write_bytes(data)
        os.write(fd, b"\x18\x03" if native else b"\x03\x03")
        drain(0.3)
    finally:
        os.close(fd)
        os.waitpid(pid, 0)


def screen(file, draft):
    """Exclude editor chrome, preserving the entire session and its blank rows."""
    rows = [line.rstrip() for line in Path(str(file) + ".txt").read_text().splitlines()]
    try:
        start = next(i for i, line in enumerate(rows) if line.startswith("  >_ OpenAI Codex"))
        empty = "› ▮" if file.parent.name == "native" else "› ▮Ask Codex to do anything"
        cursor = rows.index("› draft?▮" if draft else empty)
        end = cursor + 3 if draft else rows.index("  ← for agents · ? for shortcuts", cursor) + 1
        if draft and end < len(rows) and rows[end].startswith("  "):
            end += 1
    except (StopIteration, ValueError) as exc:
        raise ValueError(f"Missing banner, cursor or hints in {file.name}\n" +
                         "\n".join(rows)) from exc
    body = "\n".join(rows[start:end])
    if END not in body or "› " + PROMPT not in body or "  Worked for " not in body:
        raise ValueError(f"Incomplete session in {file.name}\n{body}")
    if file.name == "second" and (FOLLOW_UP not in body or "› draft?" not in body):
        raise ValueError(f"Incomplete follow-up in {file.name}\n{body}")
    return re.sub(r"(?m)^  Worked for (?:\d+m )?<?\d+s • \d\d:\d\d$",
                  "  Worked for <duration> • <clock>", body).splitlines()


def run(args, native, root, work, server):
    name = "native" if native else "cli"
    home = root / name
    home.mkdir()
    (home / "config.toml").write_text(f"""model={json.dumps(args.model)}
model_reasoning_effort="medium"
approval_policy="never"
sandbox_mode="read-only"
check_for_update_on_startup=false
model_provider="fixture"
[model_providers.fixture]
name="fixture"
base_url="http://127.0.0.1:{server.server_port}/v1"
wire_api="responses"
[projects.{json.dumps(str(work))}]
trust_level="trusted"
""")
    # Terminal Emacs reserves one column for its continuation glyph.
    cols = args.cols + int(native)
    env = dict(HOME=str(root), CODEX_HOME=str(home), TERM="xterm-256color",
               PATH=os.environ["PATH"], LANG="en_US.UTF-8", TEST_CODEX=args.codex,
               TEST_PROMPT=LONG_PROMPT if server.case == "long-title" else PROMPT,
               TEST_COLS=str(cols), TEST_ROWS=str(ROWS))
    emacs = [args.emacs, "-Q", "--eval",
             "(setq load-prefer-newer t native-comp-jit-compilation nil)"]
    for package in ["codex", "transient/lisp", "inheritenv", "llama", "cond-let",
                    "markdown-mode", "compat", "emacs-eat"]:
        directory = ROOT if package == "codex" else args.sources / package
        emacs.extend(["-L", str(directory)])
    # A background daemon would outlive its temporary home.
    argv = ([emacs[0], "-nw", *emacs[1:], "--eval", START] if native else
            [args.codex, "--no-daemon", "--no-alt-screen", env["TEST_PROMPT"]])
    files = [home / "idle", home / "draft"]
    if server.case == "follow-up":
        files.append(home / "second")
    capture(argv, env, work, cols, native, server, files)
    subprocess.run(emacs + ["--batch", "--eval", RENDER, *files],
                   cwd=work, env=env, check=True, timeout=60)
    return {file.name: screen(file, file.name == "draft") for file in files}


def check_palette(args):
    """Read SGR colors before Eat strips them. Pair with the CLI palette ERT."""
    samples = {
        ">_ ": (26, 75), "Tip:": (124, 211), "GPT-6.3-Astra medium": (130, 223),
        "~/project": (28, 151), "# Top": (124, 211), "bold": (124, 211),
        "italic": (124, 211), "• ": (23, 116), "  > Quote": (126, 225),
        "   Name": (172, 223), "x": (28, 150),
    }
    for index, background in enumerate(("light", "dark")):
        with tempfile.TemporaryDirectory() as tmp, http.server.HTTPServer(
                ("127.0.0.1", 0), Provider) as server:
            server.case = "markdown"
            server.background, server.answered = background, False
            root = Path(tmp).resolve()
            work = root / "project"
            work.mkdir()
            run(args, False, root, work, server)
            raw = (root / "cli/idle").read_bytes().decode()
            for token, colors in samples.items():
                if f"\x1b[38;5;{colors[index]};49m{token}" not in raw:
                    raise ValueError(f"{background} CLI palette changed at {token!r}")
            if "\x1b[38;5;{};49m\x1b]8;;https://example.org".format((27, 111)[index]) not in raw:
                raise ValueError(f"{background} CLI link color changed")
            print(background, "CLI palette matches captured samples", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--codex", required=True, help="path to the official binary")
    parser.add_argument("--emacs", default="emacs")
    parser.add_argument("--sources", type=Path, default=ROOT.parent,
                        help="directory containing Elpaca dependency checkouts")
    parser.add_argument("--cols", type=int, default=100)
    parser.add_argument("--case", choices=CASES, action="append")
    parser.add_argument("--model", default="gpt-6.3-astra")
    parser.add_argument("--check-palette", action="store_true",
                        help="check the reference CLI light and dark colors at 100 columns")
    args = parser.parse_args()
    args.codex, args.emacs = shutil.which(args.codex), shutil.which(args.emacs)
    if not args.codex or not args.emacs or not shutil.which("rg"):
        parser.error("Codex, Emacs and rg must be executable")
    args.codex = os.path.abspath(args.codex)
    args.emacs = os.path.abspath(args.emacs)
    args.sources = args.sources.resolve()
    if args.check_palette:
        args.cols = 100
        check_palette(args)
        return 0
    failures = 0
    for case in args.case or CASES:
        with tempfile.TemporaryDirectory() as tmp, http.server.HTTPServer(
                ("127.0.0.1", 0), Provider) as server:
            server.case = case
            server.background = None
            root = Path(tmp).resolve()
            work = root / "project"
            work.mkdir()
            (work / "sample.txt").write_text("sample token\n")
            cli, native = [run(args, mode, root, work, server) for mode in (False, True)]
            for stage, expected in cli.items():
                actual = native[stage]
                # Check both intentional differences independently of the transcript.
                if stage != "draft":
                    expected[expected.index("› ▮Ask Codex to do anything")] = "› ▮"
                    print(case, stage, "native composer omits CLI placeholder")
                elif case == "long-title" and expected[-2].startswith("  GPT-"):
                    # This ASCII fixture overflows into the hint row in the CLI.
                    # Native keeps exactly the idle status line, even in a draft.
                    expected[-2:] = [cli["idle"][-2]]
                    print(case, stage, "native keeps idle status on one row")
                print(case, stage, len(expected), "rows",
                      "match" if actual == expected else "differ", flush=True)
                if expected != actual:
                    failures += 1
                    print("\n".join(difflib.unified_diff(
                        expected, actual, "CLI", "Codex.el", lineterm="")))
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
