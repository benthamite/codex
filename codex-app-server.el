;;; codex-app-server.el --- Native app-server backend for codex.el -*- lexical-binding: t; -*-

;; Copyright (C) 2026  Pablo Stafforini

;; This file is NOT part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:
;; Backend support for codex.el.

;;; Code:
(require 'cl-lib)
(require 'codex-math)
(require 'codex-math-tex)
(require 'face-remap)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'completion-preview nil t)

;;;; Forward declarations
(defvar codex-approval-policy)
(defvar codex--buffer-directory)
(defvar codex-default-images)
(defvar codex-full-auto)
(defvar codex-model)
(defvar codex-profile)
(defvar codex-program)
(defvar codex-process-environment-functions)
(defvar codex-reasoning-effort)
(defvar codex-skill-extra-roots)
(defvar codex-sandbox-mode)
(defvar codex-hooks-config-path)
(defvar codex--session-transcript-file)
(declare-function codex--buffer-name-for-directory "codex" (dir instance-name))
(declare-function codex--build-backend-switches "codex" (backend extra-switches))
(declare-function codex--directory "codex")
(declare-function codex--format-file-reference "codex"
                  (&optional file-name line-start line-end))
(declare-function codex--find-session-transcript "codex" (session-id))
(declare-function codex--launch-session "codex"
                  (dir backend buffer-name instance-name switches switch-after))
(declare-function codex--read-optional-string "codex" (prompt initial-input))
(declare-function codex--record-session-metadata "codex"
                  (&optional session-id transcript-file))
(declare-function codex--run-command-submitted-hook "codex" (&optional buffer))
(declare-function codex--session-instance-name "codex"
                  (dir &optional force-prompt))
(declare-function codex-cycle-permissions "codex")
(declare-function codex-fork "codex" (arg))
(declare-function codex-new-instance "codex" (&optional arg))
(declare-function codex-resume "codex" (arg))
(declare-function codex-select-buffer "codex")
(declare-function completion-preview--show "completion-preview")
(declare-function completion-preview-mode "completion-preview" (&optional arg))
(declare-function completion-preview-active-mode "completion-preview"
                  (&optional arg))
(defvar completion-preview-minimum-symbol-length)
(defvar completion-preview-commands)

;;;; Customization
(defgroup codex-app-server nil
  "Codex app-server backend specific settings."
  :group 'codex)

(defvar codex-app-server-turn-completed-hook nil
  "Hook run after an app-server turn becomes idle and before queued input.")

(defvar codex-app-server-notification-functions nil
  "Abnormal hook run for each app-server notification of this buffer's thread.
Each function is called in the session buffer with the notification's
METHOD, a string such as \"turn/plan/updated\", and its PARAMS alist,
after Codex has rendered it.  An error in a function is reported as a
message rather than interrupting the session.")


(defface codex-app-server-role-face
  '((t :inherit shadow))
  "Face for role labels in app-server Codex buffers."
  :group 'codex-app-server)

(defface codex-app-server-user-face
  '((((class color) (background dark)) :background "#262626" :extend t)
    (((class color) (background light)) :background "#ffffff" :extend t)
    (t :inherit highlight :extend t))
  "Face for submitted user messages and their padding."
  :group 'codex-app-server)

(defface codex-app-server-accent-face
  '((((class color) (background dark)) :foreground "#ff87af")
    (((class color) (background light)) :foreground "#af0000")
    (t :inherit font-lock-keyword-face))
  "Face for the startup tip and Markdown emphasis."
  :group 'codex-app-server)

(defface codex-app-server-model-face
  '((((class color) (background dark)) :foreground "#ffd7af")
    (((class color) (background light)) :foreground "#af5f00")
    (t :inherit font-lock-type-face))
  "Face for the active model, reasoning settings and minor headings."
  :group 'codex-app-server)

(defface codex-app-server-directory-face
  '((((class color) (background dark)) :foreground "#afd7af")
    (((class color) (background light)) :foreground "#008700")
    (t :inherit font-lock-string-face))
  "Face for the directory below the composer."
  :group 'codex-app-server)

(defface codex-app-server-list-face
  '((((class color) (background dark)) :foreground "#87d7d7")
    (((class color) (background light)) :foreground "#005f5f")
    (t :inherit font-lock-builtin-face))
  "Face for Markdown list markers."
  :group 'codex-app-server)

(defface codex-app-server-status-face
  '((t :inherit shadow))
  "Face for status lines in app-server Codex buffers."
  :group 'codex-app-server)

(defface codex-app-server-header-face
  '((t :inherit shadow))
  "Face for the session header in app-server Codex buffers."
  :group 'codex-app-server)

(defface codex-app-server-heading-face
  '((((class color) (background dark)) :foreground "#ffaf87" :weight bold)
    (((class color) (background light)) :foreground "#d70000" :weight bold)
    (t :inherit bold))
  "Face for Markdown headings in app-server Codex buffers."
  :group 'codex-app-server)

(defface codex-app-server-code-face
  '((((class color) (background dark)) :foreground "#afd787" :underline t)
    (((class color) (background light)) :foreground "#008700" :underline t)
    (t :underline t))
  "Face for Markdown code in app-server Codex buffers."
  :group 'codex-app-server)

(defface codex-app-server-command-face
  '((((class color) (background dark)) :foreground "#5fafff")
    (((class color) (background light)) :foreground "#005fd7")
    (t :inherit font-lock-builtin-face))
  "Face for command lines in app-server Codex buffers."
  :group 'codex-app-server)

(defface codex-app-server-title-face
  '((((class color) (background dark)) :foreground "#ffafaf")
    (((class color) (background light)) :foreground "#af0000")
    (t :inherit default))
  "Face for the conversation title in the composer."
  :group 'codex-app-server)

(defface codex-app-server-link-face
  '((((class color) (background dark)) :foreground "#87afff" :underline t)
    (((class color) (background light)) :foreground "#005fff" :underline t)
    (t :inherit default :underline t))
  "Face for links in Markdown replies."
  :group 'codex-app-server)

(defface codex-app-server-quote-face
  '((((class color) (background dark)) :foreground "#ffd7ff")
    (((class color) (background light)) :foreground "#af0087")
    (t :inherit default))
  "Face for quoted paragraphs."
  :group 'codex-app-server)

(defface codex-app-server-table-header-face
  '((((class color) (background dark)) :foreground "#ffd7af" :weight bold)
    (((class color) (background light)) :foreground "#d78700" :weight bold)
    (t :inherit default :weight bold))
  "Face for table column labels."
  :group 'codex-app-server)

(defface codex-app-server-executable-face
  '((((class color) (background dark)) :foreground "#89b4fa")
    (((class color) (background light)) :foreground "#1e66f5")
    (t :inherit default))
  "Face for the executable in a completed command."
  :group 'codex-app-server)

(defface codex-app-server-argument-face
  '((((class color) (background dark)) :foreground "#cdd6f4")
    (((class color) (background light)) :foreground "#4c4f69")
    (t :inherit default))
  "Face for arguments in a completed command."
  :group 'codex-app-server)

(defface codex-app-server-reasoning-face
  '((t :inherit (shadow italic)))
  "Face for reasoning summaries in app-server Codex buffers."
  :group 'codex-app-server)

(defcustom codex-app-server-listen-url "stdio://"
  "Transport URL passed to `codex app-server --listen'."
  :type 'string
  :group 'codex-app-server)

(defcustom codex-app-server-program-switches nil
  "List of extra CLI flags to pass to `codex app-server'."
  :type '(repeat string)
  :group 'codex-app-server)

(defcustom codex-app-server-prompt-string "\n› "
  "Prompt shown before the editable input region in app-server buffers.
The string marks where typed input begins; output renders above it."
  :type 'string
  :group 'codex-app-server)

(defcustom codex-app-server-render-markdown t
  "Whether to render Markdown in app-server assistant messages.
When non-nil and `markdown-mode' is available, completed assistant
messages are rendered with Markdown faces and hidden markup.  Otherwise
a lightweight built-in highlighter is used."
  :type 'boolean
  :group 'codex-app-server)

(defcustom codex-app-server-math-renderer 'auto
  "How to display math inside Markdown replies.
The default, `auto', uses local LaTeX and dvisvgm in graphical frames,
and Unicode in text terminals.  Select `unicode' for text everywhere or
`source' to keep the original notation.  Typesetting failures leave
source intact with an explanation on hover."
  :type '(choice (const auto) (const unicode) (const source))
  :group 'codex-app-server)

(defcustom codex-app-server-max-command-output-lines 3
  "Number of wrapped output rows shown before folding a command result.
Use `codex-app-server-expand-output' to view the full result."
  :type 'integer
  :group 'codex-app-server)

(defcustom codex-app-server-show-hooks nil
  "Whether to render lifecycle hook events in app-server buffers.
When non-nil, `hook/started' and `hook/completed' events are shown as
dimmed status lines, like the Codex CLI hook log.  Off by default
because per-tool hooks can be frequent."
  :type 'boolean
  :group 'codex-app-server)

(defcustom codex-app-server-skill-directories
  (let ((home (or (getenv "CODEX_HOME") (expand-file-name "~/.codex"))))
    (mapcar (lambda (dir) (expand-file-name dir home))
            '("skills" "plugins/cache" "vendor_imports/skills/skills"
              ".tmp/plugins/plugins")))
  "Directories searched for Codex skills used by `$' completion."
  :type '(repeat directory)
  :group 'codex-app-server)

;;;; Internal state variables
(defvar-local codex--app-server-process nil
  "App-server process associated with the current Codex buffer.")

(defvar-local codex--app-server-stderr-buffer nil
  "Hidden buffer receiving app-server standard error output.")

(defvar-local codex--app-server-pending-output nil
  "Reverse-order chunks of the incomplete trailing app-server JSON line.")

(defvar-local codex--app-server-pending-lines nil
  "Complete app-server JSON lines not yet dispatched, oldest first.")

(defvar-local codex--app-server-next-request-id 0
  "Next JSON-RPC request id for the current app-server buffer.")

(defvar-local codex--app-server-pending-requests nil
  "Hash table mapping app-server request ids to callbacks.")

(defvar-local codex--app-server-question-queue nil
  "Queued tool question request messages.")

(defvar-local codex--app-server-question-queue-timer nil
  "Timer waiting to display the next tool question.")

(defvar-local codex--app-server-question-active nil
  "Mutable context of the active tool question request.")

(defvar-local codex--app-server-question-canceled-turns nil
  "Thread and turn pairs whose tool questions were interrupted.")

(defvar codex--app-server-question-context nil
  "Dynamically bound tool question context, also local to its minibuffers.")

(defvar codex--app-server-question-notes nil
  "Dynamically bound optional notes for the question being answered.")

(defvar-local codex--app-server-thread-id nil
  "Current app-server thread id.")

(defvar-local codex--app-server-direct-input-p t
  "Non-nil when the current app-server thread accepts direct input.")

(defvar-local codex--app-server-user-agent nil
  "User agent string reported by the app-server initialize response.")

(defvar-local codex--app-server-output-marker nil
  "Marker before the input prompt where app-server output is inserted.")

(defvar-local codex--app-server-input-marker nil
  "Marker at the start of the editable app-server input region.")

(defvar-local codex--app-server-header-metadata nil
  "Transcript settings captured at thread startup.")

(defvar-local codex--app-server-thread-title nil
  "Display name or first prompt preview of this thread.")

(defvar-local codex--app-server-footer-empty nil
  "Whether the displayed footer was drawn for an empty composer.")

(defvar-local codex--app-server-footer-width nil
  "Usable width used for the most recent footer.")

(defvar-local codex--app-server-shortcuts nil
  "Overlay showing the shortcut legend above the composer.")

(defvar-local codex--app-server-footer nil
  "Overlay displaying composer status after the editable input.")

(defvar-local codex--app-server-input-decoration-start nil
  "Marker at the start of app-server input composer decoration.")

(defvar-local codex--app-server-input-decoration-end nil
  "Marker at the end of app-server input composer decoration.")

(defvar-local codex--app-server-prediction-turn nil
  "Last completed turn eligible for a native prediction.")

(defvar-local codex--app-server-prediction nil
  "Native predicted follow-up for the empty composer.")

(defvar-local codex--app-server-completion-preview-face-cookies nil
  "Face-remap cookies for app-server completion preview faces.")

(defvar-local codex--app-server-current-turn-id nil
  "Current app-server turn id.")

(defvar-local codex--app-server-verifications nil
  "Pending identity verifications, keyed by thread and server request id.")

(defvar codex--app-server-verification-prompt-active nil
  "Non-nil while a native identity verification prompt is reading a choice.")

(defvar-local codex--app-server-account nil
  "Active account as reported by `account/read'.
An alist with `type', `email', and `planType', or nil when no usable
account is known because it has not been read, the read failed, or the
user is logged out.")

(defvar-local codex--app-server-turn-diff nil
  "Cumulative diff of agent changes reported by `turn/diff/updated'.
Covers only what the agent changed, unlike the working-tree git diff.
Reset when a new turn starts.")

(defvar-local codex--app-server-remote-control-status nil
  "Remote-control connection status last reported by the app server.
One of \"disabled\", \"connecting\", \"connected\", \"errored\", or nil
before the server has reported.")

(defvar-local codex--app-server-turn-active-p nil
  "Whether the current app-server thread has an active turn.")

(defvar-local codex--app-server-turn-start-pending-p nil
  "Whether a `turn/start' request is awaiting its response.")

(defvar-local codex--app-server-agent-items nil
  "Hash table of rendered app-server agent message items.")

(defvar-local codex--app-server-command-items nil
  "Hash table of rendered app-server command output items.")

(defvar-local codex--app-server-running-commands nil
  "Alist of current command item ids and their temporary preview strings.")

(defvar-local codex--app-server-terminal-names nil
  "Hash table mapping command item id to the command it ran.
Used to name a background terminal when rendering stdin sent to it, since
`item/commandExecution/terminalInteraction' carries only a process id.")

(defvar-local codex--app-server-reasoning-items nil
  "Hash table of rendered app-server reasoning items.")

(defvar-local codex--app-server-md-render-timer nil
  "Throttle timer for streaming Markdown rendering, or nil.")

(defvar-local codex--app-server-full-outputs nil
  "Hash table mapping item ids to full (unfolded) command output.")

(defvar-local codex--app-server-command-blocks nil
  "Command previews in reverse order as (START END ITEM) marker records.")

(defvar-local codex--app-server-explore-files nil
  "File names listed in the currently open `Explored' block.")

(defvar-local codex--app-server-explore-start nil
  "Marker at the start of the open `Explored' block's `└ Read' line.")

(defvar-local codex--app-server-explore-end nil
  "Marker at the end of the open `Explored' block's `└ Read' line.")

(defvar-local codex--app-server-pending-images nil
  "Image file paths to attach to the next app-server turn input.")

(defvar-local codex--app-server-owned-image-files nil
  "Clipboard image temp files owned by this app-server buffer.")

(defvar-local codex--app-server-active-owned-image-files nil
  "Owned image files accepted for the current app-server turn.")

(defvar-local codex--app-server-pending-mentions nil
  "Alist of (NAME . PATH) file mentions to attach to the next turn input.")

(defvar-local codex--app-server-realtime-segments nil
  "Alist of speaker roles and unfinished transcript boundary markers.")

(defvar-local codex--app-server-history-loading-p nil
  "Non-nil while resumed or forked history is being loaded.")

(defvar-local codex--app-server-input-history nil
  "Most-recent-first list of prompts submitted from this buffer.")

(defvar-local codex--app-server-input-history-index nil
  "Current index into `codex--app-server-input-history' while navigating.")

(defvar-local codex--app-server-compose-target nil
  "Codex buffer that a compose buffer sends its prompt back to.")

(defvar-local codex--app-server-startup-submissions nil
  "Submission plists waiting for app-server thread startup.
Each plist has `:text', `:images', `:mentions', and `:owned-images'
keys; see `codex--app-server-take-submission'.")

(defvar-local codex--app-server-deferred-resume-prompt nil
  "Initial prompt held until a resumed thread reports input capability.")

(defvar-local codex--app-server-queued-turn-inputs nil
  "Submission plists queued with Tab until the active turn completes.
Each plist has `:text', `:images', `:mentions', and `:owned-images'
keys; see `codex--app-server-take-submission'.")

(defvar-local codex--app-server-queue-start nil
  "Marker at the start of the rendered queued-inputs block.")

(defvar-local codex--app-server-queue-end nil
  "Marker at the end of the rendered queued-inputs block.")

(defvar-local codex--app-server-plan-start nil
  "Marker at the start of the rendered turn-plan checklist.")

(defvar-local codex--app-server-plan-end nil
  "Marker at the end of the rendered turn-plan checklist.")

(defvar-local codex--app-server-turn-start-time nil
  "Float time when the active app-server turn started.")

(defvar-local codex--app-server-token-usage nil
  "Total token count reported for the current app-server thread.")

(defvar-local codex--app-server-rate-limit nil
  "Primary rate-limit usage percent reported for the current thread.")

(defvar-local codex--app-server-weekly-rate-limit nil
  "Secondary weekly rate-limit usage percent reported for the current thread.")

(defvar-local codex--app-server-status-timer nil
  "Repeating timer that refreshes the app-server status while working.")

(defvar-local codex--app-server-status-overlay nil
  "Overlay showing the in-buffer working status line above the prompt.")

(defvar-local codex--app-server-startup-overlay nil
  "Overlay showing that the app server has not yet written to the buffer.")

(defvar-local codex--app-server-mcp-statuses nil
  "Alist of MCP server names to startup statuses for the current thread.")

(defvar-local codex--app-server-mcp-start-time nil
  "Float time when MCP server startup progress began.")

(defvar-local codex--app-server-last-agent-message nil
  "Text of the most recent completed assistant message.")

(defvar-local codex-app-server-fast-mode nil
  "Fast mode this session's thread starts with: `on', `off' or nil.
With nil it is left to the server's configuration.  Set it in the
session's buffer before the thread starts; `/fast' changes it later.")

(defvar-local codex--app-server-service-tier nil
  "Confirmed thread tier, `default' for standard speed, or nil if unknown.")

(defvar-local codex--app-server-current-model-id nil
  "Model id currently selected for this app-server thread.")

(defvar-local codex--app-server-current-reasoning-effort nil
  "Reasoning effort currently selected for this app-server thread.")

(defvar-local codex--app-server-collaboration-mode nil
  "Selected collaboration mode, or nil until its state is known.")

(defvar-local codex--app-server-default-effort nil
  "Non-Plan reasoning effort retained while a collaboration mode is selected.")

(defvar-local codex--app-server-mode-change-pending-p nil
  "Whether collaboration-mode discovery or selection is outstanding.")

(defvar-local codex--app-server-model-cache nil
  "Models most recently returned by `model/list'.")

(defvar-local codex--app-server-model-list-request-p nil
  "Whether a `model/list' request is currently outstanding.")

(defvar-local codex--app-server-pending-reasoning-steps nil
  "Reasoning-step deltas waiting for current model metadata.")

(defvar-local codex--app-server-reasoning-waiting-submissions nil
  "Submissions held until pending reasoning steps have applied.")

(defvar-local codex--app-server-mention-rows nil
  "Cached `$' menu rows, each pairing an identifier with its annotation.")

(defvar codex--app-server-skill-cache nil
  "Cached list of Codex skill names for app-server completion.")

(defvar codex--app-server-skill-cache-key nil
  "Directory state key for `codex--app-server-skill-cache'.")

(defvar codex--app-server-pending-startup-action 'start
  "Startup action for the next app-server session.
One of `start', `resume', `resume-session', `fork', `fork-session', or
`edit-prompt'.
`resume' and `fork' prompt for a thread; `resume-session' and
`fork-session' act on a known session id.")

(defvar-local codex--app-server-startup-action 'start
  "Startup action for this app-server buffer.
One of `start', `resume', `resume-session', `fork', `fork-session', or
`edit-prompt'.
`resume' and `fork' prompt for a thread; `resume-session' and
`fork-session' act on a known session id.")

(defvar codex--app-server-pending-startup-session-id nil
  "Session id for the next app-server resume-by-id startup.")

(defvar-local codex--app-server-startup-session-id nil
  "Session id for this app-server resume-by-id startup.")

(defvar-local codex--app-server-effective-permissions nil
  "Effective approval, reviewer, profile, and sandbox settings from the server.")

(defvar-local codex--app-server-launch-origin nil
  "In-memory program, switches, environment, and listener used at launch.
This may contain private environment values; never serialize or display it.")

(defvar codex--app-server-pending-edit nil
  "Prompt-edit specification for the next app-server launch.")

(defvar-local codex--app-server-startup-edit nil
  "Prompt-edit specification being prepared in this new buffer.")

(defvar-local codex--app-server-edit-selection nil
  "Unique token for an outstanding previous-prompt selection.")

(defvar-local codex--app-server-edit-literal-p nil
  "Whether the restored previous prompt is awaiting literal submission.")

;;;;; app-server backend implementation

(declare-function gfm-mode "markdown-mode")
(declare-function markdown-code-block-at-point-p "markdown-mode" (&optional pos))
(declare-function markdown-inline-code-at-pos-p "markdown-mode" (pos))
(declare-function markdown-link-at-pos "markdown-mode" (pos))
(declare-function evil-local-mode "evil-core")
(declare-function viper-mode "viper")
(defvar markdown-hide-markup)
(defvar markdown-regex-escape)
(defvar markdown-regex-declarative-metadata)
(defvar markdown-regex-pandoc-metadata)

(defconst codex--app-server-math-open
  (regexp-opt
   (append '("\\[" "\\(" "$$" "$")
           (mapcar (lambda (name) (format "\\begin{%s}" name))
                   (append codex--tex-environments
                           (mapcar #'car codex--tex-displays)
                           (mapcar (lambda (env) (concat (car env) "*"))
                                   codex--tex-displays)))))
  "Delimiters recognized before Markdown interprets math as emphasis.")

(defconst codex--app-server-markdown-escape-regexp
  "\\(\\\\\\)[]!\"#$%&'()*+,./:;<=>?@[\\^_`{|}~-]"
  "Regexp matching a CommonMark backslash escape, group 1 being the backslash.
The Codex CLI renders Markdown with pulldown-cmark, where a backslash only
escapes ASCII punctuation: the one before a bracket is dropped, while
`\\Delta' keeps its backslash.  `markdown-mode' hides the backslash before
any character, which would strip LaTeX commands such as `\\Delta' down to
`Delta'.")

(defvar codex-app-server-mode-map (make-sparse-keymap)
  "Keymap for `codex-app-server-mode'.
Most bindings are installed dynamically by `codex--term-setup-keymap',
since they depend on `codex-newline-keybinding-style' and are shared with
the terminal backends.")

(define-key codex-app-server-mode-map (kbd "C-c C-l") #'codex-app-server-ace-link)

(defvar ace-link-major-mode-actions)
(defvar avy-action)
(declare-function avy-process "avy" (candidates &optional overlay-fn cleanup-fn))
(declare-function markdown-follow-thing-at-point "markdown-mode" (arg))

(with-eval-after-load 'ace-link
  (add-to-list 'ace-link-major-mode-actions
               '(codex-app-server-ace-link codex-app-server-mode)))

(defun codex-app-server-ace-link ()
  "Use ace-link to follow a visible Markdown link in the selected window."
  (interactive)
  (unless (require 'ace-link nil t)
    (user-error "Install ace-link to select a visible link"))
  (let ((links (codex--app-server-visible-links (window-start) (window-end nil t)))
        (avy-action nil))
    (unless links (user-error "No visible links"))
    (let ((pos (avy-process links)))
      (when (numberp pos)
        (goto-char pos)
        (markdown-follow-thing-at-point nil)))))

(defun codex--app-server-visible-links (start end)
  "Return one visible position per rendered link between START and END."
  (let ((pos start) links)
    (while (< pos end)
      (let ((map (get-text-property pos 'keymap)))
        (when (and map (eq (lookup-key map [return]) #'markdown-follow-thing-at-point)
                   (not (invisible-p pos)))
          (push pos links)))
      (setq pos (next-single-property-change pos 'keymap nil end)))
    (nreverse links)))

(define-derived-mode codex-app-server-mode fundamental-mode "Codex"
  "Major mode for Codex app-server session buffers."
  (add-hook 'completion-at-point-functions
            #'codex--app-server-completion-at-point nil t)
  (codex--app-server-enable-completion-preview))

(defconst codex--app-server-bullet "• "
  "Prefix the Codex CLI shows before agent output items.")

(defconst codex--app-server-user-prefix "› "
  "Prefix the Codex CLI shows before user messages.")

(cl-defmethod codex--term-make ((_backend (eql app-server)) buffer-name
                                program &optional switches)
  "Create an app-server Codex buffer named BUFFER-NAME.
PROGRAM is the Codex executable.  SWITCHES are app-server CLI
arguments."
  (let* ((buffer (get-buffer-create buffer-name))
         (stderr-buffer (generate-new-buffer
                         (format " %s stderr"
                                 (string-trim buffer-name "\\*"))))
         (origin (list :program (or (executable-find program) program)
                       :switches (copy-tree switches)
                       :environment (copy-sequence process-environment)
                       :exec-path (copy-sequence exec-path)
                       :listen codex-app-server-listen-url))
         (command (append (list program "app-server"
                                "--listen" codex-app-server-listen-url)
                          switches)))
    (with-current-buffer buffer
      (codex--app-server-dismiss-verifications t)
      (when (bound-and-true-p codex--app-server-owned-image-files)
        (codex--app-server-cleanup-owned-image-files))
      (when (bound-and-true-p codex--app-server-stderr-buffer)
        (codex--app-server-kill-stderr-buffer
         codex--app-server-stderr-buffer))
      (codex-app-server-mode)
      (setq-local codex--app-server-launch-origin origin)
      (let ((inhibit-read-only t))
        (erase-buffer))
      (setq-local codex--app-server-pending-output nil
                  codex--app-server-pending-lines nil)
      (setq-local codex--app-server-stderr-buffer stderr-buffer)
      (setq-local codex--app-server-output-marker nil)
      (setq-local codex--app-server-input-marker nil)
      (setq-local codex--app-server-input-decoration-start nil)
      (setq-local codex--app-server-input-decoration-end nil)
      (codex--app-server-clear-prediction)
      (setq-local codex--app-server-queued-turn-inputs nil)
      (setq-local codex--app-server-turn-start-pending-p nil)
      (setq-local codex--app-server-token-usage nil)
      (setq-local codex--app-server-rate-limit nil)
      (setq-local codex--app-server-weekly-rate-limit nil)
      (setq-local codex--app-server-mcp-statuses nil)
      (setq-local codex--app-server-mcp-start-time nil)
      (setq-local codex--app-server-plan-start nil)
      (setq-local codex--app-server-plan-end nil)
      (setq-local codex--app-server-queue-start nil)
      (setq-local codex--app-server-queue-end nil)
      (setq-local codex--app-server-command-blocks nil)
      (setq-local codex--app-server-explore-files nil)
      (setq-local codex--app-server-explore-start nil)
      (setq-local codex--app-server-explore-end nil)
      (setq-local codex--app-server-next-request-id 0)
      (setq-local codex--app-server-pending-requests
                  (make-hash-table :test 'equal))
      (setq-local codex--app-server-agent-items
                  (make-hash-table :test 'equal))
      (setq-local codex--app-server-command-items
                  (make-hash-table :test 'equal))
      (setq-local codex--app-server-reasoning-items
                  (make-hash-table :test 'equal))
      (setq-local codex--app-server-full-outputs
                  (make-hash-table :test 'equal))
      (setq-local codex--app-server-terminal-names
                  (make-hash-table :test 'equal)))
    (let ((process
           (make-process :name (string-trim buffer-name "\\*")
                         :buffer buffer
                         :command command
                         :connection-type 'pipe
                         :coding 'utf-8-emacs
                         :stderr stderr-buffer
                         :filter #'codex--app-server-process-filter
                         :sentinel #'codex--app-server-process-sentinel)))
      (with-current-buffer buffer
        (setq-local codex--app-server-process process))
      buffer)))

(cl-defmethod codex--term-send-string ((_backend (eql app-server)) string)
  "Send STRING to the app-server Codex backend."
  (codex--app-server-submit-command string))

(cl-defmethod codex--term-send-action ((_backend (eql app-server)) action
                                       &optional payload)
  "Send ACTION with optional PAYLOAD to the app-server backend."
  (pcase action
    (:string (codex--app-server-submit-command payload))
    (:return (codex--app-server-send-input))
    (:tab (codex--app-server-complete-or-queue))
    (:escape (if codex--app-server-shortcuts
                 (codex-app-server-toggle-shortcuts)
               (codex--app-server-interrupt-turn)))
    (:newline (newline))
    (:redraw (recenter -1))
    (_ (message "Codex app-server backend does not use TUI action %S"
                action))))

(cl-defmethod codex--term-submit-command ((_backend (eql app-server)) command)
  "Submit COMMAND through the app-server Codex backend."
  (codex--app-server-submit-command command))

(cl-defmethod codex--term-kill-process ((_backend (eql app-server)) buffer)
  "Kill the app-server process in BUFFER."
  (with-current-buffer buffer
    (codex--app-server-dismiss-verifications t)
    (when (process-live-p codex--app-server-process)
      (delete-process codex--app-server-process))
    (kill-buffer buffer)))

(cl-defmethod codex--term-read-only-mode ((_backend (eql app-server)))
  "Switch the app-server buffer to read-only mode."
  (read-only-mode 1))

(cl-defmethod codex--term-interactive-mode ((_backend (eql app-server)))
  "Switch the app-server buffer out of read-only mode."
  (read-only-mode -1))

(cl-defmethod codex--term-in-read-only-p ((_backend (eql app-server)))
  "Return non-nil when the app-server buffer is read-only."
  buffer-read-only)

(cl-defmethod codex--term-configure ((_backend (eql app-server)))
  "Configure the app-server backend in the current buffer."
  (setq-local truncate-lines nil)
  (setq-local word-wrap t)
  (setq-local mode-line-process '(:eval (codex--app-server-mode-line)))
  (setq-local codex--app-server-startup-action
              codex--app-server-pending-startup-action)
  (setq-local codex--app-server-startup-session-id
              codex--app-server-pending-startup-session-id)
  (setq-local codex--app-server-startup-edit codex--app-server-pending-edit)
  (when codex--app-server-startup-edit
    (setq-local codex--app-server-history-loading-p t))
  (setq-local codex--app-server-direct-input-p
              (if (memq codex--app-server-startup-action
                        '(resume resume-session fork fork-session edit-prompt))
                  'unknown
                t))
  (setq-local codex--app-server-pending-images
              (mapcar #'expand-file-name codex-default-images))
  (setq-local codex--app-server-owned-image-files nil)
  (setq-local codex--app-server-active-owned-image-files nil)
  (setq-local codex--app-server-pending-mentions nil)
  (codex--app-server-show-startup-overlay)
  (codex--app-server-send-initialize))

(defun codex--app-server-show-startup-overlay ()
  "Show a starting line until the app server first writes to the buffer.
A first start in a new `CODEX_HOME' can take minutes before the app
server answers, and an empty buffer would look like a hang."
  (setq codex--app-server-startup-overlay (make-overlay (point-min) (point-min)))
  (overlay-put codex--app-server-startup-overlay 'before-string
               (propertize "• Starting Codex app server…\n"
                           'face 'codex-app-server-status-face))
  (add-hook 'after-change-functions
            #'codex--app-server-remove-startup-overlay nil t))

(defun codex--app-server-remove-startup-overlay (&rest _)
  "Remove the starting line shown before the app server first writes."
  (remove-hook 'after-change-functions
               #'codex--app-server-remove-startup-overlay t)
  (when (overlayp codex--app-server-startup-overlay)
    (delete-overlay codex--app-server-startup-overlay))
  (setq codex--app-server-startup-overlay nil))

(cl-defmethod codex--term-customize-faces ((_backend (eql app-server)))
  "Apply face customizations for the app-server backend.")

(cl-defmethod codex--term-get-adjust-process-window-size-fn
  ((_backend (eql app-server)))
  "Return nil because app-server buffers do not resize a terminal."
  nil)

(cl-defmethod codex--term-post-start ((_backend (eql app-server)))
  "Run app-server specific post-start setup.")

(cl-defmethod codex--term-cleanup ((_backend (eql app-server)))
  "Clean up app-server buffer-local state."
  (codex--app-server-dismiss-verifications t)
  (codex--app-server-dismiss-questions)
  (codex--app-server-cancel-markdown-render)
  (codex--app-server-stop-status-timer)
  (codex--app-server-clear-prediction)
  (codex--app-server-remove-status-overlay)
  (codex--app-server-remove-startup-overlay)
  (codex--app-server-cleanup-owned-image-files)
  (codex--app-server-kill-stderr-buffer codex--app-server-stderr-buffer)
  (setq-local codex--app-server-stderr-buffer nil))

(defun codex--app-server-kill-stderr-buffer (buffer)
  "Kill app-server stderr BUFFER without process prompts."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* ((process (get-buffer-process buffer)))
        (when (process-live-p process)
          (delete-process process)))
      (let ((kill-buffer-query-functions nil))
        (kill-buffer buffer)))))

(defun codex--app-server-process-filter (process output)
  "Handle newline-delimited app-server OUTPUT from PROCESS.
Keep an incomplete frame as chunks, scanning only newly received text."
  (save-match-data
    (when-let* ((buffer (process-buffer process)))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (when (eq process codex--app-server-process)
            (codex--app-server-queue-output output)
            (codex--app-server-drain-lines)))))))

(defun codex--app-server-queue-output (output)
  "Queue the complete JSON lines that OUTPUT finishes in the current buffer.
Text after the last newline in OUTPUT stays pending as an unassembled chunk."
  (let ((start 0)
        end lines)
    (while (setq end (string-search "\n" output start))
      (let ((line (apply #'concat
                         (nreverse (cons (substring output start end)
                                         codex--app-server-pending-output)))))
        (setq codex--app-server-pending-output nil)
        (unless (string-empty-p line)
          (push line lines)))
      (setq start (1+ end)))
    (when (< start (length output))
      (push (if (zerop start) output (substring output start))
            codex--app-server-pending-output))
    (setq codex--app-server-pending-lines
          (nconc codex--app-server-pending-lines (nreverse lines)))))

(defun codex--app-server-drain-lines ()
  "Dispatch the queued app-server JSON lines of the current buffer in order.
Each line leaves the queue before its handler runs, so a handler that exits
non-locally loses no later line, and a filter call made while a handler waits
continues with the next line.  Stop when a handler kills the buffer or
replaces its app-server process."
  (let ((buffer (current-buffer))
        (process codex--app-server-process))
    (while (and (buffer-live-p buffer)
                (eq process
                    (buffer-local-value 'codex--app-server-process buffer))
                (buffer-local-value 'codex--app-server-pending-lines buffer))
      (with-current-buffer buffer
        (codex--app-server-handle-line
         (pop codex--app-server-pending-lines))))))

(defun codex--app-server-handle-line (line)
  "Parse and handle one app-server JSON LINE.
JSON null and false decode as nil rather than truthy keyword sentinels.
This lets optional fields and protocol booleans flow naturally through
`alist-get', `append', predicates, and other handler operations.  Nullable
memory configuration switches retain null so their defaults differ from false."
  (condition-case err
      (codex--app-server-handle-message
       (codex--app-server-decode-line line))
    (error
     (codex--app-server-insert-status
      (format "Malformed app-server message: %s" (error-message-string err))))))

(defun codex--app-server-decode-line (line)
  "Decode JSON LINE, preserving nullable memory switches in config responses."
  (let* ((message (json-parse-string line :object-type 'alist :array-type 'list
                                   :null-object nil :false-object nil))
         (result (alist-get 'result message))
         (config (and (listp result) (alist-get 'config result)))
         (memories (and (listp config) (alist-get 'memories config)))
         (keys '(use_memories generate_memories)))
    (when (and (listp memories)
               (seq-some (lambda (key) (and (assq key memories)
                                           (null (alist-get key memories)))) keys))
      (let* ((raw (json-parse-string line :object-type 'alist :array-type 'list
                                    :null-object :json-null :false-object nil))
             (raw-memories (alist-get 'memories
                                     (alist-get 'config (alist-get 'result raw)))))
        (dolist (key keys)
          (when (eq (alist-get key raw-memories) :json-null)
            (setf (alist-get key memories) :json-null)))))
    message))

(defun codex--app-server-handle-message (message)
  "Handle one decoded app-server MESSAGE."
  (cond
   ((alist-get 'method message)
    (if (alist-get 'id message)
        (codex--app-server-handle-server-request message)
      (codex--app-server-handle-notification message)))
   ((alist-get 'id message)
    (codex--app-server-handle-response message))))

(defun codex--app-server-handle-response (message)
  "Dispatch an app-server response MESSAGE to its callback."
  (let* ((id (alist-get 'id message))
         (callback (gethash id codex--app-server-pending-requests)))
    (when callback
      (remhash id codex--app-server-pending-requests)
      (funcall callback
               (alist-get 'result message)
               (alist-get 'error message)))))

(defun codex--app-server-notification-thread-id (params)
  "Return the thread id carried by app-server notification PARAMS."
  (or (alist-get 'threadId params)
      (alist-get 'threadId (alist-get 'turn params))
      (alist-get 'id (alist-get 'thread params))
      (alist-get 'threadId (alist-get 'item params))))

(defun codex--app-server-current-thread-notification-p (params)
  "Return non-nil when notification PARAMS belong in this buffer.
Server-wide notifications carry no thread id, and startup notifications
can arrive before this buffer has learned its thread id; both belong here."
  (let ((thread-id (codex--app-server-notification-thread-id params)))
    (or (null thread-id)
        (null codex--app-server-thread-id)
        (equal thread-id codex--app-server-thread-id))))

(defun codex--app-server-handle-notification (message)
  "Handle app-server notification MESSAGE."
  (let ((method (alist-get 'method message nil nil #'equal))
        (params (alist-get 'params message)))
    (when (equal method "serverRequest/resolved")
      (codex--app-server-resolve-question params)
      (codex--app-server-resolve-verification params))
    (when (codex--app-server-current-thread-notification-p params)
      (pcase method
        ("thread/started" (codex--app-server-thread-started params))
        ("thread/settings/updated" (codex--app-server-settings-updated params))
        ("thread/prediction/updated" (codex--app-server-prediction-updated params))
        ("turn/started" (codex--app-server-turn-started params))
        ("turn/completed"
         (codex--app-server-resolve-question-turn params)
         (codex--app-server-resolve-verification-turn params)
         (codex--app-server-turn-completed params))
        ("item/agentMessage/delta"
         (codex--app-server-render-agent-delta params))
        ("item/reasoning/summaryTextDelta"
         (codex--app-server-render-reasoning-delta params))
        ("item/reasoning/summaryPartAdded"
         (codex--app-server-render-reasoning-part-break params))
        ("turn/plan/updated" (codex--app-server-render-plan params))
        ("thread/tokenUsage/updated"
         (codex--app-server-token-usage-updated params))
        ("account/rateLimits/updated"
         (codex--app-server-rate-limits-updated params))
        ("hook/started" (codex--app-server-render-hook-event params ""))
        ("hook/completed" (codex--app-server-render-hook-event params " Completed"))
        ("thread/closed" (codex--app-server-thread-closed params))
        ("account/updated" (codex--app-server-account-updated params))
        ("skills/changed" (codex--app-server-refresh-mention-rows))
        ("item/started" (codex--app-server-record-terminal-name params))
        ("item/commandExecution/terminalInteraction"
         (codex--app-server-render-terminal-interaction params))
        ("item/completed" (codex--app-server-render-completed-item params))
        ("thread/compacted"
         (codex--app-server-insert-status "Conversation compacted"))
        ("thread/name/updated"
         (when-let* ((name (alist-get 'threadName params)))
           (setq codex--app-server-thread-title name)
           (codex--app-server-refresh-footer)
           (codex--app-server-insert-status (format "Thread renamed: %s" name))))
        ("thread/goal/updated"
         (when-let* ((goal (alist-get 'goal params))
                     (objective (alist-get 'objective goal)))
           (codex--app-server-insert-status (format "Goal: %s" objective))))
        ;; Deliberately silent: the server sends this during resume, where a
        ;; status line is startup noise. `/goal-clear' reports from the
        ;; response instead, so a user-initiated clear is still confirmed.
        ("thread/goal/cleared" nil)
        ("thread/status/changed"
         (codex--app-server-thread-status-changed params))
        ("turn/diff/updated" (codex--app-server-turn-diff-updated params))
        ("remoteControl/status/changed"
         (codex--app-server-remote-control-status-changed params))
        ("model/rerouted"
         (let ((to (alist-get 'toModel params)))
           (when to
             (setq codex--app-server-current-model-id to)
             (codex--app-server-refresh-footer))
           (codex--app-server-insert-status
            (format "Model rerouted%s"
                    (if to (format " to %s" to) "")))))
        ("mcpServer/startupStatus/updated"
         (codex--app-server-render-mcp-status params))
        ("modelProvider/authRecoveryStarted"
         (when-let* ((message (alist-get 'message params)))
           (codex--app-server-insert-status (concat "• " message))))
        ("modelProvider/authRecoveryCompleted"
         (when-let* ((message (alist-get 'message params)))
           (codex--app-server-insert-status (concat "✓ " message))))
        ("autoApprovalReview/strictReviewRequired"
         (codex--app-server-insert-status
          (concat "⚠ This request requires additional safety checks, "
                  "some tool calls might take extra time")))
        ("thread/realtime/started"
         (codex--app-server-reset-realtime-segments)
         (codex--app-server-insert-status "Realtime session started"))
        ("thread/realtime/closed"
         (codex--app-server-reset-realtime-segments)
         (codex--app-server-insert-status "Realtime session closed"))
        ("thread/realtime/error"
         (codex--app-server-insert-status
          (format "Realtime error: %s" (or (alist-get 'message params) "unknown"))))
        ("thread/realtime/transcript/delta"
         (codex--app-server-render-realtime-transcript params))
        ("thread/realtime/transcript/done"
         (codex--app-server-realtime-transcript-done params))
        ("thread/realtime/itemAdded"
         (codex--app-server-render-history-item (alist-get 'item params)))
        ((or "error" "configWarning" "deprecationNotice" "guardianWarning"
             "warning" "windows/worldWritableWarning")
         (codex--app-server-insert-status
          (or (codex--app-server-notification-message params)
              (format "Codex %s" (string-replace "/" " " method)))))
        (_ nil))
      (with-demoted-errors "codex-app-server-notification-functions: %S"
        (run-hook-with-args 'codex-app-server-notification-functions
                            method params)))))

(defun codex--app-server-notification-message (params)
  "Return the human-readable message in notification PARAMS, or nil.
The server reports it as a top-level `message' for warnings but nests it
under `error' as `message' for turn errors, so check both."
  (or (alist-get 'message params)
      (alist-get 'message (alist-get 'error params))))

(defun codex--app-server-render-mcp-status (params)
  "Render an MCP server startup status line from PARAMS."
  (when-let* ((name (alist-get 'name params))
              (status (alist-get 'status params)))
    (codex--app-server-record-mcp-status name status)
    (when (member status '("failed" "error"))
      (codex--app-server-insert-status (format "MCP %s: %s" name status)))
    (codex--app-server-update-status-overlay)
    (codex--app-server-refresh-status-timer)))

(defun codex--app-server-record-mcp-status (name status)
  "Record MCP server NAME startup STATUS."
  (if-let* ((cell (assoc name codex--app-server-mcp-statuses)))
      (setcdr cell status)
    (setq codex--app-server-mcp-statuses
          (append codex--app-server-mcp-statuses
                  (list (cons name status)))))
  (when (and (equal status "starting")
             (not codex--app-server-mcp-start-time))
    (setq codex--app-server-mcp-start-time (float-time))))

(defun codex--app-server-thread-started (params &optional defer-input)
  "Record app-server thread startup PARAMS and render the session header.
When DEFER-INPUT is non-nil, leave input rendering to the caller."
  (let* ((thread (alist-get 'thread params))
         (thread-id (alist-get 'id thread))
         (thread-path (alist-get 'path thread))
         (metadata (codex--app-server-transcript-header-metadata thread-path))
         (model (or (alist-get 'model params)
                    (alist-get 'model thread)
                    (alist-get 'model metadata)
                    codex-model))
         (effort (or (alist-get 'reasoningEffort params)
                     (alist-get 'reasoning_effort params)
                     (alist-get 'reasoningEffort thread)
                     (alist-get 'reasoning_effort thread)
                     (alist-get 'reasoning_effort metadata)
                     (alist-get 'effort metadata)
                     codex-reasoning-effort)))
    (unless (equal codex--app-server-thread-id thread-id)
      (setq codex--app-server-effective-permissions nil
            codex--app-server-service-tier nil))
    (codex--app-server-record-tier params)
    (codex--app-server-record-permission-settings params)
    (setq codex--app-server-direct-input-p
          (if (assq 'canAcceptDirectInput thread)
              (and (alist-get 'canAcceptDirectInput thread) t)
            t))
    (when model
      (setq codex--app-server-current-model-id model))
    (when effort
      (setq codex--app-server-current-reasoning-effort effort)
      (setq-local codex-reasoning-effort effort))
    (unless (equal codex--app-server-thread-id thread-id)
      (codex--app-server-dismiss-verifications t)
      (setq codex--app-server-collaboration-mode nil
            codex--app-server-default-effort nil
            codex--app-server-mode-change-pending-p nil)
      (unless (equal codex--app-server-thread-id thread-id)
        (codex--app-server-dismiss-questions)
        (setq codex--app-server-question-canceled-turns nil))
      (codex--app-server-clear-prediction)
      (setq codex--app-server-thread-id thread-id)
      (codex--record-session-metadata thread-id thread-path)
      (setq codex--app-server-header-metadata metadata
            codex--app-server-thread-title
            (or (alist-get 'name thread) (alist-get 'preview thread)))
      (codex--app-server-render-header thread)
      (codex--app-server-request-account)
      (codex--app-server-refresh-model-cache)
      (codex--app-server-send-skill-extra-roots)
      (codex--app-server-refresh-mention-rows)
      (unless (or defer-input codex--app-server-history-loading-p)
        (codex--app-server-setup-thread-input)))))

(defun codex--app-server-record-permission-settings (settings)
  "Record effective permission SETTINGS from a startup or settings response."
  (dolist (key '(approvalPolicy approvalsReviewer activePermissionProfile sandboxPolicy))
    (let ((field (or (assq key settings)
                     (and (eq key 'sandboxPolicy) (assq 'sandbox settings)))))
      (when field
        (setf (alist-get key codex--app-server-effective-permissions)
              (codex--app-server-preserve-permission-booleans (cdr field)))))))

(defun codex--app-server-preserve-permission-booleans (value)
  "Copy permission VALUE, retaining false booleans for later JSON requests."
  (if (not (consp value)) value
    (mapcar
     (lambda (entry)
       (if (and (consp entry) (symbolp (car entry)))
           (cons (car entry)
                 (if (and (null (cdr entry))
                          (memq (car entry)
                                '(networkAccess excludeTmpdirEnvVar excludeSlashTmp
                                  sandbox_approval rules skill_approval mcp_elicitations
                                  request_permissions)))
                     :json-false
                   (codex--app-server-preserve-permission-booleans (cdr entry))))
         (codex--app-server-preserve-permission-booleans entry)))
     value)))

(defun codex--app-server-setup-thread-input ()
  "Render input controls permitted for the current app-server thread."
  (if codex--app-server-direct-input-p
      (progn
        (setq buffer-read-only nil)
        (codex--app-server-setup-input-region)
        (when codex--app-server-deferred-resume-prompt
          (let ((prompt codex--app-server-deferred-resume-prompt))
            (setq codex--app-server-deferred-resume-prompt nil)
            (codex--app-server-submit-command prompt)))
        (codex--app-server-flush-startup-submissions))
    (codex--app-server-insert-status
     (concat codex--app-server-user-prefix
             "Viewing sub-agent — direct input is disabled"))
    (when codex--app-server-deferred-resume-prompt
      (setq codex--app-server-deferred-resume-prompt nil)
      (codex--app-server-insert-status
       "Initial prompt was not sent because direct input is disabled"))
    (setq buffer-read-only t)))

(defun codex--app-server-setup-input-region ()
  "Render the app-server input prompt and initialize input markers."
  (let ((inhibit-read-only t))
    (goto-char (point-max))
    (codex--app-server-ensure-input-block-break)
    (let* ((start (point))
           (rule (codex--app-server-composer-rule))
           (prompt codex--app-server-user-prefix)
           (warning (codex--app-server-weekly-limit-warning)))
      (when warning
        (insert warning "\n\n"))
      (insert rule "\n")
      (insert prompt)
      (add-text-properties start (point)
                           '(read-only t face codex-app-server-status-face))
      (add-text-properties (- (point) (length prompt)) (point)
                           '(field codex-app-server-prompt face bold
                                   inhibit-line-move-field-capture t))
      (put-text-property (1- (point)) (point) 'rear-nonsticky t)
      (setq codex--app-server-output-marker (copy-marker start t))
      (setq codex--app-server-input-marker (copy-marker (point) nil))
      (codex--app-server-mark-input-end)
      (when (overlayp codex--app-server-footer)
        (delete-overlay codex--app-server-footer))
      (setq codex--app-server-footer (make-overlay (- (point) 2) (point) nil t t))
      (overlay-put codex--app-server-footer 'evaporate t)
      (codex--app-server-setup-footer)
      (goto-char codex--app-server-input-marker)
      (codex--app-server-position-startup-windows)
      (codex--app-server-enable-completion-preview)
      (codex--app-server-show-idle-completion-preview))))

(defun codex--app-server-position-startup-windows ()
  "Move windows still at the startup position to the new composer.
Windows switched away during startup remember their own point.  Update
those markers once so they track subsequent output above the prompt."
  (walk-windows
   (lambda (window)
     (if (eq (window-buffer window) (current-buffer))
         (when (= (window-point window) (point-min))
           (set-window-point window codex--app-server-input-marker))
       (when-let* ((entry (assq (current-buffer) (window-prev-buffers window)))
                   (pos (nth 2 entry))
                   ((and (markerp pos) (eq (marker-buffer pos) (current-buffer))
                         (= pos (point-min)))))
         (set-marker pos codex--app-server-input-marker))))
   'no-minibuffer t))

(defun codex--app-server-ensure-input-block-break ()
  "Ensure a blank-line break before the input block."
  (unless (= (point) (point-min))
    (let ((start (point)))
      (unless (eq (char-before) ?\n)
        (insert "\n"))
      (unless (and (> (point) (1+ (point-min)))
                   (eq (char-before (1- (point))) ?\n))
        (insert "\n"))
      (add-text-properties
       start (point)
       '(read-only t face codex-app-server-status-face front-sticky t)))))

(defun codex--app-server-mark-input-end ()
  "Mark the current end of the editable app-server input."
  (setq codex--app-server-input-decoration-start (copy-marker (point) t))
  (setq codex--app-server-input-decoration-end (copy-marker (point) t)))

(defun codex--app-server-enable-completion-preview ()
  "Enable native inline completion preview for app-server buffers."
  (when (fboundp 'completion-preview-mode)
    (setq-local completion-preview-minimum-symbol-length nil)
    (when (and (boundp 'completion-preview-commands)
               (listp completion-preview-commands))
      (setq-local completion-preview-commands
                  (seq-union '(codex-app-server-toggle-shortcuts View-quit)
                             completion-preview-commands)))
    (codex--app-server-remap-completion-preview-faces)
    (completion-preview-mode 1)))

(defun codex--app-server-remap-completion-preview-faces ()
  "Use the Codex autosuggestion face for completion preview text."
  (unless codex--app-server-completion-preview-face-cookies
    (setq codex--app-server-completion-preview-face-cookies
          (mapcar (lambda (face)
                    (face-remap-add-relative
                     face 'codex-prompt-autosuggestion-face '(:underline nil)))
                  '(completion-preview
                    completion-preview-common
                    completion-preview-exact)))))

(defun codex--app-server-show-idle-completion-preview ()
  "Show the idle composer suggestion through native completion preview."
  (when (and codex--app-server-prediction
             (fboundp 'completion-preview--show)
             (codex--app-server-input-active-p)
             (string-empty-p (codex--app-server-input-text)))
    (when-let* ((window (get-buffer-window (current-buffer) t)))
      (with-selected-window window
        (completion-preview--show)))))

(defun codex--app-server-refresh-input-decoration ()
  "Refresh input boundary markers without changing pending user text."
  (when (and (codex--app-server-input-active-p)
             (string-empty-p (codex--app-server-input-text)))
    (let ((inhibit-read-only t))
      (save-excursion
        (goto-char (codex--app-server-input-decoration-start-position))
        (delete-region (point) (codex--app-server-input-decoration-end-position))
        (codex--app-server-mark-input-end))
      (when (>= (point) (codex--app-server-input-decoration-start-position))
        (goto-char codex--app-server-input-marker))
      (codex--app-server-show-idle-completion-preview))))

(defun codex--app-server-composer-rule ()
  "Return a horizontal rule that fits the composer window."
  (make-string (codex--app-server-display-width) ?─))

(defun codex--app-server-display-width ()
  "Return the usable width after accounting for font and continuation glyphs."
  ;; Measuring a nonselected window temporarily selects it, restoring its
  ;; window point even when the caller is in the middle of inserting text.
  (save-excursion
    (max 1 (window-max-chars-per-line (get-buffer-window (current-buffer) t)))))

(defun codex--app-server-setup-footer ()
  "Keep the composer rules and hints synchronized with the input and window."
  ;; The status overlay extends below point even at end of buffer.
  (setq-local scroll-margin (max scroll-margin 3))
  (setq-local scroll-conservatively 101)
  (add-hook 'after-change-functions #'codex--app-server-update-hints nil t)
  (add-hook 'window-size-change-functions #'codex--app-server-resize-footer nil t)
  (codex--app-server-refresh-footer))

(defun codex--app-server-empty-composer-p ()
  "Return non-nil when point is in an empty composer."
  (and (codex--app-server-point-in-composer-p)
       (= codex--app-server-input-marker (point-max))))

(defun codex--app-server-update-hints (start _end _old)
  "Update the hint when the change at START empties or fills the composer."
  (when (and (codex--app-server-input-active-p)
             (>= start codex--app-server-input-marker)
             (not (eq codex--app-server-footer-empty
                      (= codex--app-server-input-marker (point-max)))))
    (codex--app-server-hide-shortcuts)
    (codex--app-server-refresh-footer)))

(defun codex--app-server-resize-footer (window)
  "Refit the composer when WINDOW changes buffers or size."
  (with-current-buffer (window-buffer window)
    (when (codex--app-server-input-active-p)
      (unless (equal codex--app-server-footer-width (codex--app-server-display-width))
        (let ((inhibit-read-only t))
          (save-excursion
            (goto-char codex--app-server-input-marker)
            (forward-line -1)
            (when (looking-at "─+$")
              (with-silent-modifications
                (put-text-property (point) (line-end-position)
                                   'display (codex--app-server-composer-rule))))))
        (let ((width (- (codex--app-server-display-width) 2)))
          (codex--app-server-resize-math width)
          (codex--tex-render-region (point-min) (codex--app-server-output-point) t)
          (codex--app-server-resize-blocks width)))
      ;; Redisplay also calls us when a window switches buffers.  Hidden
      ;; buffers have only a column estimate, even at the same width.
      (codex--app-server-refresh-footer))))

(defun codex--app-server-refresh-footer ()
  "Display session settings without adding text after the editable input."
  (when (and (overlayp codex--app-server-footer)
             (overlay-buffer codex--app-server-footer))
    (setq codex--app-server-footer-width (codex--app-server-display-width)
          codex--app-server-footer-empty (= codex--app-server-input-marker (point-max)))
    ;; A newline cannot anchor the cursor.  Give it a glyph at input end.
    (overlay-put
     codex--app-server-footer 'after-string
     (concat (propertize " " 'cursor 1)
             "\n" (propertize (codex--app-server-composer-rule)
                              'face 'codex-app-server-status-face)
             "\n" (codex--app-server-composer-status-line)
             (when codex--app-server-footer-empty
               (if codex--app-server-shortcuts
                   "\n  ? / esc close"
                 (concat "\n  " (propertize "←" 'face 'bold) " for agents · "
                         (propertize "?" 'face 'bold) " for shortcuts")))))))

(defun codex--app-server-composer-status-line ()
  "Return the CLI status line for the idle app-server composer."
  (let* ((metadata codex--app-server-header-metadata)
         (model (or (alist-get 'displayName (codex--app-server-current-model-record))
                    (codex--app-server-header-model-label nil metadata)))
         (effort (codex--app-server-header-effort metadata))
         (tier codex--app-server-service-tier)
         (directory (directory-file-name
                     (codex--app-server-header-directory-label metadata)))
         ;; Truncate before laying out either footer row.  A resumed thread
         ;; can supply the entire first message as its preview.
         (title (truncate-string-to-width
                 (string-join
                  (split-string (substring-no-properties (or codex--app-server-thread-title "")))
                  " ")
                 60 nil nil "…"))
         (settings (concat model
                           (when effort (concat " " effort))
                           (unless (member tier '(nil "default")) (concat " " tier))
                           (when (equal codex--app-server-collaboration-mode "plan")
                             " · Plan")))
         (label (concat "  " (propertize settings 'face 'codex-app-server-model-face)
                        " · " (propertize directory 'face 'codex-app-server-directory-face)
                        (unless (string-empty-p title)
                          (concat " · " (propertize title 'face 'codex-app-server-title-face))))))
    (codex--app-server-fit-status label (codex--app-server-display-width))))

(defun codex--app-server-fit-status (label width)
  "Keep LABEL on one row of WIDTH columns, even with a draft."
  (let ((line (truncate-string-to-width label width nil nil "…"))
        (window (get-buffer-window (current-buffer) t)))
    ;; A fallback font can make even the ellipsis wider than one cell.
    (when (and window (display-graphic-p (window-frame window))
               (fboundp 'string-pixel-width))
      (save-excursion
        (with-selected-window window
          (let ((limit (window-body-width window t)))
            (while (and (> width 0) (> (string-pixel-width line) limit))
              (setq width (1- width)
                    line (if (zerop width) ""
                           (truncate-string-to-width label width nil nil "…"))))))))
    line))

(defun codex-app-server-toggle-shortcuts ()
  "Show or hide the native shortcut legend above the empty composer."
  (interactive)
  (if codex--app-server-shortcuts
      (codex--app-server-hide-shortcuts)
    (let ((at (codex--app-server-output-point)))
      (setq codex--app-server-shortcuts (make-overlay at at nil t t))
      (overlay-put codex--app-server-shortcuts 'before-string
                   (propertize
                    (concat "\n  Keyboard shortcuts\n\n"
                            "  Compose                       Session                       Transcript\n"
                            "  /        Commands             ←        Agents               ⌃t    Open transcript\n"
                            "  @        Mention files        C-g      Interrupt            F3    Find text\n"
                            "  !        Shell command        C-c C-o  Expand output        q     Close\n"
                            "  C-v      Paste image          C-c C-↑  More reasoning       RET   Follow link\n"
                            "  C-c C-e  External editor      C-c C-↓  Less reasoning       C-c C-l  Ace-link\n"
                            "  C-c C-r  Search history\n"
                            "  ⌃j       New line\n\n")
                    'face 'codex-app-server-status-face))))
  (codex--app-server-refresh-footer))

(defun codex--app-server-hide-shortcuts ()
  "Remove the keyboard shortcut legend."
  (when codex--app-server-shortcuts
    (delete-overlay codex--app-server-shortcuts)
    (setq codex--app-server-shortcuts nil)))

(defun codex--app-server-weekly-limit-warning ()
  "Return the CLI weekly-limit warning text when usage is high."
  (when (and codex--app-server-weekly-rate-limit
             (> codex--app-server-weekly-rate-limit 75))
    "⚠ Heads up, you have less than 25% of your weekly limit left. Run /status for a breakdown."))

(defun codex--app-server-send-input ()
  "Send the app-server input region text as a Codex turn or slash command."
  (interactive)
  (when codex--app-server-mode-change-pending-p
    (user-error "Waiting for Codex mode selection"))
  (let ((text (string-trim (codex--app-server-input-text))))
    (if (string-empty-p text)
        (message "Codex input is empty")
      (codex--app-server-clear-input)
      (codex--app-server-submit-command text)
      (goto-char (point-max)))))

(defun codex--app-server-dispatch-slash (text)
  "Dispatch slash-command TEXT to a protocol or local action."
  (let* ((command (car (split-string text)))
         (argument (string-trim (substring text (length command)))))
    (pcase command
      ("/compact" (codex--app-server-compact))
      ("/clear" (codex-new-instance))
      ("/status" (codex--app-server-show-status))
      ("/diff" (codex--app-server-show-diff))
      ("/copy" (codex--app-server-copy-last-message))
      ("/new" (codex-new-instance))
      ("/resume" (codex-resume nil))
      ("/fork" (codex-fork nil))
      ("/edit" (codex-app-server-edit-previous-prompt))
      ("/permissions" (codex--app-server-list-permission-profiles))
      ("/model" (codex--app-server-change-model))
      ("/plan" (codex--app-server-select-mode "plan" argument))
      ("/default" (codex--app-server-select-mode "default" argument))
      ("/mention" (codex-app-server-attach-mention))
      ("/skills" (codex--app-server-list-skills))
      ("/raw" (codex--app-server-toggle-raw))
      ("/goal" (let ((objective (if (string-empty-p argument)
                                    (read-string "Goal: ")
                                  argument)))
                 (codex--app-server-thread-request
                  "thread/goal/set" `((objective . ,objective))
                  (format "Goal set: %s" objective))))
      ("/rename"
       (let ((name (if (string-empty-p argument)
                       (read-string "Rename thread: ")
                     argument)))
         (codex--app-server-thread-request
          "thread/name/set" `((name . ,name))
          (format "Thread renamed: %s" name))))
      ("/archive" (codex--app-server-thread-request
                   "thread/archive" nil "Thread archived"))
      ("/unarchive" (codex--app-server-unarchive-thread))
      ("/goal-clear" (codex--app-server-clear-goal))
      ("/memories" (codex--app-server-open-memories))
      ("/personality" (let ((personality (completing-read
                                          "Personality: "
                                          '("friendly" "pragmatic" "none") nil t)))
                        (codex--app-server-thread-request
                         "thread/settings/update" `((personality . ,personality))
                         (format "Personality: %s" personality))))
      ("/stop" (codex--app-server-stop-background-terminals))
      ("/ps" (codex--app-server-list-background-terminals))
      ("/mcp" (codex--app-server-list-mcp-servers))
      ("/fast" (codex--app-server-toggle-fast-mode))
      ("/logout" (codex--app-server-logout))
      ("/experimental" (codex--app-server-list-experimental-features))
      ("/debug-config" (codex--app-server-read-config))
      ("/feedback" (codex--app-server-send-feedback))
      ("/plugins" (codex--app-server-list-plugins))
      ("/hooks" (codex--app-server-list-hooks))
      ("/usage" (codex--app-server-read-usage))
      ("/delete" (codex--app-server-delete-thread))
      ((or "/quit" "/exit") (codex--term-kill-process 'app-server (current-buffer)))
      ("/review" (codex--app-server-start-review argument))
      ("/init"
       (codex--app-server-submit-command (codex--app-server-slash-prompt command argument)))
      (_ (codex--app-server-insert-status
          (format "Unsupported command: %s" command))))))

(defun codex--app-server-select-mode (mode argument)
  "Select collaboration MODE and optionally submit inline ARGUMENT.
Discovery supplies the server's presets rather than locally invented modes."
  (codex--app-server-ensure-direct-input)
  (unless codex--app-server-thread-id
    (user-error "No active Codex thread"))
  (let ((thread-id codex--app-server-thread-id)
        (submission (unless (string-empty-p argument)
                      (plist-put (codex--app-server-take-submission argument)
                                 :literal t))))
    (setq codex--app-server-mode-change-pending-p t)
    (codex--app-server-send-mode-request
     mode submission "collaborationMode/list" nil
     (lambda (result error)
       (when (equal thread-id codex--app-server-thread-id)
         (let ((preset (cl-find mode (append (alist-get 'data result) nil)
                                :key (lambda (p) (alist-get 'mode p))
                                :test #'equal)))
           (if (or error (null preset))
               (codex--app-server-mode-selection-failed
                mode submission (or error "Mode unavailable"))
             (codex--app-server-apply-mode preset submission))))))))

(defun codex--app-server-apply-mode (preset submission)
  "Apply PRESET and submit captured inline SUBMISSION after success."
  (let* ((mode (alist-get 'mode preset))
         (thread-id codex--app-server-thread-id)
         (model (or (alist-get 'model preset)
                    codex--app-server-current-model-id codex-model))
         (base-effort (if codex--app-server-collaboration-mode
                          codex--app-server-default-effort
                        codex-reasoning-effort))
         (effort (or (and (equal mode "plan")
                          (codex--app-server-config-string
                           "plan_mode_reasoning_effort"))
                     (alist-get 'reasoning_effort preset) base-effort)))
    (if (not (and (stringp model) (not (string-empty-p model))))
        (codex--app-server-mode-selection-failed
         mode submission "Current model is unavailable")
      (codex--app-server-send-mode-request
       mode submission "thread/settings/update"
       `((threadId . ,thread-id)
         (collaborationMode
          . ,(codex--app-server-collaboration-settings mode model effort)))
       (lambda (_result error)
         (when (equal thread-id codex--app-server-thread-id)
           (if error
               (codex--app-server-mode-selection-failed mode submission error)
             (setq codex--app-server-mode-change-pending-p nil
                   codex--app-server-default-effort base-effort)
             (codex--app-server-record-mode mode model effort)
             (codex--app-server-insert-status
              (format "%s mode" (capitalize mode)))
             (when submission
               (codex--app-server-enqueue-submission submission))
             (unless (or codex--app-server-turn-active-p
                         codex--app-server-turn-start-pending-p)
               (codex--app-server-flush-turn-queue)))))))))

(defun codex--app-server-send-mode-request (mode submission method params callback)
  "Send MODE selection METHOD with PARAMS and CALLBACK.
Restore SUBMISSION if the transport signals before accepting the request."
  (condition-case error
      (codex--app-server-send-request method params callback)
    (error (codex--app-server-mode-selection-failed mode submission error))))

(defun codex--app-server-collaboration-settings (mode model effort)
  "Build collaboration MODE settings with MODEL and reasoning EFFORT."
  `((mode . ,mode)
    (settings . ((model . ,model)
                 (reasoning_effort . ,effort)
                 (developer_instructions . nil)))))

(defun codex--app-server-record-mode (mode model effort)
  "Record effective collaboration MODE, MODEL and EFFORT."
  (setq codex--app-server-collaboration-mode mode
        codex--app-server-current-model-id model
        codex--app-server-current-reasoning-effort effort)
  (setq-local codex-reasoning-effort effort)
  (codex--app-server-refresh-footer)
  (when (equal mode "default")
    (setq codex--app-server-default-effort effort)))

(defun codex--app-server-mode-selection-failed (mode submission error)
  "Report failed MODE selection with ERROR and restore inline SUBMISSION."
  (setq codex--app-server-mode-change-pending-p nil)
  (codex--app-server-insert-status
   (format "Codex %s mode selection failed: %s" mode error))
  (unless (or codex--app-server-turn-active-p
              codex--app-server-turn-start-pending-p)
    (codex--app-server-flush-turn-queue))
  (when submission
    (codex--app-server-restore-submission
     (plist-put (copy-sequence submission) :text
                (concat "/" mode " " (plist-get submission :text))))))

(defun codex--app-server-settings-updated (params)
  "Synchronize effective thread settings reported in PARAMS."
  (let* ((settings (alist-get 'threadSettings params))
         (mode (alist-get 'collaborationMode settings))
         (kind (alist-get 'mode mode))
         (model (or (alist-get 'model settings)
                    (alist-get 'model (alist-get 'settings mode))))
         (effort (if (assq 'effort settings) (alist-get 'effort settings)
                   (alist-get 'reasoning_effort (alist-get 'settings mode)))))
    (codex--app-server-record-tier settings)
    (codex--app-server-record-permission-settings settings)
    (when (and (member kind '("plan" "default")) model)
      (unless codex--app-server-collaboration-mode
        (setq codex--app-server-default-effort codex-reasoning-effort))
      (codex--app-server-record-mode kind model effort))))

(defun codex--app-server-record-tier (settings)
  "Record the service tier in SETTINGS, leaving omitted fields alone."
  (when-let* ((field (assq 'serviceTier settings)))
    (setq codex--app-server-service-tier
          (pcase (cdr field)
            ("priority" "fast")
            ('nil "default")
            (tier tier)))
    (codex--app-server-refresh-footer)))

(defun codex--app-server-current-cwd ()
  "Return the absolute working directory for app-server requests."
  (expand-file-name (or codex--buffer-directory default-directory)))

(defun codex--app-server-json-boolean (value)
  "Return the JSON boolean representation of VALUE."
  (if value t :json-false))

(defun codex--app-server-read-object (prompt objects formatter)
  "Read one of OBJECTS with PROMPT, labeling each through FORMATTER."
  (let* ((choices (mapcar (lambda (object)
                            (cons (funcall formatter object) object))
                          objects))
         (selection (completing-read prompt choices nil t)))
    (cdr (assoc selection choices))))

(defun codex--app-server-list-entry-items (result key)
  "Return all KEY items from the cwd entries in RESULT."
  (apply #'append
         (mapcar (lambda (entry)
                   (append (alist-get key entry) nil))
                 (append (alist-get 'data result) nil))))

(defun codex--app-server-list-skills ()
  "Open the native skills workflow using app-server skill requests."
  (codex--app-server-send-request
   "skills/list"
   `((cwds . ,(vector (codex--app-server-current-cwd)))
     (forceReload . t))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Skill list failed: %S" error))
       (codex--app-server-handle-skills
        (codex--app-server-list-entry-items result 'skills))))))

(defun codex--app-server-list-permission-profiles ()
  "List Codex permission profiles and apply the selected profile."
  (codex--app-server-send-request
   "permissionProfile/list" `((cwd . ,(codex--app-server-current-cwd)))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Permission profile list failed: %S" error))
       (codex--app-server-choose-permission-profile
        (append (alist-get 'data result) nil))))))

(defun codex--app-server-permission-profile-label (profile)
  "Return a completion label for permission PROFILE."
  (format "%s%s%s"
          (alist-get 'id profile)
          (if-let* ((description (alist-get 'description profile)))
              (format " — %s" description)
            "")
          (if (alist-get 'allowed profile) "" " [unavailable]")))

(defun codex--app-server-choose-permission-profile (profiles)
  "Choose and apply one allowed permission profile from PROFILES."
  (let* ((allowed (seq-filter (lambda (profile) (alist-get 'allowed profile))
                              profiles))
         (profile
          (and allowed
               (codex--app-server-read-object
                "Permissions: " allowed
                #'codex--app-server-permission-profile-label))))
    (if profile
        (codex--app-server-thread-request
         "thread/settings/update" `((permissions . ,(alist-get 'id profile)))
         (format "Permissions: %s" (alist-get 'id profile)))
      (codex--app-server-insert-status
       "No selectable Codex permission profiles available"))))

(defun codex--app-server-handle-skills (skills)
  "Prompt for a native skill action over SKILLS."
  (if (null skills)
      (codex--app-server-insert-status "No Codex skills available")
    (pcase (completing-read "Skills: "
                            '("Use skill" "Enable/Disable Skills") nil t)
      ("Use skill" (codex--app-server-use-skill skills))
      ("Enable/Disable Skills" (codex--app-server-toggle-skill skills)))))

(defun codex--app-server-skill-label (skill)
  "Return a completion label for SKILL."
  (format "%s [%s%s]"
          (alist-get 'name skill)
          (alist-get 'scope skill)
          (if (alist-get 'enabled skill) "" ", disabled")))

(defun codex--app-server-use-skill (skills)
  "Insert a selected enabled skill from SKILLS into the composer."
  (let* ((enabled (seq-filter (lambda (skill) (alist-get 'enabled skill)) skills))
         (skill (and enabled
                     (codex--app-server-read-object
                      "Use skill: " enabled #'codex--app-server-skill-label))))
    (if skill
        (codex--app-server-replace-input
         (format "$%s " (alist-get 'name skill)))
      (codex--app-server-insert-status "No enabled Codex skills available"))))

(defun codex-app-server-insert-slash ()
  "Insert slash and start command completion at the composer beginning."
  (interactive)
  (let ((at-input-start
         (and (codex--app-server-input-active-p)
              (= (point) codex--app-server-input-marker))))
    (insert "/")
    (when at-input-start
      (completion-at-point))))

(define-key codex-app-server-mode-map (kbd "/")
            #'codex-app-server-insert-slash)

(defun codex--app-server-toggle-skill (skills)
  "Toggle one skill from SKILLS using `skills/config/write'."
  (when-let* ((skill (codex--app-server-read-object
                      "Enable/disable skill: "
                      skills #'codex--app-server-skill-label))
              (name (alist-get 'name skill)))
    (let ((enabled (not (alist-get 'enabled skill))))
      (codex--app-server-send-request
       "skills/config/write"
       `((path . ,(alist-get 'path skill))
         (enabled . ,(codex--app-server-json-boolean enabled)))
       (lambda (_result error)
         (if error
             (codex--app-server-insert-status
              (format "Skill update failed: %S" error))
           (setq codex--app-server-skill-cache-key nil)
           (codex--app-server-refresh-mention-rows)
           (codex--app-server-insert-status
            (format "%s %s" name (if enabled "enabled" "disabled")))))))))

(defun codex-app-server-insert-mention ()
  "Offer the mentionable plugins and skills, inserting the choice as `$name'.
Bound to `$' in the composer, mirroring the CLI, where typing `$' opens
this menu; `@' opens the file equivalent the same way.

The captured menu is one list of two groups: the installed and enabled
plugins first, tagged [Plugin], then the enabled skills, tagged [Skill].
Only eight rows show at a time, so a capture reading just the first
screen sees plugins alone; scrolling past Visualize, the last plugin,
reaches the skills, and typing `$add-bib' filters to \"add-bib-entry
[Skill]\".

Both groups insert an identifier rather than a display name: picking
Browser inserts `$browser', and picking the skill shown as Brainstorming
inserts `$superpowers:brainstorming'.

The menu is the composer's own completion rather than a minibuffer
prompt, so the name is typed where the CLI types it and the candidates
narrow as the characters arrive."
  (interactive)
  (insert "$")
  (completion-at-point))

(defun codex--app-server-mention-candidates (plugin-result skill-result)
  "Return the `$' menu rows for PLUGIN-RESULT and SKILL-RESULT.
Each row pairs the identifier inserted with the annotation shown beside
it.  Plugins come first, as captured: filtering on `brow' listed
\"Browser [Plugin]\" above \"Browser [Skill]\", the plugin and the
plugin-provided skill sharing a display name."
  (append
   (mapcar (lambda (plugin)
             (cons (alist-get 'name plugin)
                   (codex--app-server-plugin-mention-label plugin)))
           (codex--app-server-mentionable-plugins plugin-result))
   (mapcar (lambda (skill)
             (cons (alist-get 'name skill)
                   (codex--app-server-skill-mention-label skill)))
           (codex--app-server-mentionable-skills skill-result))))

(defun codex--app-server-mentionable-plugins (result)
  "Return the installed and enabled plugins in plugin list RESULT.
Sorted by display name, matching the CLI's alphabetical `$' menu."
  (let ((plugins (mapcar (lambda (record) (alist-get 'plugin record))
                         (codex--app-server-plugin-records result))))
    (sort (seq-filter (lambda (plugin)
                        (and (eq (alist-get 'installed plugin) t)
                             (eq (alist-get 'enabled plugin) t)))
                      plugins)
          (lambda (a b)
            (string< (codex--app-server-plugin-display-name a)
                     (codex--app-server-plugin-display-name b))))))

(defun codex--app-server-plugin-display-name (plugin)
  "Return the display name the `$' menu shows for PLUGIN.
A plugin carries its presentation in an `interface' block, as a
plugin-provided skill does: the live record for `browser' holds no
top-level display name or description, and reads \"Browser\" there."
  (or (alist-get 'displayName (alist-get 'interface plugin))
      (alist-get 'name plugin)
      "?"))

(defun codex--app-server-mentionable-skills (result)
  "Return the enabled skills in skill list RESULT.
Sorted by display name as the CLI sorts them, which is by plain string
comparison: the capitalized display names of plugin-provided skills all
precede the lowercase identifiers of the rest.  The captured menu ran
Analytics Dashboard, Brainstorming, Browser, Business Review ... with
add-bib-entry far below, not first."
  (sort (seq-filter (lambda (skill) (eq (alist-get 'enabled skill) t))
                    (codex--app-server-list-entry-items result 'skills))
        (lambda (a b)
          (string< (codex--app-server-skill-display-name a)
                   (codex--app-server-skill-display-name b)))))

(defun codex--app-server-thread-closed (params)
  "Note that the server unloaded the thread named in PARAMS.
The server drops a thread that has had no subscribers and been idle for
thirty minutes, then sends this.  Captured by starting a thread,
unsubscribing, and waiting: the notification arrived exactly thirty
minutes later carrying only the thread id.

Clear the recorded id, so a later request reports that there is no active
thread instead of failing against one the server has forgotten.

There is no CLI rendering to mirror here: the CLI's own TUI stays
subscribed for as long as it runs, so its threads are never unloaded this
way.  The wording below is therefore this client's own."
  (when (equal (alist-get 'threadId params) codex--app-server-thread-id)
    (codex--app-server-dismiss-verifications t)
    (codex--app-server-dismiss-questions)
    (codex--app-server-clear-prediction)
    (setq codex--app-server-thread-id nil
          codex--app-server-service-tier nil)
    (codex--app-server-insert-status
     "Thread closed by the server after being idle; /resume to continue")))

(defun codex--app-server-account-updated (_params)
  "Refresh the recorded account after an account update notification.
The notification is only a change signal: its nullable fields do not
identify the account and cannot distinguish an omitted value from logout.
Read the authoritative account so `/status' neither keeps stale fields nor
invents a partial account."
  (codex--app-server-dismiss-verifications)
  (codex--app-server-request-account))

(defun codex--app-server-plugin-mention-label (plugin)
  "Return a completion label for PLUGIN, as the CLI's `$' menu labels it.
The captured menu showed the display name, the tag [Plugin], and the
description: \"Browser  [Plugin] Control the in-app browser with ChatGPT\"."
  (codex--app-server-mention-label
   (alist-get 'name plugin)
   (codex--app-server-plugin-display-name plugin)
   "[Plugin]"
   (codex--app-server-plugin-mention-description plugin)))

(defun codex--app-server-mention-label (name display tag description)
  "Return the `$' menu annotation for NAME, which the menu shows as DISPLAY.
TAG reads [Plugin] or [Skill], and DESCRIPTION is the wording the CLI
puts after it.  DISPLAY is left out when it only repeats NAME, which the
candidate itself already shows; the CLI has no such column and always
prints it."
  (concat (if (equal display name) "" (format "%s  " display))
          tag
          (if (and description (not (string-empty-p description)))
              (format " %s" description)
            "")))

(defun codex--app-server-plugin-mention-description (plugin)
  "Return the description the `$' menu shows for PLUGIN.
Held in the `interface' block: the live `browser' record describes itself
there as \"Control the in-app browser with ChatGPT\", the wording the
captured row showed, and carries no top-level description at all."
  (or (alist-get 'shortDescription (alist-get 'interface plugin))
      (alist-get 'description plugin)))

(defun codex--app-server-skill-mention-label (skill)
  "Return a completion label for SKILL, as the CLI's `$' menu labels it.
The captured rows showed the display name, the tag [Skill], and the
description: \"add-bib-entry  [Skill] Use when adding works to Pablo's
bibliography ...\"."
  (codex--app-server-mention-label
   (alist-get 'name skill)
   (codex--app-server-skill-display-name skill)
   "[Skill]"
   (codex--app-server-skill-mention-description skill)))

(defun codex--app-server-skill-mention-description (skill)
  "Return the description the `$' menu shows for SKILL.
A plugin-provided skill describes itself twice; the menu showed the
`interface' wording, not the agent-facing `description'."
  (or (alist-get 'shortDescription (alist-get 'interface skill))
      (alist-get 'description skill)))

(defun codex--app-server-skill-display-name (skill)
  "Return the display name the `$' menu shows for SKILL.
A plugin-provided skill carries an `interface' block whose `displayName'
the CLI shows -- \"Browser\" for `browser:control-in-app-browser'.  A
plain skill has no such block and shows its identifier."
  (or (alist-get 'displayName (alist-get 'interface skill))
      (alist-get 'name skill)
      "?"))

(defun codex--app-server-refresh-mention-rows ()
  "Fetch the `$' menu rows from the server into the buffer's cache.
Asked for once when the thread starts, so the first `$' completes against
the same set the CLI menu shows instead of waiting on two requests."
  (when (process-live-p codex--app-server-process)
    (codex--app-server-request-mention-rows)))

(defun codex--app-server-request-mention-rows ()
  "Send the two requests the `$' menu is built from."
  (let ((buffer (current-buffer)))
    (codex--app-server-send-request
     "plugin/installed"
     `((cwds . ,(vector (codex--app-server-current-cwd))))
     (lambda (plugins plugin-error)
       (unless plugin-error
         (codex--app-server-send-request
          "skills/list"
          `((cwds . ,(vector (codex--app-server-current-cwd))))
          (lambda (skills skill-error)
            (unless skill-error
              (codex--app-server-store-mention-rows
               buffer
               (codex--app-server-mention-candidates plugins skills))))))))))

(defun codex--app-server-store-mention-rows (buffer rows)
  "Record ROWS as BUFFER's `$' menu cache."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq codex--app-server-mention-rows rows))))

(defun codex--app-server-list-plugins ()
  "Open the native plugin workflow using `plugin/list'."
  (codex--app-server-send-request
   "plugin/list"
   `((cwds . ,(vector (codex--app-server-current-cwd))))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Plugin list failed: %S" error))
       (codex--app-server-choose-plugin
        (codex--app-server-plugin-records result))))))

(defun codex--app-server-plugin-records (result)
  "Return plugin and marketplace records from plugin list RESULT."
  (apply #'append
         (mapcar
          (lambda (marketplace)
            (mapcar (lambda (plugin)
                      `((plugin . ,plugin) (marketplace . ,marketplace)))
                    (append (alist-get 'plugins marketplace) nil)))
          (append (alist-get 'marketplaces result) nil))))

(defun codex--app-server-plugin-label (record)
  "Return a completion label for plugin RECORD."
  (let* ((plugin (alist-get 'plugin record))
         (interface (alist-get 'interface plugin))
         (name (or (alist-get 'displayName interface)
                   (alist-get 'name plugin))))
    (format "%s [%s]"
            name
            (cond
             ((not (alist-get 'installed plugin)) "not installed")
             ((alist-get 'enabled plugin) "enabled")
             (t "disabled")))))

(defun codex--app-server-choose-plugin (records)
  "Choose and manage one plugin from RECORDS."
  (if (null records)
      (codex--app-server-insert-status "No Codex plugins available")
    (when-let* ((record (codex--app-server-read-object
                         "Plugin: " records #'codex--app-server-plugin-label))
                (plugin (alist-get 'plugin record)))
      (if (alist-get 'installed plugin)
          (codex--app-server-manage-installed-plugin plugin)
        (codex--app-server-install-plugin
         plugin (alist-get 'marketplace record))))))

(defun codex--app-server-manage-installed-plugin (plugin)
  "Prompt for and apply an action to installed PLUGIN."
  (let* ((enabled (alist-get 'enabled plugin))
         (action (completing-read
                  "Plugin action: "
                  (list (if enabled "Disable" "Enable") "Uninstall") nil t)))
    (pcase action
      ("Enable" (codex--app-server-set-plugin-enabled plugin t))
      ("Disable" (codex--app-server-set-plugin-enabled plugin nil))
      ("Uninstall" (when (yes-or-no-p
                           (format "Uninstall %s? " (alist-get 'name plugin)))
                     (codex--app-server-uninstall-plugin plugin))))))

(defun codex--app-server-set-plugin-enabled (plugin enabled)
  "Set PLUGIN enablement to ENABLED through the Codex config protocol."
  (codex--app-server-send-request
   "config/value/write"
   `((keyPath . ,(format "plugins.%s" (alist-get 'id plugin)))
     (value (enabled . ,(codex--app-server-json-boolean enabled)))
     (mergeStrategy . "upsert"))
   (lambda (_result error)
     (unless error
       (codex--app-server-refresh-mention-rows))
     (codex--app-server-insert-status
      (if error
          (format "Plugin update failed: %S" error)
        (format "%s %s"
                (alist-get 'name plugin)
                (if enabled "enabled" "disabled")))))))

(defun codex--app-server-install-plugin (plugin marketplace)
  "Install PLUGIN from MARKETPLACE through `plugin/install'."
  (when (yes-or-no-p (format "Install %s? " (alist-get 'name plugin)))
    (let ((path (alist-get 'path marketplace)))
      (codex--app-server-send-request
       "plugin/install"
       (append `((pluginName . ,(alist-get 'name plugin)))
               (if path
                   `((marketplacePath . ,path))
                 `((remoteMarketplaceName . ,(alist-get 'name marketplace)))))
       (lambda (_result error)
         (unless error
           (codex--app-server-refresh-mention-rows))
         (codex--app-server-insert-status
          (if error
              (format "Plugin installation failed: %S" error)
            (format "%s installed" (alist-get 'name plugin)))))))))

(defun codex--app-server-uninstall-plugin (plugin)
  "Uninstall PLUGIN through `plugin/uninstall'."
  (codex--app-server-send-request
   "plugin/uninstall" `((pluginId . ,(alist-get 'id plugin)))
   (lambda (_result error)
     (unless error
       (codex--app-server-refresh-mention-rows))
     (codex--app-server-insert-status
      (if error
          (format "Plugin uninstall failed: %S" error)
        (format "%s uninstalled" (alist-get 'name plugin)))))))

(defun codex--app-server-list-hooks ()
  "Open the native hook workflow using `hooks/list'."
  (codex--app-server-send-request
   "hooks/list" `((cwds . ,(vector (codex--app-server-current-cwd))))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Hook list failed: %S" error))
       (codex--app-server-choose-hook
        (codex--app-server-list-entry-items result 'hooks))))))

(defun codex--app-server-hook-label (hook)
  "Return a completion label for HOOK."
  (format "%s [%s, %s, %s]"
          (alist-get 'eventName hook)
          (alist-get 'source hook)
          (if (alist-get 'enabled hook) "enabled" "disabled")
          (alist-get 'trustStatus hook)))

(defun codex--app-server-choose-hook (hooks)
  "Choose and manage one hook from HOOKS."
  (if (null hooks)
      (codex--app-server-insert-status "No Codex hooks configured")
    (when-let* ((hook (codex--app-server-read-object
                       "Hook: " hooks #'codex--app-server-hook-label)))
      (let* ((enabled (alist-get 'enabled hook))
             (needs-trust
              (member (alist-get 'trustStatus hook) '("untrusted" "modified")))
             (actions
              (append (list (if enabled "Disable" "Enable") "View details")
                      (and needs-trust (list "Trust current version"))))
             (action (completing-read "Hook action: " actions nil t)))
        (pcase action
          ("Enable" (codex--app-server-set-hook-enabled hook t))
          ("Disable" (codex--app-server-set-hook-enabled hook nil))
          ("Trust current version" (codex--app-server-trust-hook hook))
          ("View details"
           (codex--app-server-display-output
            (codex--app-server-format-hooks (list hook)))))))))

(defun codex--app-server-hook-state-value (hook field value)
  "Return a hooks.state value updating HOOK FIELD to VALUE."
  (list (cons (alist-get 'key hook)
              (list (cons field value)))))

(defun codex--app-server-set-hook-enabled (hook enabled)
  "Set HOOK enablement to ENABLED through `config/batchWrite'."
  (codex--app-server-write-config
   `(((keyPath . "hooks.state")
      (value . ,(codex--app-server-hook-state-value
                 hook 'enabled (codex--app-server-json-boolean enabled)))
      (mergeStrategy . "upsert")))
   (lambda (_result error)
     (codex--app-server-insert-status
      (if error
          (format "Hook update failed: %S" error)
        (format "%s hook %s"
                (alist-get 'eventName hook)
                (if enabled "enabled" "disabled")))))))

(defun codex--app-server-trust-hook (hook)
  "Trust the current version of HOOK through `config/batchWrite'."
  (codex--app-server-write-config
   `(((keyPath . "hooks.state")
      (value . ,(codex--app-server-hook-state-value
                 hook 'trusted_hash (alist-get 'currentHash hook)))
      (mergeStrategy . "upsert")))
   (lambda (_result error)
     (codex--app-server-insert-status
      (if error
          (format "Hook trust update failed: %S" error)
        (format "%s hook trusted" (alist-get 'eventName hook)))))))

(defun codex--app-server-write-config (edits callback)
  "Persist config EDITS through `config/batchWrite', then run CALLBACK."
  (codex--app-server-send-request
   "config/batchWrite"
   `((edits . ,(vconcat edits)) (reloadUserConfig . t))
   callback))

(defun codex--app-server-format-hooks (hooks)
  "Return a readable listing of HOOKS."
  (if (null hooks)
      "No Codex hooks configured\n"
    (concat
     "Codex hooks\n\n"
     (mapconcat
      (lambda (hook)
        (format "%-18s %-9s %-10s %s"
                (alist-get 'eventName hook)
                (if (alist-get 'enabled hook) "enabled" "disabled")
                (alist-get 'trustStatus hook)
                (alist-get 'sourcePath hook)))
      hooks "\n")
     "\n")))

(defun codex--app-server-list-mcp-servers ()
  "List MCP server status through `mcpServerStatus/list'."
  (codex--app-server-send-request
   "mcpServerStatus/list"
   `((threadId . ,codex--app-server-thread-id) (detail . "full"))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "MCP status failed: %S" error))
       (codex--app-server-display-output
        (codex--app-server-format-mcp-servers
         (append (alist-get 'data result) nil)))))))

(defun codex--app-server-format-mcp-servers (servers)
  "Return a readable listing of MCP SERVERS."
  (if (null servers)
      "No MCP servers configured\n"
    (concat
     "MCP servers\n\n"
     (mapconcat
      (lambda (server)
        (format "%-24s %-12s %d tools, %d resources"
                (alist-get 'name server)
                (alist-get 'authStatus server)
                (length (alist-get 'tools server))
                (length (alist-get 'resources server))))
      servers "\n")
     "\n")))

(defun codex--app-server-list-background-terminals ()
  "List thread processes through `thread/backgroundTerminals/list'."
  (codex--app-server-send-request
   "thread/backgroundTerminals/list"
   `((threadId . ,codex--app-server-thread-id))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Background terminal list failed: %S" error))
       (codex--app-server-display-output
        (codex--app-server-format-background-terminals
         (append (alist-get 'data result) nil)))))))

(defun codex--app-server-format-background-terminals (terminals)
  "Return a readable listing of background TERMINALS."
  (if (null terminals)
      "No background terminals\n"
    (concat
     "Background terminals\n\n"
     (mapconcat
      (lambda (terminal)
        (format "%-12s pid %-7s %s\n  %s"
                (alist-get 'processId terminal)
                (or (alist-get 'osPid terminal) "-")
                (alist-get 'command terminal)
                (alist-get 'cwd terminal)))
      terminals "\n")
     "\n")))

(defun codex--app-server-stop-background-terminals ()
  "Stop active thread processes through the background-terminal protocol."
  (codex--app-server-send-request
   "thread/backgroundTerminals/list"
   `((threadId . ,codex--app-server-thread-id))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Background terminal list failed: %S" error))
       (codex--app-server-confirm-stop-background-terminals
        (append (alist-get 'data result) nil))))))

(defun codex--app-server-confirm-stop-background-terminals (terminals)
  "Confirm and terminate active background TERMINALS."
  (if (null terminals)
      (codex--app-server-insert-status "No background terminals to stop")
    (when (yes-or-no-p (format "Stop %d background terminal%s? "
                               (length terminals)
                               (if (= (length terminals) 1) "" "s")))
      (let ((remaining (length terminals))
            (failures 0))
        (dolist (terminal terminals)
          (codex--app-server-send-request
           "thread/backgroundTerminals/terminate"
           `((threadId . ,codex--app-server-thread-id)
             (processId . ,(alist-get 'processId terminal)))
           (lambda (_result error)
             (when error
               (cl-incf failures)
               (codex--app-server-insert-status
                (format "Background terminal stop failed: %S" error)))
             (cl-decf remaining)
             (when (and (zerop remaining) (zerop failures))
               (codex--app-server-insert-status
                "Background terminals stopped")))))))))

(defun codex--app-server-list-experimental-features ()
  "List and toggle features through the experimental-feature protocol."
  (codex--app-server-send-request
   "experimentalFeature/list" `((threadId . ,codex--app-server-thread-id))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Experimental feature list failed: %S" error))
       (codex--app-server-choose-experimental-feature
        (append (alist-get 'data result) nil))))))

(defun codex--app-server-feature-label (feature)
  "Return a completion label for experimental FEATURE."
  (format "%s [%s, %s]"
          (or (alist-get 'displayName feature) (alist-get 'name feature))
          (alist-get 'stage feature)
          (if (alist-get 'enabled feature) "enabled" "disabled")))

(defun codex--app-server-choose-experimental-feature (features)
  "Choose and toggle one experimental feature from FEATURES."
  (if (null features)
      (codex--app-server-insert-status "No experimental Codex features")
    (when-let* ((feature (codex--app-server-read-object
                          "Experimental feature: "
                          features #'codex--app-server-feature-label))
                (name (alist-get 'name feature)))
      (codex--app-server-persist-experimental-feature
       feature (not (alist-get 'enabled feature))))))

(defun codex--app-server-persist-experimental-feature (feature enabled)
  "Persist FEATURE as ENABLED, then update the app-server process."
  (let* ((name (alist-get 'name feature))
         (value (if (and (not enabled)
                         (not (alist-get 'defaultEnabled feature)))
                    nil
                  (codex--app-server-json-boolean enabled))))
    (codex--app-server-write-config
     `(((keyPath . ,(format "features.%s" name))
        (value . ,value)
        (mergeStrategy . "replace")))
     (lambda (_result error)
       (if error
           (codex--app-server-insert-status
            (format "Experimental feature update failed: %S" error))
         (codex--app-server-set-experimental-feature-runtime
          name enabled))))))

(defun codex--app-server-set-experimental-feature-runtime (name enabled)
  "Set runtime feature NAME enablement to ENABLED."
  (codex--app-server-send-request
   "experimentalFeature/enablement/set"
   `((enablement
      (,name . ,(codex--app-server-json-boolean enabled))))
   (lambda (_result error)
     (codex--app-server-insert-status
      (if error
          (format "Experimental runtime update failed: %S" error)
        (format "%s %s" name (if enabled "enabled" "disabled")))))))

(defun codex--app-server-open-memories ()
  "Discover memory support before opening the memory settings controls."
  (codex--app-server-read-memory-feature
   (list :thread-id codex--app-server-thread-id
         :cwd (codex--app-server-current-cwd))))

(defun codex--app-server-read-memory-feature (context &optional cursor)
  "Read memory feature state for CONTEXT, continuing from optional CURSOR."
  (codex--app-server-send-request
   "experimentalFeature/list"
   `((threadId . ,(plist-get context :thread-id))
     ,@(when cursor `((cursor . ,cursor))))
   (lambda (result error)
     (when (equal (plist-get context :thread-id) codex--app-server-thread-id)
       (if error
           (codex--app-server-insert-status
            (format "Memory feature discovery failed: %S" error))
         (let ((feature (cl-find "memories" (append (alist-get 'data result) nil)
                                 :key (lambda (entry) (alist-get 'name entry))
                                 :test #'equal))
               (next (alist-get 'nextCursor result)))
           (cond
            (feature
             (if (eq (alist-get 'enabled feature) t)
                 (codex--app-server-read-memory-settings context)
               (run-at-time 0 nil #'codex--app-server-show-memory-controls
                            (current-buffer) context nil)))
            ((and next (not (equal next cursor)))
             (codex--app-server-read-memory-feature context next))
            (t (codex--app-server-insert-status
                "Server did not advertise memory feature state")))))))))

(defun codex--app-server-enable-memories ()
  "Offer to enable memories for future threads without changing this thread."
  (when (yes-or-no-p "Enable memories for new threads? This thread is unchanged. ")
    (codex--app-server-write-config
     '(((keyPath . "features.memories") (value . t) (mergeStrategy . "replace")))
     (lambda (result error)
       (codex--app-server-insert-status
        (cond
         (error (format "Failed to save memory enablement: %S" error))
         ((equal (alist-get 'status result) "ok")
          "Memories enabled for new threads; this thread is unchanged")
         (t (format "Memory enablement saved but overridden: %s"
                    (codex--app-server-config-write-warning result)))))))))

(defun codex--app-server-show-memory-controls (buffer context enabled)
  "Show memory controls in BUFFER for CONTEXT when its thread is still current.
ENABLED selects settings controls instead of the feature-enable prompt."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (equal (plist-get context :thread-id) codex--app-server-thread-id)
        (if enabled
            (codex--app-server-memory-settings-menu context)
          (codex--app-server-enable-memories))))))

(defun codex--app-server-config-write-warning (result)
  "Return the server's overridden-config explanation from RESULT."
  (or (alist-get 'message (alist-get 'overriddenMetadata result))
      (format "%S" (alist-get 'status result))))

(defun codex--app-server-read-memory-settings (context &optional saved)
  "Read effective memory configuration for CONTEXT.
When SAVED is non-nil, reconcile an overridden write instead of opening
controls."
  (codex--app-server-send-request
   "config/read"
   `((cwd . ,(plist-get context :cwd)) (includeLayers . :json-false))
   (lambda (result error)
     (if (or error (not (assq 'config result))
             (and saved (not (assq 'memories (alist-get 'config result)))))
         (codex--app-server-insert-status
          (format "%s: %S"
                  (if saved "Memory settings saved, but effective settings could not be read"
                    "Memory settings could not be read")
                  (or error "Response omitted effective memory configuration")))
       (let* ((memories (alist-get 'memories (alist-get 'config result)))
              (use (codex--app-server-memory-config-value
                    'use_memories memories))
              (generate (codex--app-server-memory-config-value
                         'generate_memories memories)))
         (if saved
             (codex--app-server-apply-memory-generation context use generate t)
           (when (equal (plist-get context :thread-id) codex--app-server-thread-id)
             (run-at-time 0 nil #'codex--app-server-show-memory-controls
                          (current-buffer)
                          (append context (list :use use :generate generate))
                          t))))))))

(defun codex--app-server-memory-config-value (key memories)
  "Read boolean KEY from MEMORIES, using Codex's true default for null or absence."
  (if (or (not (assq key memories)) (eq (alist-get key memories) :json-null))
      t
    (eq (alist-get key memories) t)))

(defun codex--app-server-memory-settings-menu (context)
  "Edit memory settings from CONTEXT, saving only on explicit selection."
  (let ((use (plist-get context :use))
        (generate (plist-get context :generate))
        done)
    (while (not done)
      (pcase (car (read-multiple-choice
                   (format "Memories: use %s, generate %s. "
                           (if use "on" "off") (if generate "on" "off"))
                   '((?u "Use memories" "Toggle use in new threads")
                     (?g "Generate memories" "Toggle generation, including this thread")
                     (?s "Save" "Save both settings")
                     (?r "Reset all memories" "Clear local memory files and summaries")
                     (?q "Cancel" "Keep settings unchanged"))))
        (?u (setq use (not use)))
        (?g (setq generate (not generate)))
        (?s (setq done t)
            (codex--app-server-save-memory-settings context use generate))
        (?r (when (codex--app-server-reset-memories) (setq done t)))
        (?q (setq done t))))))

(defun codex--app-server-save-memory-settings (context use generate)
  "Persist memory USE and GENERATE settings originally read in CONTEXT."
  (if (and (eq use (plist-get context :use))
           (eq generate (plist-get context :generate)))
      (codex--app-server-insert-status "Memory settings unchanged")
    (codex--app-server-write-config
     `(((keyPath . "memories.use_memories")
        (value . ,(codex--app-server-json-boolean use)) (mergeStrategy . "replace"))
       ((keyPath . "memories.generate_memories")
        (value . ,(codex--app-server-json-boolean generate)) (mergeStrategy . "replace")))
     (lambda (result error)
       (cond
        (error (codex--app-server-insert-status
                (format "Failed to save memory settings: %S" error)))
        ((equal (alist-get 'status result) "ok")
         (codex--app-server-apply-memory-generation context use generate))
        (t
         (codex--app-server-insert-status
          (format "Memory settings saved but overridden: %s"
                  (codex--app-server-config-write-warning result)))
         (codex--app-server-read-memory-settings context t)))))))

(defun codex--app-server-apply-memory-generation (context use generate &optional overridden)
  "Apply effective GENERATE state from CONTEXT and report USE state.
When OVERRIDDEN is non-nil, describe effective rather than requested settings."
  (let ((summary (format "%s memory settings: use %s (new threads), generate %s"
                         (if overridden "Effective" "Saved")
                         (if use "on" "off") (if generate "on" "off")))
        (thread-id (plist-get context :thread-id)))
    (cond
     ((eq generate (plist-get context :generate))
      (codex--app-server-insert-status summary))
     ((or (null thread-id) (not (equal thread-id codex--app-server-thread-id)))
      (codex--app-server-insert-status
       (concat summary "; original thread is no longer displayed, so it was not updated")))
     (t
      (codex--app-server-send-request
       "thread/memoryMode/set"
       `((threadId . ,thread-id) (mode . ,(if generate "enabled" "disabled")))
       (lambda (_result error)
         (codex--app-server-insert-status
          (if error
              (format "Memory settings saved, but current-thread update failed: %S" error)
            (concat summary "; current thread updated")))))))))

(defun codex--app-server-reset-memories ()
  "Confirm and clear local memories while leaving existing threads intact.
Return non-nil only when a reset was requested."
  (when (yes-or-no-p
         "Reset all local memory files and summaries? Existing threads stay intact. ")
    (codex--app-server-send-request
     "memory/reset" nil
     (lambda (_result error)
       (codex--app-server-insert-status
        (if error (format "Failed to reset memories: %S" error)
          "Reset local memories"))))
    t))

(defun codex--app-server-read-config ()
  "Read the effective Codex configuration through `config/read'."
  (codex--app-server-send-request
   "config/read"
   `((cwd . ,(codex--app-server-current-cwd)) (includeLayers . t))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Config read failed: %S" error))
       (codex--app-server-display-output
        (concat "Effective Codex configuration\n\n"
                (pp-to-string result)))))))

(defun codex--app-server-send-feedback ()
  "Collect feedback and upload it through `feedback/upload'."
  (let ((classification
         (completing-read "Feedback type: "
                          '("bug" "bad_result" "good_result"
                            "safety_check" "other")
                          nil t))
        (reason (read-string "Feedback: "))
        (include-logs (yes-or-no-p "Include Codex logs? ")))
    (codex--app-server-send-request
     "feedback/upload"
     `((classification . ,classification)
       (reason . ,reason)
       (includeLogs . ,(codex--app-server-json-boolean include-logs))
       (threadId . ,codex--app-server-thread-id))
     (lambda (_result error)
       (codex--app-server-insert-status
        (if error
            (format "Feedback upload failed: %S" error)
          "Feedback uploaded"))))))

(defun codex--app-server-logout ()
  "Log out through `account/logout' after confirmation."
  (when (yes-or-no-p "Log out of Codex? ")
    (codex--app-server-dismiss-verifications t)
    (codex--app-server-send-request
     "account/logout" '()
     (lambda (_result error)
       (codex--app-server-insert-status
        (if error (format "Logout failed: %S" error) "Logged out of Codex"))))))

(defun codex--app-server-toggle-fast-mode ()
  "Toggle fast service tier for the current thread."
  (let* ((current (or codex--app-server-service-tier
                      (codex--app-server-config-string "service_tier")))
         (enabled (not (equal current "fast")))
         (tier (and enabled "fast")))
    (codex--app-server-write-config
     `(((keyPath . "service_tier")
        (value . ,tier)
        (mergeStrategy . "replace")))
     (lambda (_result error)
       (if error
           (codex--app-server-insert-status
            (format "Fast mode config update failed: %S" error))
         (codex--app-server-apply-fast-mode tier enabled))))))

(defun codex--app-server-apply-fast-mode (tier enabled)
  "Apply service TIER to the thread and report whether fast mode is ENABLED."
  (let ((thread codex--app-server-thread-id))
    (unless thread (user-error "No active Codex thread"))
    (codex--app-server-send-request
     "thread/settings/update"
     `((threadId . ,thread) (serviceTier . ,tier))
     (lambda (_result error)
       (when (equal thread codex--app-server-thread-id)
         (if error
             (codex--app-server-insert-status
              (format "Fast mode update failed: %S" error))
           (codex--app-server-record-tier `((serviceTier . ,tier)))
           (codex--app-server-insert-status
            (if enabled "Fast mode enabled" "Fast mode disabled"))))))))

(defun codex--app-server-read-usage ()
  "Read Codex account usage through `account/usage/read'."
  (codex--app-server-send-request
   "account/usage/read" nil
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Usage read failed: %S" error))
       (codex--app-server-display-output
        (concat "Codex account usage\n\n" (pp-to-string result)))))))

(defun codex--app-server-delete-thread ()
  "Delete the current Codex thread through `thread/delete'."
  (when (yes-or-no-p "Permanently delete this Codex thread? ")
    (codex--app-server-thread-request
     "thread/delete" nil "Thread deleted")))

(defconst codex--app-server-review-presets
  '(("Review against a base branch  (PR Style)" . baseBranch)
    ("Review uncommitted changes" . uncommittedChanges)
    ("Review a commit" . commit)
    ("Custom review instructions" . custom))
  "Review presets offered by `/review', worded as the CLI words them.
Captured from the CLI's own picker; each maps to one `ReviewTarget'
variant accepted by `review/start'.")

(defun codex--app-server-start-review (argument)
  "Start a code review through `review/start'.
ARGUMENT, when given, is used as custom review instructions and skips the
preset picker.

`/review' previously sent an ordinary turn with a hand-written prompt, so
it was a cosmetic alias: no preset choice, no base-branch or commit
target, and none of the review framing the server applies.  The server
answers with the review thread and turn, and brackets the work with
`enteredReviewMode' and `exitedReviewMode' items."
  (if codex--app-server-thread-id
      (let ((target (if (string-empty-p argument)
                        (codex--app-server-read-review-target)
                      `((custom . ((instructions . ,argument)))))))
        (codex--app-server-send-request
         "review/start"
         `((threadId . ,codex--app-server-thread-id)
           (target . ,target))
         (lambda (_result error)
           (when error
             (codex--app-server-insert-status
              (format "Review failed: %S" error))))))
    (message "No active Codex thread")))

(defun codex--app-server-read-review-target ()
  "Prompt for a review preset and return its `review/start' target."
  (let* ((selection (completing-read "Select a review preset: "
                                     codex--app-server-review-presets nil t))
         (preset (alist-get selection codex--app-server-review-presets
                            nil nil #'equal)))
    (pcase preset
      ('uncommittedChanges '((uncommittedChanges . ())))
      ('baseBranch
       `((baseBranch . ((branch . ,(read-string "Base branch: " "main"))))))
      ('commit
       `((commit . ((sha . ,(read-string "Commit sha: "))))))
      ('custom
       `((custom . ((instructions . ,(read-string "Review instructions: ")))))))))

(defun codex--app-server-unarchive-thread ()
  "Pick an archived thread and unarchive it.
`thread/list' returns only unarchived threads by default, so `/resume'
never offers an archived one: archiving used to be a one-way trip out of
the resume picker with nothing in codex.el able to reverse it."
  (codex--app-server-send-request
   "thread/list"
   `((cwd . ,codex--buffer-directory)
     (limit . 30)
     (archived . t)
     (sortKey . "updated_at")
     (sortDirection . "desc"))
   (lambda (result error)
     (cond
      (error (codex--app-server-insert-status
              (format "Archived thread list failed: %S" error)))
      ((null (append (alist-get 'data result) nil))
       (codex--app-server-insert-status "No archived Codex threads found"))
      (t (codex--app-server-prompt-unarchive (alist-get 'data result)))))))

(defun codex--app-server-prompt-unarchive (threads)
  "Prompt to pick one of THREADS and unarchive it."
  (let* ((choices (mapcar (lambda (thread)
                            (cons (codex--app-server-thread-label thread) thread))
                          (append threads nil)))
         (selection (completing-read "Unarchive thread: " choices nil t))
         (thread (cdr (assoc selection choices))))
    (when-let* ((id (alist-get 'id thread)))
      (codex--app-server-send-request
       "thread/unarchive" `((threadId . ,id))
       (lambda (_result error)
         (codex--app-server-insert-status
          (if error (format "Unarchive failed: %S" error)
            (format "Thread unarchived: %s" id))))))))

(defun codex--app-server-clear-goal ()
  "Clear this thread's goal.
The server answers with whether a goal was actually cleared, so nothing is
reported as cleared when none was set."
  (codex--app-server-thread-request-with
   "thread/goal/clear" nil
   (lambda (result)
     (if (eq (alist-get 'cleared result) t) "Goal cleared" "No goal was set"))))

(defun codex--app-server-thread-request-with (method extra describe)
  "Send thread request METHOD with EXTRA, reporting (DESCRIBE RESULT)."
  (if codex--app-server-thread-id
      (codex--app-server-send-request
       method
       (cons `(threadId . ,codex--app-server-thread-id) extra)
       (lambda (result error)
         (codex--app-server-insert-status
          (if error (format "%s failed: %S" method error)
            (funcall describe result)))))
    (message "No active Codex thread")))

(defun codex--app-server-thread-request (method extra ok-message)
  "Send thread request METHOD with EXTRA params, reporting OK-MESSAGE on success."
  (if codex--app-server-thread-id
      (codex--app-server-send-request
       method
       (cons `(threadId . ,codex--app-server-thread-id) extra)
       (lambda (_result error)
         (codex--app-server-insert-status
          (if error (format "%s failed: %S" method error) ok-message))))
    (message "No active Codex thread")))

(defun codex-app-server-attach-mention ()
  "Attach a file mention to the next app-server turn input."
  (interactive)
  (let ((path (expand-file-name (read-file-name "Mention file: "))))
    (setq codex--app-server-pending-mentions
          (append codex--app-server-pending-mentions
                  (list (cons (file-name-nondirectory path) path))))
    (message "File mentioned for next Codex turn: %s" path)))

(defun codex--app-server-toggle-raw ()
  "Toggle raw (unrendered) Markdown display for new messages."
  (setq-local codex-app-server-render-markdown
              (not codex-app-server-render-markdown))
  (codex--app-server-insert-status
   (format "Markdown rendering %s"
           (if codex-app-server-render-markdown "enabled" "disabled (raw)"))))

(defun codex--app-server-slash-prompt (command argument)
  "Return a prompt for a slash COMMAND that maps to a turn, with ARGUMENT."
  (pcase command
    ("/init" "Create an AGENTS.md describing how to work in this repository.")
    ("/review"
     (concat "Review the current working tree changes for bugs and issues."
             (unless (string-empty-p argument) (concat " " argument))))
    (_ argument)))

(defun codex--app-server-compact ()
  "Request conversation compaction for the current thread."
  (if codex--app-server-thread-id
      (codex--app-server-send-request
       "thread/compact/start"
       `((threadId . ,codex--app-server-thread-id))
       (lambda (_result error)
         (codex--app-server-insert-status
          (if error (format "Compact failed: %S" error)
            "Compacting conversation…"))))
    (message "No active Codex thread")))

(defun codex--app-server-show-status ()
  "Insert a session status line, asking the server which account is active.
The CLI's own `/status' panel reports the account as \"EMAIL (Plan)\", which
`account/read' supplies.  The rest of that panel -- permissions, the
AGENTS.md path, per-model limits -- is still missing here."
  (codex--app-server-insert-status (codex--app-server-status-text)))

(defun codex--app-server-send-skill-extra-roots ()
  "Tell the server about `codex-skill-extra-roots'.
Skills outside the roots the CLI discovers itself are invisible to the
agent otherwise, even when Emacs knows where they are.  The server expects
absolute paths under the key `extraRoots', and answers by emitting
`skills/changed'."
  (when (and codex-skill-extra-roots
             (process-live-p codex--app-server-process))
    (codex--app-server-send-request
     "skills/extraRoots/set"
     `((extraRoots . ,(vconcat (mapcar #'expand-file-name
                                       codex-skill-extra-roots))))
     (lambda (_result error)
       (when error
         (codex--app-server-insert-status
          (format "Setting skill roots failed: %S" error)))))))

(defun codex--app-server-request-account ()
  "Ask the server which account is active and record it for `/status'.
Asked once when the thread starts, so `/status' can stay synchronous:
fetching on demand would leave the first `/status' of a session with
nothing to print until the reply landed."
  (when (process-live-p codex--app-server-process)
    (let ((buffer (current-buffer)))
      (codex--app-server-send-request
       "account/read" nil
       (lambda (result error)
         (when (buffer-live-p buffer)
           (with-current-buffer buffer
             (if error
                 (progn
                   (setq codex--app-server-account nil)
                   (codex--app-server-insert-status
                    (format "Account refresh failed: %S" error)))
               (setq codex--app-server-account
                     (alist-get 'account result))))))))))

(defun codex--app-server-status-text ()
  "Return the session status line."
  (format "model %s · %s tokens%s%s · %s"
          (or codex--app-server-current-model-id codex-model "default")
          (or codex--app-server-token-usage 0)
          (if codex--app-server-rate-limit
              (format " · %s%% rate limit" codex--app-server-rate-limit)
            "")
          (or (codex--app-server-account-text) "")
          (abbreviate-file-name (or codex--buffer-directory default-directory))))

(defun codex--app-server-account-text ()
  "Return \" · EMAIL (PLAN)\" for the active account, or nil when unknown."
  (when-let* ((account codex--app-server-account)
              (email (alist-get 'email account)))
    (let ((plan (alist-get 'planType account)))
      (format " · %s%s" email
              (if plan (format " (%s)" (capitalize plan)) "")))))

(defun codex--app-server-show-diff ()
  "Render the diff of changes made in this thread, as the CLI's `/diff' does.
The server reports it through `turn/diff/updated', which covers only what
the agent changed.  Shelling out to `git diff' instead would include
edits the user made before the turn: with an unrelated uncommitted change
present the CLI reports \"No changes detected.\", so the working tree is
not what it shows."
  (let ((diff (string-trim-right (or codex--app-server-turn-diff ""))))
    (if (string-empty-p diff)
        (codex--app-server-insert-status "No changes detected.")
      (codex--app-server-insert-status "Turn diff")
      (codex--app-server-render-diff diff))))

(defun codex--app-server-turn-diff-updated (params)
  "Record the turn diff reported by PARAMS.
The server resends the whole diff as it grows, so this replaces rather
than appends."
  (setq codex--app-server-turn-diff (alist-get 'diff params)))

(defun codex--app-server-refresh-model-cache ()
  "Prefetch model metadata used by reasoning up/down."
  (when (and (process-live-p codex--app-server-process)
             (not codex--app-server-model-list-request-p))
    (codex--app-server-request-models-for-reasoning)))

(defun codex--app-server-change-model ()
  "Pick a model with `model/list' and apply it via `thread/settings/update'."
  (codex--app-server-send-request
   "model/list" '((limit . 50))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Model list failed: %S" error))
       (setq codex--app-server-model-cache
             (append (alist-get 'data result) nil))
       (codex--app-server-prompt-model codex--app-server-model-cache)))))

(defun codex--app-server-prompt-model (models)
  "Prompt to pick one of MODELS and apply it to the current thread."
  (if (null models)
      (codex--app-server-insert-status "No Codex models available")
    (let* ((choices (mapcar (lambda (model)
                              (cons (or (alist-get 'displayName model)
                                        (alist-get 'model model))
                                    model))
                            (append models nil)))
           (selection (completing-read "Codex model: " choices nil t))
           (model (cdr (assoc selection choices))))
      (when model
        (codex--app-server-apply-model
         model (codex--app-server-prompt-model-effort model))))))

(defun codex--app-server-prompt-model-effort (model)
  "Prompt for a reasoning effort supported by MODEL."
  (when-let* ((efforts (codex--app-server-model-efforts model)))
    (let ((default (or (and (member codex-reasoning-effort efforts)
                            codex-reasoning-effort)
                       (alist-get 'defaultReasoningEffort model)
                       (car efforts))))
      (completing-read "Reasoning effort: " efforts nil t nil nil default))))

(defun codex--app-server-model-efforts (model)
  "Return the reasoning efforts advertised for MODEL."
  (delq nil
        (mapcar (lambda (option)
                  (alist-get 'reasoningEffort option))
                (append (alist-get 'supportedReasoningEfforts model) nil))))

(defun codex--app-server-apply-model (model &optional effort)
  "Apply MODEL and optional EFFORT via `thread/settings/update'."
  (let* ((id (or (alist-get 'model model) (alist-get 'id model)))
         (mode codex--app-server-collaboration-mode)
         (effective-effort (if (equal mode "plan") codex-reasoning-effort
                             (or effort codex-reasoning-effort)))
         (params `((threadId . ,codex--app-server-thread-id) (model . ,id))))
    (when (or effort mode)
      (setq params (append params `((effort . ,effective-effort)))))
    (when mode
      (setq params
            (append params
                    `((collaborationMode
                       . ,(codex--app-server-collaboration-settings
                           mode id effective-effort))))))
    (codex--app-server-send-request
     "thread/settings/update"
     params
     (lambda (_result error)
       (if error
           (codex--app-server-insert-status
            (format "Model change failed: %S" error))
         (setq-local codex-model id)
         (setq-local codex--app-server-current-model-id id)
         (when effort
           (setq codex--app-server-default-effort effort))
         (when (or effort mode)
           (setq-local codex-reasoning-effort effective-effort)
           (setq codex--app-server-current-reasoning-effort effective-effort))
         (codex--app-server-refresh-footer)
         (codex--app-server-insert-status
          (if effective-effort
              (format "Model set to %s (%s reasoning)" id effective-effort)
            (format "Model set to %s" id))))))))

(defun codex--app-server-copy-last-message ()
  "Copy the most recent assistant message text to the kill ring."
  (if (and codex--app-server-last-agent-message
           (not (string-empty-p codex--app-server-last-agent-message)))
      (progn (kill-new codex--app-server-last-agent-message)
             (message "Copied last Codex message"))
    (message "No Codex message to copy")))

(defun codex-app-server-transcript ()
  "View this session with full command details, leaving the draft untouched."
  (interactive)
  (let ((source (current-buffer))
        (end (codex--app-server-output-point))
        (blocks (reverse codex--app-server-command-blocks))
        (start (point-min))
        (buffer (generate-new-buffer "*Codex transcript*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (let* ((title "/ T R A N S C R I P T /")
               (width (codex--app-server-display-width)))
          (insert (truncate-string-to-width
                   (concat title (apply #'concat (make-list (/ width 2) " /"))) width)
                  "\n"))
        (dolist (block blocks)
          (pcase-let ((`(,from ,to ,item) block))
            (when (and (eq source (marker-buffer from))
                       (<= start from to end))
              (insert-buffer-substring source start from)
              (codex--app-server-ensure-section-break)
              (goto-char (point-max))
              (codex--app-server-transcript-command item)
              ;; Exploration groups keep their final newline outside the
              ;; block, whereas a Ran block includes it.
              (when (eq (with-current-buffer source (char-before to)) ?\n)
                (insert "\n"))
              (setq start to))))
        (insert-buffer-substring source start end)
        ;; The CLI omits the startup tip from the detailed view.
        (when-let* ((tip (text-property-any (point-min) (point-max) 'codex-startup-tip t)))
          (delete-region tip (next-single-property-change tip 'codex-startup-tip nil (point-max)))))
      (local-set-key (kbd "<f3>") #'isearch-forward)
      (goto-char (point-max)))
    (view-buffer buffer #'kill-buffer)))

(defun codex--app-server-transcript-command (item)
  "Insert the original command, full result and completion details for ITEM."
  (let ((exit (alist-get 'exitCode item))
        (duration (alist-get 'durationMs item))
        (output (codex--app-server-string-or-empty (alist-get 'aggregatedOutput item))))
    (insert "$ " (codex--app-server-command-display item) "\n" output)
    (unless (bolp) (insert "\n"))
    (insert (cond ((not (integerp exit)) (or (alist-get 'status item) ""))
                  ((zerop exit) "✓")
                  (t (format "✗ (%d)" exit)))
            (cond ((not (numberp duration)) "")
                  ((< duration 1000) (format " • %dms" duration))
                  (t (format " • %.2fs" (/ duration 1000.0)))))))

(defun codex-app-server-expand-output ()
  "Show the full output of the folded Codex command block at point."
  (interactive)
  (let ((id (get-text-property (point) 'codex-output-id)))
    (if (and id (hash-table-p codex--app-server-full-outputs)
             (gethash id codex--app-server-full-outputs))
        (codex--app-server-display-output
         (gethash id codex--app-server-full-outputs))
      (message "No expandable Codex output at point"))))

(defun codex--app-server-display-output (output)
  "Display full command OUTPUT in a dedicated view buffer."
  (let ((buffer (get-buffer-create "*codex-output*")))
    (with-current-buffer buffer
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert output)
        (goto-char (point-min)))
      (view-mode 1))
    (display-buffer buffer)))

(defun codex--app-server-input-text ()
  "Return the text currently in the app-server input region."
  (if (and (markerp codex--app-server-input-marker)
           (marker-position codex--app-server-input-marker))
      (concat
       (buffer-substring-no-properties
        codex--app-server-input-marker
        (codex--app-server-input-decoration-start-position))
       (buffer-substring-no-properties
        (codex--app-server-input-decoration-end-position)
        (point-max)))
    ""))

(defun codex--app-server-input-decoration-start-position ()
  "Return the start of app-server input decoration, or `point-max'."
  (if (and (markerp codex--app-server-input-decoration-start)
           (marker-position codex--app-server-input-decoration-start))
      (marker-position codex--app-server-input-decoration-start)
    (point-max)))

(defun codex--app-server-input-decoration-end-position ()
  "Return the end of app-server input decoration, or `point-max'."
  (if (and (markerp codex--app-server-input-decoration-end)
           (marker-position codex--app-server-input-decoration-end))
      (marker-position codex--app-server-input-decoration-end)
    (point-max)))

(defun codex--app-server-prompt-input ()
  "Return meaningful pending input in the app-server buffer, or nil."
  (let ((text (string-trim (codex--app-server-input-text))))
    (unless (string-empty-p text)
      text)))

(defun codex--app-server-input-active-p ()
  "Return non-nil when this buffer has a live app-server input region."
  (and (markerp codex--app-server-input-marker)
       (marker-position codex--app-server-input-marker)))

(defun codex--app-server-clear-input ()
  "Delete the text in the app-server input region."
  (when (and (markerp codex--app-server-input-marker)
             (marker-position codex--app-server-input-marker))
    (let ((inhibit-read-only t))
      (delete-region (codex--app-server-input-decoration-end-position)
                     (point-max))
      (delete-region codex--app-server-input-marker
                     (codex--app-server-input-decoration-start-position)))))

(defun codex--app-server-render-header (thread)
  "Render the app-server session header from THREAD metadata."
  (let* ((version (or (alist-get 'cli_version codex--app-server-header-metadata)
                      (codex--app-server-codex-version codex--app-server-user-agent)))
         (directory (or (alist-get 'cwd thread)
                        (codex--app-server-header-directory-label
                         codex--app-server-header-metadata)))
         (codex--app-server-output-marker
          (if codex--app-server-startup-submissions
              (copy-marker (point-min) t)
            codex--app-server-output-marker)))
    (codex--app-server-insert
     (concat "\n  " (propertize ">_ " 'face 'codex-app-server-command-face)
             (propertize "OpenAI Codex" 'face 'bold)
             (propertize (concat (when version (format " (v%s)" version))
                                 "\n     " (abbreviate-file-name (directory-file-name directory))
                                 "\n\n")
                         'face 'codex-app-server-header-face)))
    ;; This is release-specific TUI copy, not a field in thread/start.
    (when (equal version "0.179.0")
      (let* ((text (concat "Tip: Maximize usage with GPT-6.1 Sol. Try it on complex "
                           "work for near-Astra performance at a lower cost."))
             (rows (codex--app-server-wrap-cell
                    text (max 4 (- (codex--app-server-display-width) 2))))
             (tip (concat "  " (string-join rows "\n  ") "\n\n")))
        (put-text-property 2 6 'face '(bold codex-app-server-accent-face) tip)
        (codex--app-server-insert (propertize tip 'codex-startup-tip t))))))

(defun codex--app-server-codex-version (user-agent)
  "Return the Codex version parsed from USER-AGENT, or nil when absent."
  (when (and (stringp user-agent)
             (string-match "/\\([0-9]+\\.[0-9]+\\.[0-9]+\\)" user-agent))
    (match-string 1 user-agent)))

(defun codex--app-server-header-model-label (_thread metadata)
  "Return the model label for the app-server header from METADATA."
  (or codex--app-server-current-model-id
      (alist-get 'model metadata)
      codex-model
      (codex--app-server-config-string "model")
      "default"))

(defun codex--app-server-header-effort (metadata)
  "Return the reasoning effort label for the app-server header."
  (or codex--app-server-current-reasoning-effort
      (alist-get 'reasoning_effort metadata)
      (alist-get 'effort metadata)
      codex-reasoning-effort
      (codex--app-server-config-string "model_reasoning_effort")))

(defun codex--app-server-header-directory-label (metadata)
  "Return the abbreviated working directory for the app-server header."
  (abbreviate-file-name
   (or (alist-get 'cwd metadata) codex--buffer-directory default-directory)))

(defun codex--app-server-transcript-header-metadata (file)
  "Return header metadata parsed from transcript FILE."
  (let (metadata)
    (when (and (stringp file) (file-readable-p file))
      (with-temp-buffer
        (insert-file-contents file)
        (dolist (line (split-string (buffer-string) "\n" t))
          (when-let* ((entry (ignore-errors
                               (json-parse-string line
                                                  :object-type 'alist
                                                  :array-type 'list
                                                  :null-object nil
                                                  :false-object nil)))
                      (payload (alist-get 'payload entry)))
            (pcase (alist-get 'type entry)
              ("session_meta"
               (dolist (key '(cli_version cwd model_provider))
                 (when-let* ((value (alist-get key payload)))
                   (unless (alist-get key metadata)
                     (push (cons key value) metadata)))))
              ("turn_context"
               (dolist (pair `((model . ,(alist-get 'model payload))
                               (effort . ,(alist-get 'effort payload))
                               (reasoning_effort
                                . ,(alist-get
                                    'reasoning_effort
                                    (alist-get
                                     'settings
                                     (alist-get 'collaboration_mode
                                                payload))))))
                 (when-let* ((value (cdr pair)))
                   (setf (alist-get (car pair) metadata) value)))))))))
    metadata))

(defun codex--app-server-config-string (key)
  "Return top-level string value KEY from the Codex config.toml."
  (when (and (boundp 'codex-hooks-config-path)
             (stringp codex-hooks-config-path))
    (let ((file (expand-file-name codex-hooks-config-path)))
      (when (file-readable-p file)
        (with-temp-buffer
          (insert-file-contents file)
          (goto-char (point-min))
          (let ((limit (or (save-excursion
                             (when (re-search-forward
                                    "^[[:space:]]*\\[" nil t)
                               (match-beginning 0)))
                           (point-max))))
            (let ((quoted-key (regexp-quote key)))
              (when (re-search-forward
                     (format
                      (concat "^[[:space:]]*\\(?:%s\\|\"%s\"\\|'%s'\\)"
                              "[[:space:]]*=[[:space:]]*"
                              "\\(?:\"\\([^\"]*\\)\"\\|'\\([^']*\\)'\\)")
                     quoted-key quoted-key quoted-key)
                     limit t)
                (or (match-string 1) (match-string 2))))))))))

(defun codex--app-server-turn-started (params)
  "Record app-server turn startup PARAMS and begin the status indicator."
  (codex--app-server-clear-prediction)
  (let ((turn (alist-get 'turn params)))
    (setq codex--app-server-turn-start-pending-p nil)
    (setq codex--app-server-current-turn-id (alist-get 'id turn))
    (setq codex--app-server-running-commands nil)
    (setq codex--app-server-turn-active-p t)
    (setq codex--app-server-turn-diff nil)
    (setq codex--app-server-turn-start-time (float-time))
    (codex--app-server-start-status-timer)
    (codex--app-server-update-status-overlay)
    (force-mode-line-update)))

(defun codex--app-server-turn-completed (params)
  "Record completion from PARAMS and flush queued input."
  (codex--app-server-cleanup-active-image-files)
  (setq codex--app-server-turn-start-pending-p nil)
  (setq codex--app-server-running-commands nil)
  (setq codex--app-server-turn-active-p nil)
  (setq codex--app-server-current-turn-id nil)
  (codex--app-server-update-status-overlay)
  (codex--app-server-refresh-status-timer)
  (force-mode-line-update)
  (codex--app-server-ensure-trailing-newline)
  (codex--app-server-show-turn-time (alist-get 'turn params))
  (codex--app-server-refresh-footer)
  (let ((turn (alist-get 'turn params)))
    (setq codex--app-server-prediction-turn
          (and (not codex--app-server-queued-turn-inputs)
               (equal (alist-get 'status turn) "completed")
               (alist-get 'id turn))))
  (run-hooks 'codex-app-server-turn-completed-hook)
  (codex--app-server-flush-turn-queue))

(defun codex--app-server-clear-prediction ()
  "Discard the previous turn's suggestion and ignore further updates."
  (when (and codex--app-server-prediction
             (bound-and-true-p completion-preview-active-mode))
    (completion-preview-active-mode -1))
  (setq codex--app-server-prediction nil
        codex--app-server-prediction-turn nil))

(defun codex--app-server-prediction-updated (params)
  "Preview a native follow-up from PARAMS only for the expected turn."
  (when (and codex--app-server-prediction-turn
             (equal (alist-get 'threadId params) codex--app-server-thread-id)
             (equal (alist-get 'sourceTurnId params)
                    codex--app-server-prediction-turn))
    (setq codex--app-server-prediction-turn nil)
    (when-let* ((result (alist-get 'result params))
                ((equal "completed" (alist-get 'type result)))
                (text (alist-get 'text result))
                ((stringp text))
                ((not (string-blank-p text))))
      (setq codex--app-server-prediction text)
      (codex--app-server-show-idle-completion-preview))))

(defun codex--app-server-show-turn-time (turn)
  "Display the duration and local completion time reported for TURN."
  (when-let* (((equal "completed" (alist-get 'status turn)))
              (duration (alist-get 'durationMs turn))
              (end (alist-get 'completedAt turn))
              ((numberp duration)) ((numberp end)))
    (let ((seconds (floor duration 1000)))
      (codex--app-server-insert-status
       (format "  Worked for %s • %s"
               (cond ((zerop seconds) "<1s")
                     ((< seconds 60) (format "%ds" seconds))
                     (t (format "%dm %ds" (/ seconds 60) (% seconds 60))))
               (format-time-string "%H:%M" (seconds-to-time end))))
      (codex--app-server-ensure-section-break)
      (when (string-blank-p (or codex--app-server-thread-title ""))
        (setq codex--app-server-thread-title (car (last codex--app-server-input-history)))))))

(defun codex--app-server-thread-status-changed (params)
  "Handle a `thread/status/changed' notification with PARAMS.
The server reports one of `notLoaded', `idle', `active', or `systemError'.
`active' needs no handling, since `turn/started' already marks the turn.
The other two matter when a turn ends without `turn/completed', which
happens when a turn fails to start: the client would otherwise keep
showing it as working indefinitely."
  (let ((status (alist-get 'type (alist-get 'status params))))
    (when (and codex--app-server-turn-active-p
               (member status '("idle" "systemError")))
      (codex--app-server-abandon-turn))
    (when (equal status "systemError")
      (codex--app-server-insert-status "Thread reported a system error"))))

(defun codex--app-server-abandon-turn ()
  "Clear active-turn state for a turn that ended without completing.
Unlike `codex--app-server-turn-completed' this does not flush the queued
input, because no turn finished normally and the queue belongs to the
turn the user expects to run next."
  (codex--app-server-cleanup-active-image-files)
  (setq codex--app-server-turn-start-pending-p nil)
  (setq codex--app-server-running-commands nil)
  (setq codex--app-server-turn-active-p nil)
  (setq codex--app-server-current-turn-id nil)
  (codex--app-server-update-status-overlay)
  (codex--app-server-refresh-status-timer)
  (force-mode-line-update))

(defun codex--app-server-remote-control-status-changed (params)
  "Handle a `remoteControl/status/changed' notification with PARAMS.
Records the reported status so callers have a real signal instead of
scraping it out of the rendered status line, and notes connection changes
in the transcript.  The server sends one of `disabled', `connecting',
`connected', or `errored'."
  (let ((status (alist-get 'status params))
        (previous codex--app-server-remote-control-status))
    (setq codex--app-server-remote-control-status status)
    (when (and status (not (equal status previous))
               (member status '("connected" "errored")))
      (codex--app-server-insert-status
       (if (equal status "connected")
           (format "Remote control connected%s"
                   (if-let* ((name (alist-get 'serverName params)))
                       (format " (%s)" name) ""))
         "Remote control error")))))

(defun codex--app-server-working-text ()
  "Return the CLI-style working status text for an active turn."
  (let* ((elapsed (if codex--app-server-turn-start-time
                      (floor (- (float-time) codex--app-server-turn-start-time))
                    0))
         (count (length codex--app-server-running-commands))
         (time (if (< elapsed 60) (format "%ds" elapsed)
                 (format "%dm %ds" (/ elapsed 60) (% elapsed 60))))
         (line (format "• Working (%s • esc to interrupt)" time)))
    (if (zerop count) line
      (concat (mapconcat #'cdr (reverse codex--app-server-running-commands) "\n\n")
              "\n\n" line
              (format " · %d background terminal%s running" count (if (= count 1) "" "s"))
              " · /ps to view · /stop to close"))))

(defun codex--app-server-update-status-overlay ()
  "Show or refresh the in-buffer working status line above the prompt."
  (codex--app-server-remove-status-overlay)
  (when-let* ((text (or (and codex--app-server-turn-active-p
                             (codex--app-server-working-text))
                        (codex--app-server-mcp-startup-text))))
    (let ((point (codex--app-server-output-point)))
      (setq codex--app-server-status-overlay (make-overlay point point nil t t))
      (overlay-put codex--app-server-status-overlay 'before-string
                   (propertize (concat text "\n\n")
                               'face 'codex-app-server-status-face)))))

(defun codex--app-server-mcp-startup-text ()
  "Return the CLI-style MCP startup status text, or nil."
  (when-let* ((starting (codex--app-server-mcp-starting-names)))
    (format "• Starting MCP servers (%d/%d): %s (%ds • esc to interrupt)"
            (- (length codex--app-server-mcp-statuses) (length starting))
            (length codex--app-server-mcp-statuses)
            (string-join starting ", ")
            (if codex--app-server-mcp-start-time
                (floor (- (float-time) codex--app-server-mcp-start-time))
              0))))

(defun codex--app-server-mcp-starting-names ()
  "Return MCP server names whose startup status is still starting."
  (delq nil
        (mapcar (lambda (entry)
                  (when (equal (cdr entry) "starting")
                    (car entry)))
                codex--app-server-mcp-statuses)))

(defun codex--app-server-remove-status-overlay ()
  "Remove the in-buffer working status line, if any."
  (when (overlayp codex--app-server-status-overlay)
    (delete-overlay codex--app-server-status-overlay))
  (setq codex--app-server-status-overlay nil))

(defun codex--app-server-mode-line ()
  "Return the app-server status string for the mode line while working."
  (when codex--app-server-turn-active-p
    (concat " ● Working"
            (when codex--app-server-turn-start-time
              (format " %ds"
                      (floor (- (float-time)
                                codex--app-server-turn-start-time))))
            (when codex--app-server-token-usage
              (format " · %s tok" codex--app-server-token-usage))
            " · esc to interrupt")))

(defun codex--app-server-token-usage-updated (params)
  "Record total token usage from PARAMS for the status indicator."
  (when-let* ((total (alist-get 'total (alist-get 'tokenUsage params))))
    (setq codex--app-server-token-usage (alist-get 'totalTokens total))
    (force-mode-line-update)))

(defun codex--app-server-rate-limits-updated (params)
  "Record rate-limit usage percents from PARAMS."
  (when-let* ((limits (alist-get 'rateLimits params)))
    (when-let* ((primary (alist-get 'primary limits)))
      (setq codex--app-server-rate-limit (alist-get 'usedPercent primary)))
    (when-let* ((secondary (alist-get 'secondary limits)))
      (setq codex--app-server-weekly-rate-limit
            (alist-get 'usedPercent secondary)))))

(defun codex--app-server-render-hook-event (params suffix)
  "Render hook lifecycle event from PARAMS with SUFFIX when enabled."
  (when codex-app-server-show-hooks
    (when-let* ((run (alist-get 'run params))
                (name (alist-get 'eventName run)))
      (codex--app-server-insert-status (format "hook: %s%s" name suffix)))))

(defun codex--app-server-start-status-timer ()
  "Start the repeating timer that refreshes the working status."
  (unless (timerp codex--app-server-status-timer)
    (setq codex--app-server-status-timer
          (run-at-time 1 1 #'codex--app-server-status-tick (current-buffer)))))

(defun codex--app-server-status-tick (buffer)
  "Refresh the status in BUFFER while a turn is active, else stop."
  (if (and (buffer-live-p buffer)
           (with-current-buffer buffer
             (or codex--app-server-turn-active-p
                 (codex--app-server-mcp-startup-text))))
      (with-current-buffer buffer
        (codex--app-server-update-status-overlay)
        (force-mode-line-update))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer (codex--app-server-stop-status-timer)))))

(defun codex--app-server-refresh-status-timer ()
  "Start or stop the status timer based on transient status."
  (if (or codex--app-server-turn-active-p
          (codex--app-server-mcp-startup-text))
      (codex--app-server-start-status-timer)
    (codex--app-server-stop-status-timer)))

(defun codex--app-server-stop-status-timer ()
  "Cancel the app-server status refresh timer."
  (when (timerp codex--app-server-status-timer)
    (cancel-timer codex--app-server-status-timer))
  (setq codex--app-server-status-timer nil))

(defun codex--app-server-flush-turn-queue ()
  "Submit the next Tab-queued input, if any, as a new turn."
  (when (and codex--app-server-queued-turn-inputs
             (not codex--app-server-mode-change-pending-p))
    (let ((submission (pop codex--app-server-queued-turn-inputs)))
      (codex--app-server-render-queue)
      (apply 'codex--app-server-submit-command
             (list (plist-get submission :text) submission)))))

(defun codex--app-server-render-queue ()
  "Render or update the queued-inputs block in place, like the Codex CLI.
Removes the block when the queue is empty."
  (cond
   ((null codex--app-server-queued-turn-inputs)
    (codex--app-server-remove-queue))
   ((and (markerp codex--app-server-queue-start)
         (marker-position codex--app-server-queue-start))
    (codex--app-server-replace-region
     codex--app-server-queue-start codex--app-server-queue-end
     (codex--app-server-queue-block-text) 'codex-app-server-command-face))
   (t
    (codex--app-server-ensure-section-break)
    (setq codex--app-server-queue-start
          (copy-marker (codex--app-server-output-point) nil))
    (codex--app-server-insert (codex--app-server-queue-block-text)
                              'codex-app-server-command-face)
    (setq codex--app-server-queue-end
          (copy-marker (codex--app-server-output-point) nil)))))

(defun codex--app-server-queue-block-text ()
  "Return the full queued-inputs block: header, items, and edit hint."
  (concat codex--app-server-bullet "Queued follow-up inputs\n"
          (mapconcat (lambda (submission)
                       (concat "  ↳ " (plist-get submission :text)))
                     codex--app-server-queued-turn-inputs "\n")
          "\n    M-↑ edit last queued message"))

(defun codex--app-server-remove-queue ()
  "Remove the rendered queued-inputs block, if any."
  (when (and (markerp codex--app-server-queue-start)
             (marker-position codex--app-server-queue-start))
    (let ((inhibit-read-only t))
      (delete-region codex--app-server-queue-start
                     codex--app-server-queue-end)))
  (setq codex--app-server-queue-start nil
        codex--app-server-queue-end nil))

(defun codex--app-server-replace-region (start end text face)
  "Replace the buffer region START..END with TEXT in FACE, read-only.
END is updated to the new end of the replaced region."
  (let ((inhibit-read-only t))
    (save-excursion
      (delete-region start end)
      (goto-char start)
      (let ((from (point)))
        (insert text)
        (put-text-property from (point) 'face face)
        (add-text-properties from (point) '(read-only t front-sticky t))
        (set-marker end (point))))))

(defconst codex--app-server-slash-commands
  '("/archive" "/clear" "/compact" "/copy" "/debug-config" "/delete"
    "/diff" "/edit" "/exit" "/experimental" "/fast" "/feedback" "/fork" "/goal"
    "/goal-clear" "/hooks" "/init" "/logout" "/mcp" "/memories" "/mention"
    "/model" "/new" "/plan" "/default" "/permissions" "/personality" "/plugins" "/ps" "/quit"
    "/raw" "/rename" "/resume" "/review" "/skills" "/status" "/stop"
    "/unarchive" "/usage")
  "Slash commands recognized by the app-server backend, used for completion.
Contains only Codex operations implemented with equivalent app-server
requests or frontend actions with the same user-visible effect.")

(defun codex--app-server-complete-or-queue ()
  "Complete prompt references when idle, or queue input while a turn runs.
This mirrors the Codex CLI, where Tab completes the composer when idle
and queues follow-up input while a turn is in progress."
  (let ((text (string-trim-left (codex--app-server-input-text))))
    (cond
     (codex--app-server-turn-active-p (codex--app-server-queue-input))
     ((string-empty-p (codex--app-server-input-text))
      (codex--app-server-accept-idle-suggestion))
     ((string-prefix-p "/" text) (codex--app-server-complete-slash text))
     ((codex--app-server-completion-bounds "$")
      (codex--app-server-complete-mention))
     (t (message "Nothing to complete")))))

(defun codex--app-server-accept-idle-suggestion ()
  "Accept the idle app-server composer suggestion."
  (when-let* ((text codex--app-server-prediction))
    (codex--app-server-clear-prediction)
    (codex--app-server-replace-input text)))

(defun codex--app-server-complete-slash (text)
  "Complete the slash command TEXT in the input region."
  (let* ((token (string-trim text))
         (matches (seq-filter (lambda (cmd) (string-prefix-p token cmd))
                              codex--app-server-slash-commands)))
    (cond
     ((null matches) (message "No matching command: %s" token))
     ((= 1 (length matches)) (codex--app-server-replace-input (car matches)))
     (t (let ((common (try-completion token matches)))
          (codex--app-server-replace-input
           (if (and (stringp common) (> (length common) (length token)))
               common
             (completing-read "Command: " matches nil t token))))))))

(defun codex--app-server-complete-mention ()
  "Complete the `$' mention before point, leaving the rest of the input.
Matches any part of an identifier rather than only its start, as the CLI
menu does: filtering it with `brow' listed Codex App Browser, and the
qualified name of a plugin-provided skill begins with its plugin, so
`brainst' has to reach `superpowers:brainstorming'."
  (pcase-let* ((`(,start . ,end) (codex--app-server-completion-bounds "$"))
               (prefix (buffer-substring-no-properties start end))
               (matches (seq-filter (lambda (name) (string-search prefix name))
                                    (codex--app-server-mention-names))))
    (cond
     ((null matches) (message "No matching mention: $%s" prefix))
     ((= 1 (length matches))
      (codex--app-server-replace-mention start end (car matches)))
     (t (let ((common (try-completion prefix matches)))
          (codex--app-server-replace-mention
           start end
           (if (and (stringp common) (> (length common) (length prefix)))
               common
             (completing-read "Mention: " matches nil t))))))))

(defun codex--app-server-replace-mention (start end name)
  "Replace the mention text between START and END with NAME."
  (delete-region start end)
  (goto-char start)
  (insert name))

(defun codex--app-server-completion-at-point ()
  "Return app-server input completion data at point, or nil."
  (when (and (markerp codex--app-server-input-marker)
             (marker-position codex--app-server-input-marker)
             (>= (point) codex--app-server-input-marker)
             (not codex--app-server-turn-active-p))
    (cond
     ((and codex--app-server-prediction
           (= (point) codex--app-server-input-marker)
           (string-empty-p (codex--app-server-input-text)))
      (list (point) (point) (list codex--app-server-prediction)
            :exclusive 'no))
     ((codex--app-server-completion-bounds "$")
      (pcase-let ((`(,start . ,end)
                   (codex--app-server-completion-bounds "$")))
        (list start end (codex--app-server-mention-table)
              :annotation-function #'codex--app-server-mention-annotation
              :exclusive 'no)))
     ((codex--app-server-slash-completion-bounds)
      (pcase-let ((`(,start . ,end)
                   (codex--app-server-slash-completion-bounds)))
        (list start end codex--app-server-slash-commands
              :exclusive 'no))))))

(defun codex--app-server-slash-completion-bounds ()
  "Return bounds including a slash at the composer beginning, or nil."
  (when-let* ((bounds (codex--app-server-completion-bounds "/")))
    (when (= (car bounds) (1+ codex--app-server-input-marker))
      (cons (1- (car bounds)) (cdr bounds)))))

(defun codex--app-server-mention-table ()
  "Return a completion table over the identifiers the `$' menu offers.
Keeps the CLI's order -- every plugin, then every skill -- rather than
the sorting completion would otherwise impose."
  (let ((names (codex--app-server-mention-names)))
    (lambda (string predicate action)
      (if (eq action 'metadata)
          '(metadata (display-sort-function . identity)
                     (cycle-sort-function . identity))
        (complete-with-action action names string predicate)))))

(defun codex--app-server-mention-names ()
  "Return the identifiers the `$' menu offers.
These come from the server once it has answered the two requests the
thread sends at startup.  Until then the local skill directories stand
in: they name a plain skill the same way, but cannot know a plugin, and
give a plugin-provided skill its bare directory name rather than the
qualified `superpowers:brainstorming' the CLI inserts."
  (if codex--app-server-mention-rows
      (mapcar #'car codex--app-server-mention-rows)
    (codex--app-server-skill-names)))

(defun codex--app-server-mention-annotation (name)
  "Return the `$' menu annotation shown beside NAME, or nil."
  (when-let* ((annotation (alist-get name codex--app-server-mention-rows
                                     nil nil #'equal)))
    (concat "  " annotation)))

(defun codex--app-server-completion-bounds (leader)
  "Return completion bounds after LEADER at point, or nil."
  (let ((input-start (marker-position codex--app-server-input-marker))
        (end (point)))
    (save-excursion
      (skip-chars-backward "[:alnum:]_.:+-")
      (when (and (> (point) input-start)
                 (string= (buffer-substring-no-properties
                           (1- (point)) (point))
                          leader))
        (cons (point) end)))))

(defun codex--app-server-skill-names ()
  "Return locally available Codex skill names."
  (let ((key (codex--app-server-current-skill-cache-key)))
    (unless (equal key codex--app-server-skill-cache-key)
      (setq codex--app-server-skill-cache-key key
            codex--app-server-skill-cache
            (codex--app-server-read-skill-names)))
    codex--app-server-skill-cache))

(defun codex--app-server-current-skill-cache-key ()
  "Return a cache key for current skill directory state."
  (mapcar (lambda (dir)
            (when (file-directory-p dir)
              (list dir (file-attribute-modification-time
                         (file-attributes dir)))))
          (codex--app-server-skill-directories)))

(defun codex--app-server-read-skill-names ()
  "Read skill names from configured and project-local skill directories."
  (sort (delete-dups
         (delq nil (mapcan #'codex--app-server-skill-names-in-directory
                           (codex--app-server-skill-directories))))
        #'string<))

(defun codex--app-server-skill-directories ()
  "Return skill directories visible to the current app-server session."
  (delete-dups
   (delq nil
         (append (copy-sequence codex-app-server-skill-directories)
                 (codex--app-server-project-skill-directories)))))

(defun codex--app-server-project-skill-directories ()
  "Return project-local skill directories for `codex--buffer-directory'."
  (when-let* ((dir (or codex--buffer-directory default-directory)))
    (mapcan #'codex--app-server-skill-directory-candidates
            (codex--app-server-directory-ancestors dir))))

(defun codex--app-server-directory-ancestors (directory)
  "Return DIRECTORY and its parents as absolute directory names."
  (let ((dir (file-name-as-directory (expand-file-name directory)))
        parents)
    (while (not (member dir parents))
      (push dir parents)
      (setq dir (file-name-directory (directory-file-name dir))))
    (nreverse parents)))

(defun codex--app-server-skill-directory-candidates (directory)
  "Return skill directory candidates below DIRECTORY."
  (mapcar (lambda (name) (expand-file-name name directory))
          '(".claude/skills" ".claude/programmatic-skills"
            ".codex/skills" ".codex/programmatic-skills")))

(defun codex--app-server-skill-names-in-directory (directory)
  "Return skill names below DIRECTORY."
  (when (file-directory-p directory)
    (mapcar (lambda (file)
              (file-name-nondirectory
               (directory-file-name (file-name-directory file))))
            (directory-files-recursively directory "\\`SKILL\\.md\\'" nil))))

(defun codex--app-server-queue-input ()
  "Queue the input region text for the next turn, like the CLI Tab key.
With no active turn, send the input immediately like Return."
  (interactive)
  (let ((text (string-trim (codex--app-server-input-text))))
    (cond ((string-empty-p text) (message "Codex input is empty"))
          ((not codex--app-server-turn-active-p) (codex--app-server-send-input))
          (t (codex--app-server-clear-input)
             (setq codex--app-server-queued-turn-inputs
                   (append codex--app-server-queued-turn-inputs
                           (list
                            (if (and (not codex--app-server-edit-literal-p)
                                     (codex--app-server-local-command-p text))
                                (list :text text :images nil :mentions nil
                                      :owned-images nil)
                              (codex--app-server-take-submission text)))))
             (codex--app-server-render-queue)
             (goto-char (point-max))))))

(defun codex--app-server-local-command-p (text)
  "Return non-nil when TEXT is a frontend slash or shell command."
  (let ((trimmed (string-trim-left text)))
    (or (string-prefix-p "/" trimmed)
        (string-prefix-p "!" trimmed))))

(defun codex-app-server-reasoning-up ()
  "Raise the reasoning effort for upcoming turns, like the Codex CLI."
  (interactive)
  (codex--app-server-step-reasoning 1))

(defun codex-app-server-reasoning-down ()
  "Lower the reasoning effort for upcoming turns, like the Codex CLI."
  (interactive)
  (codex--app-server-step-reasoning -1))

(defun codex--app-server-step-reasoning (delta)
  "Move the reasoning effort by DELTA within the current model's levels."
  (if (codex--app-server-current-model-record)
      (codex--app-server-apply-reasoning-step delta)
    (setq codex--app-server-pending-reasoning-steps
          (append codex--app-server-pending-reasoning-steps (list delta)))
    (unless codex--app-server-model-list-request-p
      (codex--app-server-request-models-for-reasoning))))

(defun codex--app-server-current-model-record ()
  "Return cached metadata for the current model, or nil."
  (let ((model-id (or codex--app-server-current-model-id codex-model)))
    (cl-find-if
     (lambda (candidate)
       (member model-id
               (list (alist-get 'id candidate)
                     (alist-get 'model candidate))))
     codex--app-server-model-cache)))

(defun codex--app-server-apply-reasoning-step (delta)
  "Apply reasoning-step DELTA from cached current-model metadata."
  (let* ((model (codex--app-server-current-model-record))
         (levels (and model (codex--app-server-model-efforts model))))
    (if (null levels)
        (message "No reasoning levels advertised for model %s"
                 (or codex--app-server-current-model-id codex-model "default"))
      (let* ((current
              (or (and (member codex-reasoning-effort levels)
                       codex-reasoning-effort)
                  (alist-get 'defaultReasoningEffort model)
                  (car levels)))
             (index (or (cl-position current levels :test #'equal) 0))
             (new-index
              (max 0 (min (1- (length levels)) (+ index delta))))
             (new (nth new-index levels)))
        (setq-local codex-reasoning-effort new)
        (setq codex--app-server-current-reasoning-effort new)
        (codex--app-server-refresh-footer)
        (when (equal codex--app-server-collaboration-mode "default")
          (setq codex--app-server-default-effort new))
        (message "Reasoning effort: %s" new)))))

(defun codex--app-server-request-models-for-reasoning ()
  "Fetch model metadata, then apply queued reasoning steps in order."
  (let ((buffer (current-buffer)))
    (setq codex--app-server-model-list-request-p t)
    (condition-case err
        (codex--app-server-send-request
         "model/list" '((limit . 50))
         (lambda (result error)
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (setq codex--app-server-model-list-request-p nil)
               (if error
                   (message "Could not read Codex reasoning levels: %S" error)
                 (setq codex--app-server-model-cache
                       (append (alist-get 'data result) nil))
                 (codex--app-server-refresh-footer)
                 (dolist (delta codex--app-server-pending-reasoning-steps)
                   (codex--app-server-apply-reasoning-step delta)))
               (setq codex--app-server-pending-reasoning-steps nil)
               (codex--app-server-flush-reasoning-waiting-submissions)))))
      (error
       (setq codex--app-server-model-list-request-p nil
             codex--app-server-pending-reasoning-steps nil)
       (codex--app-server-flush-reasoning-waiting-submissions)
       (signal (car err) (cdr err))))))

(defun codex--app-server-flush-reasoning-waiting-submissions ()
  "Send submissions held for reasoning metadata in their original order."
  (let ((submissions codex--app-server-reasoning-waiting-submissions))
    (setq codex--app-server-reasoning-waiting-submissions nil)
    (dolist (submission submissions)
      (codex--app-server-send-turn-input submission))))

(defun codex-app-server-edit-last-queued ()
  "Pull the last queued follow-up input back into the composer to edit it.
Mirrors the Codex CLI's \\=`edit last queued message\\=' affordance."
  (interactive)
  (if (null codex--app-server-queued-turn-inputs)
      (message "No queued Codex input")
    (let ((last (car (last codex--app-server-queued-turn-inputs))))
      (setq codex--app-server-queued-turn-inputs
            (butlast codex--app-server-queued-turn-inputs))
      (codex--app-server-render-queue)
      (codex--app-server-restore-submission last)
      (goto-char (point-max)))))

(defun codex--app-server-render-agent-delta (params)
  "Render an agent message delta from PARAMS."
  (let ((item-id (alist-get 'itemId params))
        (delta (alist-get 'delta params)))
    (when (and item-id delta)
      (unless (gethash item-id codex--app-server-agent-items)
        (puthash item-id (codex--app-server-open-message codex--app-server-bullet)
                 codex--app-server-agent-items))
      (codex--app-server-append-message delta)
      (codex--app-server-schedule-markdown-render item-id))))

(defun codex--app-server-schedule-markdown-render (item-id)
  "Throttle a streaming Markdown re-render of agent message ITEM-ID.
Renders Markdown as the message streams, like the CLI, instead of only
once the message completes."
  (when (and codex-app-server-render-markdown
             (not (timerp codex--app-server-md-render-timer)))
    (setq codex--app-server-md-render-timer
          (run-at-time
           0.12 nil
           (lambda (buffer id)
             (when (buffer-live-p buffer)
               (with-current-buffer buffer
                 (setq codex--app-server-md-render-timer nil)
                 (codex--app-server-render-streaming-markdown id))))
           (current-buffer) item-id))))

(defun codex--app-server-render-streaming-markdown (item-id)
  "Fontify the in-progress agent message ITEM-ID region as Markdown."
  (when-let* ((start (gethash item-id codex--app-server-agent-items))
              ((markerp start)))
    (codex--app-server-fontify-markdown
     (marker-position start) (codex--app-server-output-point))))

(defun codex--app-server-cancel-markdown-render ()
  "Cancel any pending streaming Markdown render timer."
  (when (timerp codex--app-server-md-render-timer)
    (cancel-timer codex--app-server-md-render-timer))
  (setq codex--app-server-md-render-timer nil))

(defun codex--app-server-render-reasoning-delta (params)
  "Render a reasoning summary delta from PARAMS as dimmed text."
  (let ((item-id (alist-get 'itemId params))
        (delta (alist-get 'delta params)))
    (when (and item-id delta)
      (unless (gethash item-id codex--app-server-reasoning-items)
        (codex--app-server-open-message codex--app-server-bullet)
        (puthash item-id t codex--app-server-reasoning-items))
      (codex--app-server-append-message delta 'codex-app-server-reasoning-face))))

(defun codex--app-server-render-reasoning-part-break (params)
  "Insert a paragraph break between reasoning summary parts for PARAMS."
  (when (gethash (alist-get 'itemId params) codex--app-server-reasoning-items)
    (codex--app-server-append-message "\n\n" 'codex-app-server-reasoning-face)))

(defun codex--app-server-render-realtime-transcript (params)
  "Render the speaker's realtime transcript delta from PARAMS."
  (let ((delta (alist-get 'delta params))
        (role (alist-get 'role params)))
    (when (and (stringp delta) (not (string-empty-p delta)))
      (let ((segment (cdr (assoc role codex--app-server-realtime-segments))))
        (unless segment
          (let ((start (copy-marker (codex--app-server-output-point))))
            (codex--app-server-open-message
             (codex--app-server-realtime-prefix role))
            (setq segment
                  (cons start (copy-marker (codex--app-server-output-point))))
            (set-marker-insertion-type start t)
            (push (cons role segment) codex--app-server-realtime-segments)))
        (let ((codex--app-server-output-marker (copy-marker (cdr segment) t)))
          (unwind-protect
              (progn
                (codex--app-server-append-message delta)
                (set-marker (cdr segment) codex--app-server-output-marker))
            (set-marker codex--app-server-output-marker nil)))))))

(defun codex--app-server-realtime-prefix (role)
  "Return the transcript prefix for speaker ROLE."
  (if (equal role "user")
      codex--app-server-user-prefix
    codex--app-server-bullet))

(defun codex--app-server-realtime-transcript-done (params)
  "Finalize PARAMS's speaker transcript using its authoritative text."
  (let* ((role (alist-get 'role params))
         (text (alist-get 'text params))
         (entry (assoc role codex--app-server-realtime-segments)))
    (when entry
      (let ((segment (cdr entry))
            (inhibit-read-only t))
        (delete-region (car segment) (cdr segment))
        (when (= (car segment) (point-min))
          (save-excursion
            (goto-char (point-min))
            (while (and (< (point) (codex--app-server-output-point))
                        (eq (char-after) ?\n))
              (delete-char 1))))
        (set-marker (car segment) nil)
        (set-marker (cdr segment) nil))
      (setq codex--app-server-realtime-segments
            (delq entry codex--app-server-realtime-segments)))
    (when (and (stringp text) (not (string-blank-p text)))
      (codex--app-server-insert-message
       (codex--app-server-realtime-prefix role) text))))

(defun codex--app-server-reset-realtime-segments ()
  "Forget unfinished realtime segments, preserving their visible text."
  (dolist (entry codex--app-server-realtime-segments)
    (set-marker (cadr entry) nil)
    (set-marker (cddr entry) nil))
  (setq codex--app-server-realtime-segments nil))

(defun codex-app-server-realtime-start ()
  "Start a text-output realtime session in the current Codex thread."
  (interactive)
  (if codex--app-server-thread-id
      (codex--app-server-send-request
       "thread/realtime/start"
       `((threadId . ,codex--app-server-thread-id) (outputModality . "text"))
       (lambda (_result error)
         (when error
           (codex--app-server-insert-status
            (format "Realtime start failed: %S" error)))))
    (message "No active Codex thread")))

(defun codex-app-server-realtime-stop ()
  "Stop the realtime session in the current Codex thread."
  (interactive)
  (when codex--app-server-thread-id
    (codex--app-server-send-request
     "thread/realtime/stop"
     `((threadId . ,codex--app-server-thread-id))
     #'ignore)))

(defun codex-app-server-realtime-send-text (text)
  "Send TEXT to the active realtime session."
  (interactive "sRealtime text: ")
  (when codex--app-server-thread-id
    (codex--app-server-send-request
     "thread/realtime/appendText"
     `((threadId . ,codex--app-server-thread-id) (text . ,text))
     #'ignore)))

(defun codex--app-server-render-plan (params)
  "Render or update the turn-plan checklist from PARAMS in place."
  (when-let* ((plan (alist-get 'plan params))
              (text (codex--app-server-plan-text plan)))
    (if (and (markerp codex--app-server-plan-start)
             (marker-position codex--app-server-plan-start))
        (codex--app-server-replace-plan text)
      (codex--app-server-ensure-section-break)
      (codex--app-server-insert
       (concat codex--app-server-bullet "Updated Plan\n")
       'codex-app-server-command-face)
      (setq codex--app-server-plan-start
            (copy-marker (codex--app-server-output-point)))
      (codex--app-server-insert text 'codex-app-server-status-face)
      (setq codex--app-server-plan-end
            (copy-marker (codex--app-server-output-point))))))

(defun codex--app-server-replace-plan (text)
  "Replace the rendered plan region with TEXT."
  (let ((inhibit-read-only t))
    (save-excursion
      (delete-region codex--app-server-plan-start codex--app-server-plan-end)
      (goto-char codex--app-server-plan-start)
      (let ((start (point)))
        (insert text)
        (put-text-property start (point) 'face 'codex-app-server-status-face)
        (add-text-properties start (point) '(read-only t front-sticky t))
        (set-marker codex--app-server-plan-end (point))))))

(defun codex--app-server-plan-text (plan)
  "Return tree-indented checklist text for PLAN, a list of step alists."
  (codex--app-server-indent-output (codex--app-server-plan-lines plan)))

(defun codex--app-server-plan-lines (plan)
  "Return checklist lines for PLAN, one `GLYPH STEP' line per step."
  (mapcar
   (lambda (step)
     (format "%s %s"
             (codex--app-server-plan-status-char (alist-get 'status step))
             (alist-get 'step step)))
   (append plan nil)))

(defun codex--app-server-plan-status-char (status)
  "Return a checklist marker character for plan STATUS.
The Codex CLI uses a check for completed steps and an open box for
pending and in-progress steps."
  (pcase status
    ("completed" "✔")
    (_ "□")))

(defun codex--app-server-render-completed-item (params)
  "Render completed app-server item details from PARAMS when needed."
  (let ((item (alist-get 'item params)))
    (pcase (alist-get 'type item)
      ("commandExecution"
       (codex--app-server-render-completed-command item)
       (when (assoc (alist-get 'id item) codex--app-server-running-commands)
         (setq codex--app-server-running-commands
               (assoc-delete-all (alist-get 'id item) codex--app-server-running-commands))
         (codex--app-server-update-status-overlay)))
      ("fileChange" (codex--app-server-render-completed-filechange item))
      ("mcpToolCall" (codex--app-server-render-completed-tool-call item))
      ("webSearch" (codex--app-server-render-completed-web-search item))
      ("error" (codex--app-server-render-error-item item))
      ("enteredReviewMode"
       (codex--app-server-insert-status
        (format "Review started: %s" (or (alist-get 'review item) "changes"))))
      ("exitedReviewMode" (codex--app-server-render-review-result item))
      ("agentMessage" (codex--app-server-fontify-completed-message item)))))

(defun codex--app-server-render-review-result (item)
  "Render the finished review carried by ITEM.
`exitedReviewMode' carries the review text itself in `review', so without
rendering it the result of a review would not appear in the buffer."
  (let ((review (alist-get 'review item)))
    (codex--app-server-insert-status "Review finished")
    (when (and review (not (string-empty-p review)))
      (codex--app-server-insert review))))

(defun codex--app-server-render-error-item (item)
  "Render an error ITEM as a status line."
  (codex--app-server-insert-status
   (format "Error: %s"
           (or (alist-get 'message item) (alist-get 'error item) "unknown"))))

(defun codex--app-server-render-completed-command (item)
  "Render a completed command ITEM as a collapsed block like the Codex CLI."
  (unless (gethash (alist-get 'id item) codex--app-server-command-items)
    (puthash (alist-get 'id item) t codex--app-server-command-items)
    (let* ((actions (codex--app-server-exploration item))
           (extend (and actions (codex--app-server-explore-active-p))))
      (unless extend (codex--app-server-ensure-section-break))
      (let ((start (copy-marker (codex--app-server-output-point))))
        (if actions
            (dolist (action actions)
              (codex--app-server-show-action action (alist-get 'exitCode item)))
          (codex--app-server-render-ran-command item))
        (push (list start (copy-marker (codex--app-server-output-point)) item)
              codex--app-server-command-blocks)))))

(defun codex--app-server-exploration (item)
  "Return the actions in ITEM if all describe file exploration."
  (let ((actions (append (alist-get 'commandActions item) nil)))
    (when (cl-every
           (lambda (action)
             (pcase (alist-get 'type action)
               ("read" (or (alist-get 'name action) (alist-get 'path action)))
               ("search" (or (alist-get 'query action) (alist-get 'command action)))
               ("listFiles" (or (alist-get 'path action) (alist-get 'command action)))))
           actions)
      actions)))

(defun codex--app-server-show-action (action exit)
  "Append exploration ACTION to the current group with exit code EXIT."
  (let* ((path (alist-get 'path action))
         (cmd (alist-get 'command action))
         (suffix (if (and (integerp exit) (/= exit 0))
                     (format " (exit %d)" exit) "")))
    (if (equal (alist-get 'type action) "read")
        (codex--app-server-render-explored
         (list (concat (or (alist-get 'name action) path) suffix)))
      (codex--app-server-open-explore)
      (setq codex--app-server-explore-files nil)
      (codex--app-server-insert
       (concat (if (equal (alist-get 'type action) "search")
                   (concat (propertize "Search " 'face 'codex-app-server-command-face)
                           (if-let* ((query (alist-get 'query action)))
                               (concat query (when path (concat " in " path)))
                             cmd))
                 (concat (propertize "List " 'face 'codex-app-server-command-face)
                         (or path cmd)))
               suffix))
      (setq codex--app-server-explore-end
            (copy-marker (codex--app-server-output-point))))))

(defun codex--app-server-render-terminal-interaction (params)
  "Render stdin sent to a background terminal, from PARAMS.
An interactive command never sends `item/completed', so nothing about it
reached the buffer at all: an interactive python3 produced `item/started'
and output deltas and then simply stopped.  The CLI does not show such a
command's streaming output either.  What it does show was captured as:

  ↳ Interacted with background terminal · python3
    └ 6*7

The terminal's name is absent from this payload, so it comes from the
command recorded when the owning item started, falling back to the
process id."
  (let* ((stdin (string-trim-right
                 (codex--app-server-string-or-empty (alist-get 'stdin params))))
         (name (or (gethash (alist-get 'itemId params)
                            codex--app-server-terminal-names)
                   (alist-get 'processId params)
                   "terminal")))
    (codex--app-server-ensure-section-break)
    (codex--app-server-insert
     (format "↳ Interacted with background terminal · %s\n" name)
     'codex-app-server-command-face)
    (unless (string-empty-p stdin)
      (codex--app-server-insert
       (codex--app-server-indent-output (split-string stdin "\n"))))))

(defun codex--app-server-record-terminal-name (params)
  "Remember a starting command from PARAMS and preview it during the turn.
Keep its name for later terminal interactions even after the preview is gone."
  (let ((item (alist-get 'item params)))
    (when (equal (alist-get 'type item) "commandExecution")
      (when-let* ((id (alist-get 'id item))
                  (command (codex--app-server-command-display item))
                  ((not (string-empty-p command))))
        (puthash id command codex--app-server-terminal-names)
        (when codex--app-server-turn-active-p
          (setf (alist-get id codex--app-server-running-commands nil nil #'equal)
                (string-trim-right
                 (car (codex--app-server-format-preview
                       (concat "• Running " command) 3 (cons 'command id)))))
          (codex--app-server-update-status-overlay))))))

(defun codex--app-server-render-explored (names)
  "Render file reads NAMES as an `Explored' block, aggregating reads.
Consecutive read commands extend a single `• Explored' block, matching
the way the Codex CLI groups them onto one `└ Read FILE, FILE' line."
  (if (and (codex--app-server-explore-active-p) codex--app-server-explore-files)
      (codex--app-server-extend-explore
       (seq-remove (lambda (name) (member name codex--app-server-explore-files))
                   (delete-dups (copy-sequence names))))
    (codex--app-server-begin-explore names)))

(defun codex--app-server-explore-active-p ()
  "Return non-nil when the last rendered output is an open Explored block."
  (and (markerp codex--app-server-explore-end)
       (marker-position codex--app-server-explore-end)
       (= (marker-position codex--app-server-explore-end)
          (codex--app-server-output-point))))

(defun codex--app-server-open-explore ()
  "Start an exploration line, grouping adjacent actions."
  (if (codex--app-server-explore-active-p)
      (codex--app-server-insert "\n    " 'codex-app-server-command-face)
    (codex--app-server-ensure-section-break)
    (codex--app-server-insert
     (concat (propertize codex--app-server-bullet 'face 'codex-app-server-role-face)
             (propertize "Explored" 'face 'bold)
             (propertize "\n  └ " 'face 'codex-app-server-status-face)))))

(defun codex--app-server-begin-explore (names)
  "Start a new read line listing file NAMES."
  (codex--app-server-open-explore)
  (setq codex--app-server-explore-files names)
  (setq codex--app-server-explore-start
        (copy-marker (codex--app-server-output-point) nil))
  (codex--app-server-insert (codex--app-server-explore-body names))
  (setq codex--app-server-explore-end
        (copy-marker (codex--app-server-output-point) nil)))

(defun codex--app-server-extend-explore (names)
  "Append read file NAMES to the open Explored block."
  (when names
    (let ((inhibit-read-only t)
          (text (concat (when codex--app-server-explore-files ", ")
                        (string-join names ", "))))
      (setq codex--app-server-explore-files
            (append codex--app-server-explore-files names))
      (save-excursion
        (goto-char codex--app-server-explore-end)
        (let ((start (point)))
          (insert text)
          (add-text-properties start (point) '(read-only t front-sticky t))
          (set-marker codex--app-server-explore-end (point)))))))

(defun codex--app-server-explore-body (names)
  "Return the `Read NAME, NAME' tree line for explored NAMES."
  (concat (propertize "Read " 'face 'codex-app-server-command-face)
          (string-join names ", ")))

(defun codex--app-server-render-ran-command (item)
  "Render a non-read command ITEM as a `• Ran' block with folded output."
  (codex--app-server-ensure-section-break)
  (let* ((id (alist-get 'id item))
         (command (codex--app-server-command-display item))
         (exit (alist-get 'exitCode item))
         (failed (and exit (not (eq exit 0))))
         (output (string-trim-right
                  (codex--app-server-string-or-empty
                   (alist-get 'aggregatedOutput item)))))
    (let ((start (codex--app-server-output-point)))
      (codex--app-server-insert-preview
       (concat "• Ran " command) 3 (cons 'command id) command nil)
      (let ((inhibit-read-only t))
        (put-text-property start (1+ start) 'face (if failed 'error 'success))
        (put-text-property (+ start 2) (+ start 5) 'face 'bold)
        (save-excursion
          (goto-char (+ start 6))
          (when (looking-at "[^ \t\n]+")
            (put-text-property (point) (match-end 0) 'face 'codex-app-server-executable-face)
            (add-face-text-property (match-end 0) (codex--app-server-output-point)
                                    'codex-app-server-argument-face t)))
        (when (integerp exit)
          (put-text-property start (codex--app-server-output-point)
                             'help-echo (format "Exit code %d" exit)))))
    (codex--app-server-insert-preview
     (concat "  └ " (if (string-empty-p output) "(no output)" output))
     codex-app-server-max-command-output-lines id output
     'codex-app-server-status-face)))

(defun codex--app-server-insert-preview (text limit id full face)
  "Show TEXT in LIMIT rows with FACE.
Keep FULL under ID for expansion when the preview is folded."
  (let* ((start (codex--app-server-output-point))
         (preview (codex--app-server-format-preview text limit id)))
    (codex--app-server-insert (car preview) face)
    (when (> (cdr preview) 0)
      (unless codex--app-server-full-outputs
        (setq codex--app-server-full-outputs (make-hash-table :test 'equal)))
      (puthash id full codex--app-server-full-outputs)
      (let ((inhibit-read-only t))
        (put-text-property start (codex--app-server-output-point)
                           'codex-output-id id)))))

(defun codex--app-server-format-preview (text limit id)
  "Return (DISPLAY . HIDDEN) for TEXT with row LIMIT and command or output ID."
  (let* ((width (codex--app-server-display-width))
         (command (eq (car-safe id) 'command))
         (indent (if command "  │ " "    "))
         (preview (codex--app-server-preview-rows text (max 1 limit) width command))
         (rows (car preview))
         (hidden (cdr preview)))
    (cons
     (concat (string-join rows (concat "\n" indent))
             (when (> hidden 0)
               (format "\n%s%s+%d %s%s" indent (if command "… " "") hidden
                       (if (= hidden 1) "line" "lines")
                       (cond (command "")
                             ((and codex--app-server-command-items
                                   (gethash id codex--app-server-command-items))
                              " (⌃t to view transcript)")
                             (t " (C-c C-o to expand)"))))
             "\n")
     hidden)))

(defun codex--app-server-preview-rows (text limit width command)
  "Return visible rows and the omitted line count for TEXT.
Wrap at WIDTH.  Keep the label width for command continuations even though
the tree prefix occupies only four columns.  For a COMMAND
count all wrapped rows.  For potentially large results stop at LIMIT
and count remaining logical lines, including a partly shown one."
  (with-temp-buffer
    (insert text)
    (goto-char (point-min))
    (let ((count 0)
          (reserve (if (and command (looking-at "• [^ \n]+ "))
                       (- (match-end 0) (point))
                     4))
          rows)
      (while (and (not (eobp)) (or command (< count limit)))
        (let ((start (point))
              (columns (max 8 (if (zerop count) width (- width reserve)))))
          (save-restriction
            (narrow-to-region start (point-max))
            (when (> (move-to-column columns) columns)
              (backward-char)))
          (when (and (> (- (point) start) 4)
                     (not (eolp)) (not (looking-at-p " ")))
            (let* ((minimum (if (zerop count) reserve 0))
                   (break (and (> (point) (+ start minimum))
                               (save-excursion (search-backward " " (+ start minimum) t)))))
              (when break (goto-char break))))
          (when (< count limit)
            (push (buffer-substring-no-properties start (point)) rows))
          (cl-incf count)
          (cond ((eolp) (unless (eobp) (forward-char)))
                ((eq (char-after) ?\s) (forward-char)))))
      (cons (nreverse rows)
            (+ (max 0 (- count limit)) (count-lines (point) (point-max)))))))

(defun codex--app-server-string-or-empty (value)
  "Return VALUE when it is a string, otherwise return the empty string.
Optional string fields can decode as nil; any non-string value is
treated as absent."
  (if (stringp value) value ""))

(defun codex--app-server-indent-output (lines)
  "Indent LINES with the CLI tree connector on the first line."
  (concat "  └ " (car lines)
          (mapconcat (lambda (line) (concat "\n    " line)) (cdr lines) "")))

(defun codex--app-server-render-completed-filechange (item)
  "Render a completed file-change ITEM as CLI numbered diffs.
Each change shows a `• Added FILE (+N -M)' header followed by the diff
body numbered and marked exactly like the Codex CLI."
  (dolist (change (append (alist-get 'changes item) nil))
    (let ((diff (codex--app-server-filechange-diff change)))
      (codex--app-server-render-change-header change diff)
      (codex--app-server-render-numbered-diff diff))))

(defun codex--app-server-filechange-diff (change)
  "Return a unified diff body suitable for rendering CHANGE.
The app-server sends an added file's `diff' field as its raw contents,
not as a unified diff.  Prefix each content line and synthesize a hunk
header so leading plus characters remain content and numbering starts at
one.  Remove only the payload's final line delimiter; other trailing
whitespace is file content."
  (let* ((raw (or (alist-get 'diff change) ""))
         (diff (codex--app-server-strip-final-newline raw))
         (type (alist-get 'type (alist-get 'kind change))))
    (if (and (equal type "add") (not (string-empty-p raw)))
        (let ((lines (split-string diff "\n")))
          (concat (format "@@ -0,0 +1,%d @@\n" (length lines))
                  (mapconcat (lambda (line) (concat "+" line))
                             lines "\n")))
      diff)))

(defun codex--app-server-strip-final-newline (text)
  "Return TEXT without one final LF or CRLF line delimiter."
  (cond
   ((string-suffix-p "\r\n" text) (substring text 0 -2))
   ((string-suffix-p "\n" text) (substring text 0 -1))
   (t text)))

(defun codex--app-server-render-change-header (change diff)
  "Insert the `• Added FILE (+N -M)' header for CHANGE with DIFF."
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert
   (format "%s%s %s (+%d -%d)\n"
           codex--app-server-bullet
           (codex--app-server-change-kind-label (alist-get 'kind change))
           (codex--app-server-change-name change)
           (codex--app-server-count-diff-lines diff "+")
           (codex--app-server-count-diff-lines diff "-"))
   'codex-app-server-command-face))

(defun codex--app-server-change-name (change)
  "Return the display path for file-change CHANGE, relative to the cwd."
  (let ((path (alist-get 'path change)))
    (if (and path codex--buffer-directory)
        (file-relative-name path codex--buffer-directory)
      (or path ""))))

(defun codex--app-server-count-diff-lines (diff prefix)
  "Return the number of DIFF body lines beginning with PREFIX.
File headers (`+++' and `---') are not counted."
  (let ((count 0)
        (in-hunk nil))
    (dolist (line (split-string diff "\n") count)
      (when (string-prefix-p "@@ " line)
        (setq in-hunk t))
      (when (and in-hunk (string-prefix-p prefix line))
        (setq count (1+ count))))))

(defun codex--app-server-render-numbered-diff (diff)
  "Insert DIFF as CLI numbered lines, faced for additions and removals."
  (let ((text (codex--app-server-numbered-diff-text diff)))
    (unless (string-empty-p text)
      (let ((start (codex--app-server-output-point)))
        (codex--app-server-insert text)
        (let ((end (codex--app-server-output-point)))
          (codex--app-server-fontify-matches
           "^    [0-9]+ \\+.*$" 'diff-added start end)
          (codex--app-server-fontify-matches
           "^    [0-9]+ -.*$" 'diff-removed start end))))))

(defun codex--app-server-numbered-diff-text (diff)
  "Return DIFF rendered as CLI numbered lines with +, - and space markers.
Line numbers are tracked from the `@@' hunk headers: removed lines use
the old-file number, added lines and context use the new-file number."
  (let ((old 0) (new 0) (lines nil))
    (dolist (line (split-string diff "\n"))
      (cond
       ((string-match "\\`@@ -\\([0-9]+\\)\\(?:,[0-9]+\\)? \\+\\([0-9]+\\)" line)
        (setq old (string-to-number (match-string 1 line))
              new (string-to-number (match-string 2 line))))
       ((string-prefix-p "+" line)
        (push (format "    %d +%s" new (substring line 1)) lines)
        (setq new (1+ new)))
       ((string-prefix-p "-" line)
        (push (format "    %d -%s" old (substring line 1)) lines)
        (setq old (1+ old)))
       ((string-prefix-p " " line)
        (push (format "    %d  %s" new (substring line 1)) lines)
        (setq new (1+ new) old (1+ old)))))
    (if lines (concat (string-join (nreverse lines) "\n") "\n") "")))

(defun codex--app-server-change-kind-label (kind)
  "Return a human label for file-change KIND."
  (pcase (alist-get 'type kind)
    ("add" "Added")
    ("delete" "Deleted")
    ("update" "Edited")
    ("rename" "Renamed")
    (_ "Changed")))

(defun codex--app-server-render-diff (diff)
  "Insert folded DIFF text with added and removed line faces."
  (unless (string-empty-p diff)
    (let ((start (codex--app-server-output-point)))
      (codex--app-server-insert (concat (codex--app-server-fold-output diff) "\n"))
      (let ((end (codex--app-server-output-point)))
        (codex--app-server-fontify-matches "^\\+.*$" 'diff-added start end)
        (codex--app-server-fontify-matches "^-.*$" 'diff-removed start end)))))

(defun codex--app-server-render-completed-tool-call (item)
  "Render a completed MCP tool-call ITEM like the CLI.
Shows `• Called SERVER.TOOL(ARGS)' then the folded result under `└'."
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert
   (concat codex--app-server-bullet "Called "
           (if-let* ((server (alist-get 'server item))) (concat server ".") "")
           (or (alist-get 'tool item) "tool")
           (codex--app-server-tool-arguments item) "\n")
   'codex-app-server-command-face)
  (let ((result (string-trim-right (codex--app-server-tool-result-text item))))
    (unless (string-empty-p result)
      (codex--app-server-insert-preview
       (concat "  └ " result) codex-app-server-max-command-output-lines
       (alist-get 'id item) result 'codex-app-server-status-face))))

(defun codex--app-server-tool-arguments (item)
  "Return the `(ARGS-JSON)' suffix for MCP tool-call ITEM, or an empty string."
  (if-let* ((args (alist-get 'arguments item)))
      (format "(%s)" (codex--app-server-stringify args))
    ""))

(defun codex--app-server-tool-result-text (item)
  "Return a string rendering of MCP tool-call ITEM result or error."
  (let ((error (alist-get 'error item))
        (result (alist-get 'result item)))
    (cond (error (format "error: %s" error))
          ((stringp result) result)
          (result (codex--app-server-tool-content-text result))
          (t ""))))

(defun codex--app-server-tool-content-text (result)
  "Return the joined text of MCP tool RESULT content, else its JSON.
Like the CLI, this shows the textual result rather than the raw envelope."
  (let ((content (append (alist-get 'content result) nil)))
    (if content
        (string-join
         (delq nil (mapcar (lambda (part)
                             (when (equal (alist-get 'type part) "text")
                               (alist-get 'text part)))
                           content))
         "\n")
      (codex--app-server-stringify result))))

(defun codex--app-server-stringify (value)
  "Return a compact string representation of VALUE."
  (condition-case nil
      (json-encode value)
    (error (format "%s" value))))

(defun codex--app-server-render-completed-web-search (item)
  "Render a completed web-search ITEM as the CLI does."
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert
   (concat codex--app-server-bullet "Searched the web for "
           (or (alist-get 'query item) "") "\n")
   'codex-app-server-command-face))

(defun codex--app-server-render-history (turns)
  "Render resumed history TURNS, oldest first, reusing item renderers."
  (dolist (turn (append turns nil))
    (dolist (item (append (alist-get 'items turn) nil))
      (codex--app-server-render-history-item item))))

(defun codex--app-server-render-transcript-history (file)
  "Render user-visible session transcript FILE.
Return non-nil when FILE supplied at least one displayable transcript
event."
  (when (and (stringp file) (file-exists-p file))
    (let ((rendered nil)
          (tool-separators-enabled nil)
          (seen-visible nil)
          (separate-after-tool nil))
      (dolist (event (codex--app-server-transcript-events file) rendered)
        (pcase (car event)
          ('user
           (setq rendered t
                 seen-visible t
                 separate-after-tool nil)
           (codex--app-server-render-transcript-user (cdr event)))
          ('agent
           (when (and seen-visible separate-after-tool)
             (codex--app-server-render-transcript-separator))
           (setq rendered t
                 seen-visible t
                 separate-after-tool nil)
           (codex--app-server-render-transcript-agent (cdr event)))
          ('tool
           (when (eq (cdr event) 'enable-separators)
             (setq tool-separators-enabled t))
           (when seen-visible
             (setq separate-after-tool tool-separators-enabled))))))))

(defun codex--app-server-transcript-events (file)
  "Return user-visible transcript events from JSONL FILE."
  (let ((user-records (make-hash-table :test 'equal))
        events turn-id)
    (with-temp-buffer
      (insert-file-contents file)
      (dolist (line (split-string (buffer-string) "\n" t))
        (when-let* ((entry (ignore-errors
                            (json-parse-string line
                                               :object-type 'alist
                                               :array-type 'list
                                               :null-object nil
                                               :false-object nil))))
          (let* ((payload (alist-get 'payload entry))
                 (id (or (alist-get 'turn_id payload)
                         (alist-get 'turn_id
                                    (alist-get
                                     'internal_chat_message_metadata_passthrough
                                     payload))))
                 (event (codex--app-server-transcript-event entry)))
            (when (or (and id turn-id (not (equal id turn-id)))
                      (equal (alist-get 'type entry) "turn_context")
                      (member (alist-get 'type payload)
                              '("task_started" "task_complete" "turn_aborted"))
                      (and event (not (eq (car event) 'user))))
              (clrhash user-records))
            (when id (setq turn-id id))
            (when (and event
                       (not (and (eq (car event) 'user)
                                 (codex--app-server-duplicate-user-record-p
                                  entry event user-records))))
              (push event events))))))
    (nreverse events)))

(defun codex--app-server-duplicate-user-record-p (entry event records)
  "Pair opposite representations of user EVENT from ENTRY within RECORDS."
  (let* ((source (alist-get 'type entry))
         (other (if (equal source "event_msg") "response_item" "event_msg"))
         (key (cons source (cdr event)))
         (count (1+ (gethash key records 0))))
    (puthash key count records)
    (<= count (gethash (cons other (cdr event)) records 0))))

(defun codex--app-server-transcript-event (entry)
  "Return a renderable transcript event from JSONL ENTRY, or nil."
  (let ((payload (alist-get 'payload entry)))
    (pcase (alist-get 'type entry)
      ("event_msg"
       (pcase (alist-get 'type payload)
         ("user_message"
          (codex--app-server-transcript-event-with-text
           'user (alist-get 'message payload)))
         ("agent_message"
          (codex--app-server-transcript-event-with-text
           'agent (alist-get 'message payload)))
         ("patch_apply_end" '(tool . enable-separators))))
      ("response_item"
       (pcase (alist-get 'type payload)
         ("message"
          (codex--app-server-response-message-event payload))
         ((or "custom_tool_call" "custom_tool_call_output")
          '(tool . enable-separators))
         ((or "function_call" "function_call_output"
              "local_shell_call" "mcp_tool_call"
              "mcp_tool_call_output" "web_search_call")
          '(tool . nil)))))))

(defun codex--app-server-response-message-event (payload)
  "Return a visible user or assistant transcript event from message PAYLOAD."
  (pcase (alist-get 'role payload)
    ("user" (codex--app-server-response-user-event payload))
    ("assistant"
     (let ((text
            (string-join
             (delq nil
                   (mapcar (lambda (part)
                             (when (equal (alist-get 'type part) "output_text")
                               (alist-get 'text part)))
                           (append (alist-get 'content payload) nil)))
             "\n")))
       (codex--app-server-transcript-event-with-text 'agent text)))))

(defun codex--app-server-response-user-event (payload)
  "Return only authoritatively classified user text from message PAYLOAD."
  (let* ((content (alist-get 'content payload))
         (kinds (alist-get
                 'content_item_kinds
                 (alist-get 'internal_chat_message_metadata_passthrough payload))))
    (when (and (listp content) (listp kinds)
               (= (length content) (length kinds)))
      (codex--app-server-transcript-event-with-text
       'user
       (string-join
        (cl-loop for part in content
                 for kind in kinds
                 when (and (equal kind "user.text")
                           (equal (alist-get 'type part) "input_text")
                           (stringp (alist-get 'text part)))
                 collect (alist-get 'text part))
        "\n")))))

(defun codex--app-server-transcript-event-with-text (role text)
  "Return a transcript event with ROLE and TEXT when TEXT is meaningful."
  (when (and (stringp text) (not (string-blank-p text)))
    (cons role text)))

(defun codex--app-server-render-transcript-user (text)
  "Render transcript user TEXT."
  (codex--app-server-ensure-section-break)
  (let ((blank (make-string (codex--app-server-separator-width) ?\s)))
    (codex--app-server-insert (concat blank "\n"))
    (codex--app-server-insert
     (codex--app-server-pad-terminal-row
      (concat codex--app-server-user-prefix text))
     'codex-app-server-role-face)
    (codex--app-server-insert (concat "\n" blank))))

(defun codex--app-server-pad-terminal-row (text)
  "Return TEXT padded to the transcript terminal row width."
  (let ((padding (- (codex--app-server-separator-width) (string-width text))))
    (if (> padding 0)
        (concat text (make-string padding ?\s))
      text)))

(defun codex--app-server-render-transcript-agent (text)
  "Render transcript agent TEXT."
  ;; Hard wrapping before parsing splits table rows and formulas, and its
  ;; continuation indent prevents GFM from recognizing later headings.
  (if (or (string-match-p "^[^\n]*|[^\n]*\n[ |:-]*-[ |:-]*$" text)
          (string-match-p "^\\(?:#\\{1,6\\}[ \t]\\|[=-]+[ \t]*$\\)" text)
          (string-match-p codex--app-server-math-open text))
      (progn
        (setq codex--app-server-last-agent-message text)
        (codex--app-server-render-history-agent (list (cons 'text text))))
    (codex--app-server-render-wrapped-transcript text)))

(defun codex--app-server-render-wrapped-transcript (text)
  "Render TEXT with the transcript's explicit continuation indentation."
  (setq text (codex--app-server-transcript-cli-text text))
  (setq codex--app-server-last-agent-message text)
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert codex--app-server-bullet 'codex-app-server-role-face)
  (let ((start (codex--app-server-output-point)))
    (codex--app-server-insert
     (codex--app-server-wrap-transcript-message
      text codex--app-server-bullet))
    (codex--app-server-fontify-markdown
     start (codex--app-server-output-point))))

(defun codex--app-server-transcript-cli-text (text)
  "Return transcript TEXT normalized to the CLI's visible transcript form."
  (setq text
        (replace-regexp-in-string
         "\\[\\([^]\n]+\\)\\](\\([^)\n]+\\))"
         (lambda (match)
           (save-match-data
             (if (string-match "\\`\\[\\([^]\n]+\\)\\](\\([^)\n]+\\))\\'" match)
                 (codex--app-server-transcript-link-display
                  (match-string 1 match)
                  (match-string 2 match))
               match)))
         text t t))
  (replace-regexp-in-string ":\\(\n\\)- " ":\n\n- " text t))

(defun codex--app-server-transcript-link-display (label target)
  "Return a Markdown link with the CLI display for LABEL and TARGET."
  (let* ((decoded (url-unhex-string target))
         (path (if (string-prefix-p "file://" decoded)
                   (substring decoded 7)
                 decoded))
         (display (if (file-name-absolute-p path)
                      (file-relative-name path default-directory)
                    label)))
    (format "[%s](%s)" display target)))

(defun codex--app-server-wrap-transcript-message (text prefix)
  "Return transcript TEXT hard-wrapped for a message with PREFIX."
  (let ((first t))
    (mapconcat
     (lambda (line)
       (let ((wrapped (codex--app-server-wrap-transcript-line line prefix)))
         (prog1
             (cond
              (first wrapped)
              ((string-empty-p wrapped) "")
              (t (concat "  " wrapped)))
           (setq first nil))))
     (split-string text "\n")
     "\n")))

(defun codex--app-server-wrap-transcript-line (line prefix)
  "Return transcript LINE hard-wrapped for a message with PREFIX."
  (let* ((width (codex--app-server-separator-width))
         (first-width (max 1 (- width (string-width prefix))))
         (next-width (max 1 (- width 2)))
         (words (split-string line "[ \t]+" t))
         (current "")
         (current-width 0)
         lines)
    (dolist (word words)
      (let* ((word-width
              (codex--app-server-transcript-visible-token-width word))
             (limit (if lines next-width first-width))
             (candidate-width (if (string-empty-p current)
                                  word-width
                                (+ current-width 1 word-width)))
            (candidate (if (string-empty-p current)
                           word
                         (concat current " " word))))
        (if (or (string-empty-p current)
                (<= candidate-width limit))
            (setq current candidate
                  current-width candidate-width)
          (if-let* ((split (and (not (string-empty-p current))
                                (codex--app-server-split-transcript-token
                                 word (- limit current-width 1)))))
              (progn
                (push (concat current " " (car split)) lines)
                (setq current (cdr split)
                      current-width
                      (codex--app-server-transcript-visible-token-width
                       current)))
            (push current lines)
            (setq current word
                  current-width word-width)))))
    (when (or lines (not (string-empty-p current)))
      (push current lines))
    (string-join (nreverse lines) "\n  ")))

(defun codex--app-server-split-transcript-token (token max-width)
  "Split TOKEN at the last CLI-visible separator within MAX-WIDTH."
  (let (best)
    (when (> max-width 0)
      (dotimes (idx (length token))
        (let ((end (1+ idx)))
          (when (and (codex--app-server-transcript-token-break-p token idx)
                     (< end (length token))
                     (<= (codex--app-server-transcript-visible-token-width
                          (substring token 0 end))
                         max-width))
            (setq best end)))))
    (when best
      (cons (substring token 0 best)
            (substring token best)))))

(defun codex--app-server-transcript-token-break-p (token idx)
  "Return non-nil when TOKEN may wrap after character IDX."
  (pcase (aref token idx)
    (?/ t)
    (?- (and (> idx 0)
             (not (eq (aref token (1- idx)) ?-))))
    (_ nil)))

(defun codex--app-server-transcript-visible-token-width (token)
  "Return TOKEN width after inline Markdown markup is hidden."
  (string-width
   (replace-regexp-in-string
    "`" ""
    (replace-regexp-in-string
     "\\[\\([^]\n]+\\)\\](\\([^)\n]+\\))" "\\1" token t))))

(defun codex--app-server-render-transcript-separator ()
  "Render the CLI separator shown between transcript tool groups."
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert
   (concat (make-string (codex--app-server-separator-width) ?─) "\n")
   'codex-app-server-status-face))

(defun codex--app-server-separator-width ()
  "Return the visible width for a transcript separator."
  (if-let* ((window (get-buffer-window (current-buffer) t)))
      (max 48 (window-body-width window))
    (max 48 (window-body-width))))

(defun codex--app-server-render-history-item (item)
  "Render a single historical ITEM during resume."
  (pcase (alist-get 'type item)
    ("userMessage" (codex--app-server-render-history-user item))
    ("agentMessage" (codex--app-server-render-history-agent item))
    ("reasoning" (codex--app-server-render-history-reasoning item))
    ("commandExecution" (codex--app-server-render-completed-command item))
    ("fileChange" (codex--app-server-render-completed-filechange item))
    ("mcpToolCall" (codex--app-server-render-completed-tool-call item))
    ("webSearch" (codex--app-server-render-completed-web-search item))))

(defun codex--app-server-render-history-user (item)
  "Render a historical user-message ITEM."
  (codex--app-server-render-prompt
   (codex--app-server-content-text (alist-get 'content item))))

(defun codex--app-server-render-history-agent (item)
  "Render a historical agent-message ITEM with Markdown."
  (let ((start (codex--app-server-insert-message
                codex--app-server-bullet (or (alist-get 'text item) ""))))
    (codex--app-server-fontify-markdown start (codex--app-server-output-point))))

(defun codex--app-server-render-history-reasoning (item)
  "Render a historical reasoning ITEM summary as dimmed text."
  (let ((summary (codex--app-server-reasoning-summary-text
                  (alist-get 'summary item))))
    (unless (string-empty-p summary)
      (codex--app-server-insert-message
       codex--app-server-bullet summary 'codex-app-server-reasoning-face))))

(defun codex--app-server-content-text (content)
  "Return the text of a message CONTENT field (string or part list)."
  (cond ((stringp content) content)
        ((listp content)
         (mapconcat (lambda (part) (or (alist-get 'text part) ""))
                    (append content nil) ""))
        (t "")))

(defun codex--app-server-reasoning-summary-text (summary)
  "Return joined text for a reasoning SUMMARY field."
  (cond ((stringp summary) summary)
        ((listp summary)
         (mapconcat (lambda (part)
                      (if (stringp part) part (or (alist-get 'text part) "")))
                    (append summary nil) "\n"))
        (t "")))

(defun codex--app-server-command-display (item)
  "Return the command line to display for command ITEM."
  (let ((actions (alist-get 'commandActions item)))
    (or (and (= (length actions) 1)
             (alist-get 'command (elt actions 0)))
        (codex--app-server-strip-shell-wrapper (or (alist-get 'command item) "")))))

(defun codex--app-server-strip-shell-wrapper (command)
  "Extract the shell script from COMMAND as quoted by the app server."
  (if (string-match "\\`/[^ ]*sh -lc " command)
      (let ((script (substring command (match-end 0))))
        (cond
         ((and (string-prefix-p "'" script) (string-suffix-p "'" script))
          (if (> (length script) 1) (substring script 1 -1) script))
         ((and (> (length script) 1) (string-prefix-p "\"" script) (string-suffix-p "\"" script))
          (replace-regexp-in-string "\\\\\\([\"\\\\$]\\)" "\\1"
                                    (substring script 1 -1)))
         (t script)))
    command))

(defun codex--app-server-fold-output (output)
  "Return OUTPUT folded to `codex-app-server-max-command-output-lines'."
  (let* ((lines (split-string output "\n"))
         (limit codex-app-server-max-command-output-lines))
    (if (<= (length lines) limit)
        output
      (concat (string-join (seq-take lines limit) "\n")
              (format "\n… +%d lines" (- (length lines) limit))))))

(defun codex--app-server-fontify-completed-message (item)
  "Apply Markdown faces to the rendered agent message for ITEM."
  (codex--app-server-cancel-markdown-render)
  (setq codex--app-server-last-agent-message (alist-get 'text item))
  (let* ((id (alist-get 'id item))
         (start (gethash id codex--app-server-agent-items))
         (text codex--app-server-last-agent-message))
    (cond
     ((markerp start)
      (codex--app-server-fontify-markdown
       (marker-position start) (codex--app-server-output-point)))
     ((and (not start) (stringp text) (not (string-empty-p text)))
      ;; A provider can send only the completed item, with no deltas.
      (puthash id t codex--app-server-agent-items)
      (codex--app-server-render-history-agent item)))))

(defun codex--app-server-fontify-markdown (start end)
  "Render Markdown over the region between START and END.
Uses `gfm-mode' when available, falling back to a built-in highlighter."
  (save-excursion
    (if (and codex-app-server-render-markdown (codex--app-server-markdown-available-p))
        (codex--app-server-render-markdown-region start end)
      (codex--app-server-fontify-markdown-basic start end))))

(defun codex--app-server-markdown-available-p ()
  "Return non-nil when `gfm-mode' can render Markdown."
  (or (fboundp 'gfm-mode)
      (require 'markdown-mode nil t)))

(defun codex--app-server-render-markdown-region (start end)
  "Render the Markdown region between START and END with `gfm-mode'."
  (let ((inhibit-read-only t)
        (rendered (codex--app-server-markdown-rendered-string
                   (buffer-substring-no-properties start end))))
    ;; Streaming can render the same region many times.
    (unless (and (listp buffer-invisibility-spec)
                 (memq 'markdown-markup buffer-invisibility-spec))
      (add-to-invisibility-spec 'markdown-markup))
    ;; The last streaming pass may have ended inside a block or link.
    (with-silent-modifications
      (remove-list-of-text-properties
       start end '(display invisible composition keymap mouse-face help-echo face
                          codex-math codex-tex codex-tex-result codex-block))
      (put-text-property start end 'wrap-prefix (get-text-property start 'line-prefix))
      (codex--app-server-transplant-markdown rendered start)
      (codex--tex-render-region start end))))

(defvar markdown-mode-mouse-map)

(defun codex--app-server-link-map ()
  "Handle clicks and both forms of Return on rendered Codex links."
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map markdown-mode-mouse-map)
    (when markdown-mode-mouse-map
      (define-key map [mouse-2] #'codex--app-server-click-link))
    (define-key map (kbd "RET") #'markdown-follow-thing-at-point)
    (define-key map [return] #'markdown-follow-thing-at-point)
    map))

(defun codex--app-server-click-link (event)
  "Follow the Markdown link under mouse EVENT."
  (interactive (list last-command-event))
  (posn-set-point (event-start event))
  (markdown-follow-thing-at-point current-prefix-arg))

(defun codex--app-server-markdown-rendered-string (text)
  "Return TEXT fontified through `gfm-mode' with markup hidden.
TEXT may be a partial stream, so a temporary final newline satisfies
`markdown-mode' buffer-boundary assumptions without changing the result."
  (let ((width (- (codex--app-server-display-width) 2))
        (renderer (pcase codex-app-server-math-renderer
                    ('auto (if (display-graphic-p) 'latex 'unicode))
                    (other other))))
    (with-temp-buffer
      (insert text)
      (let ((text-end (point)))
        (unless (bolp)
          (insert "\n"))
        (delay-mode-hooks (gfm-mode))
        (setq-local markdown-mode-mouse-map (codex--app-server-link-map))
        (setq-local markdown-hide-markup t)
        (setq-local markdown-regex-escape
                    codex--app-server-markdown-escape-regexp)
        ;; The CLI has no metadata extension, so a message that opens with
        ;; `Summary: ...' is plain text, not a MultiMarkdown key/value block.
        (setq-local markdown-regex-declarative-metadata regexp-unmatchable)
        (setq-local markdown-regex-pandoc-metadata regexp-unmatchable)
        (let ((spans (and (string-match-p codex--app-server-math-open text)
                          (progn
                            (syntax-propertize (point-max))
                            (codex--app-server-mask-math renderer)))))
          (font-lock-ensure)
          (codex--app-server-display-math spans width renderer)
          (codex--app-server-layout-markdown width)
          (buffer-substring (point-min) text-end))))))

(defun codex--app-server-mask-math (renderer)
  "Reserve TeX spans in the scratch buffer for RENDERER.
Keep positions identical to the source.  Markdown must never parse subscripts
as emphasis, or standalone minus signs as heading underlines."
  (goto-char (point-min))
  (let (spans (case-fold-search nil))
    (while (re-search-forward codex--app-server-math-open nil t)
      (let ((beg (match-beginning 0))
            (open (match-string-no-properties 0)))
        (unless (or (codex--app-server-escaped-p beg)
                    (markdown-code-block-at-point-p beg)
                    (markdown-inline-code-at-pos-p beg))
          (when-let* ((span (codex--app-server-math-span beg open renderer)))
            (push span spans)))))
    (dolist (span spans)
      (pcase-let ((`(,beg ,end . ,_) span))
        (goto-char beg)
        (delete-region beg end)
        (insert (make-string (- end beg) ?x))))
    spans))

(defun codex--app-server-escaped-p (pos)
  "Return non-nil if an odd number of backslashes precedes POS."
  (save-excursion
    (goto-char pos)
    (cl-oddp (skip-chars-backward "\\\\"))))

(defun codex--app-server-math-span (beg open renderer)
  "Read math after OPEN at BEG for RENDERER, reserving partial blocks."
  (let* ((start (point))
         (bracket (equal open "\\["))
         (dollar (equal open "$"))
         (environment (string-prefix-p "\\begin{" open))
         (close (if environment (concat "\\end" (substring open 6))
                  (pcase open ("\\[" "\\]") ("\\(" "\\)") (_ open))))
         (block (and (or environment bracket (equal open "$$"))
                     (save-excursion
                       (goto-char beg)
                       (skip-chars-backward " \t")
                       (bolp))))
         (limit (cond
                 (block nil)
                 ((and (eq renderer 'latex) (not dollar) (not (equal open "$$")))
                  ;; An unclosed inline delimiter must not swallow the next
                  ;; paragraph, code fence or a later formula.
                  (save-excursion
                    (when (re-search-forward
                           (concat "^[ \t]*$\\|^[ \t]*" (regexp-opt '("~~~" "```"))
                                   "\\|" (regexp-quote open))
                           nil t)
                      (match-beginning 0))))
                 (t (line-end-position))))
         (end (save-excursion
                (let (found)
                  (while (and (not found) (search-forward close limit t))
                    (unless (codex--app-server-escaped-p (match-beginning 0))
                      (setq found (point))))
                  found))))
    (cond
     ((and block (not end))
      ;; The closing delimiter may arrive in a later delta.  Leave the
      ;; scratch buffer's final newline available to GFM.
      (goto-char (1- (point-max)))
      (list beg (point) t nil nil))
     (end
      (let* ((stop (- end (length close)))
             (display (and block (save-excursion
                                   (goto-char end)
                                   (skip-chars-forward " \t")
                                   (eolp)))))
        (when (and (> stop start)
                   (or (not bracket) display (eq renderer 'latex))
                   (not (and dollar
                             (or (memq (char-after start) '(?\s ?\t))
                                 (memq (char-before stop) '(?\s ?\t))
                                 (and (char-after end) (<= ?0 (char-after end) ?9))))))
          (goto-char end)
          (let* ((raw (buffer-substring-no-properties beg end))
                 (source (if environment raw (buffer-substring-no-properties start stop))))
            (list beg end display
                  (or (and (eq renderer 'unicode)
                           (or display (not (equal open "$$")))
                           (codex--math-render source display))
                      ;; Table cells read inline values from the masked buffer.
                      (and (not display) raw))
                  (list raw source (or display environment))))))))))

(defun codex--app-server-display-math (spans width renderer)
  "Mark math SPANS for RENDERER in a scratch buffer of WIDTH columns."
  (dolist (span spans)
    (pcase-let ((`(,beg ,end ,block ,rendered ,key) span))
      (set-text-properties beg end nil)
      (when key
        (when (eq renderer 'latex)
          (put-text-property beg end 'codex-tex key))
        (when (eq renderer 'source)
          (setq rendered (car key)))
        (when (and block rendered (eq renderer 'unicode))
          (put-text-property beg end 'codex-math rendered))
        (when (and rendered (or (not block)
                                (codex--app-server-math-fits-p rendered width)))
          (put-text-property beg end 'codex-display rendered))))))

(defun codex--app-server-math-fits-p (text width)
  "Return non-nil if every row in TEXT fits WIDTH columns."
  (seq-every-p (lambda (line) (<= (string-width line) width))
               (split-string text "\n")))

(defun codex--app-server-resize-math (width)
  "Keep stacked math aligned at WIDTH, exposing the source when too narrow."
  (let ((pos (point-min)) (end (codex--app-server-output-point)))
    (with-silent-modifications
      (while (< pos end)
        (let ((next (next-single-property-change pos 'codex-math nil end)))
          (when-let* ((rendered (get-text-property pos 'codex-math)))
            (put-text-property pos next 'display
                               (and (codex--app-server-math-fits-p rendered width)
                                    rendered)))
          (setq pos next))))))

(defun codex--app-server-layout-markdown (width)
  "Add CLI display replacements to fontified Markdown within WIDTH columns."
  (goto-char (point-min))
  (codex--app-server-layout-links)
  (goto-char (point-min))
  (let (indents previous last-width)
    (while (not (eobp))
      (cond
       ((markdown-code-block-at-point-p)
        (setq indents nil))
       ((looking-at "[ \t]*$")
        ;; Consecutive blank lines separate paragraphs only once.
        (unless previous
          (put-text-property (point) (line-beginning-position 2) 'codex-display ""))
        (setq indents nil))
       ((looking-at "\\(#+\\) ")
        ;; In a graphical frame keep the heading-level face from GFM.
        ;; Terminal Codex deliberately shows the leading hashes.
        (unless (display-graphic-p)
          (put-text-property
           (point) (line-end-position) 'face
           (codex--app-server-heading-style (length (match-string 1)))))
        (setq indents nil))
       ((and (save-excursion (search-forward "|" (line-end-position) t))
             (codex--app-server-layout-table width))
        (setq indents nil))
       ((looking-at "\\([ \t]*\\)\\([-+*]\\|[0-9]+[.)]\\)[ \t]+")
        (let* ((indent (length (match-string 1)))
               (marker (match-string-no-properties 2))
               (end (match-end 2))
               (body (match-end 0))
               (sibling (and indents (= indent (car indents))))
               (gap (and previous (or (null indents) (< indent (car indents)))))
               (glyph (if (= (length marker) 1) "•" marker)))
          (while (and indents (<= indent (car indents))) (pop indents))
          (let* ((bullet (concat (make-string (* 4 (length indents)) ?\s)
                                 (propertize glyph 'face
                                             (if (= (length marker) 1)
                                                 'codex-app-server-list-face
                                               '(:foreground "#5f5fff")))))
                 (prefix (1+ (length bullet))))
            (put-text-property (point) end 'codex-display
                               (if (or gap (and sibling (> last-width width)))
                                   (concat "\n" bullet)
                                 bullet))
            (when sibling
              (put-text-property (point) (1+ (point)) 'codex-block
                                 (list 'item (- end (point)) last-width bullet)))
            (put-text-property (point) (line-end-position) 'wrap-prefix
                               (make-string (+ 2 prefix) ?\s))
            (setq last-width
                  (+ prefix (string-width
                             (codex--app-server-visible-cell body (line-end-position)))))
            (codex--app-server-mark-wraps body prefix width))
          (push indent indents)))
       (t
        (setq indents nil)
        (codex--app-server-mark-wraps (point) 0 width)
        (when (looking-at " *\\(?:---+\\|\\*\\*\\*+\\|___+\\) *$")
          (put-text-property (point) (line-end-position) 'codex-display "———"))))
      (setq previous (not (looking-at-p "[ \t]*$")))
      (forward-line 1))))

(defun codex--app-server-mark-wraps (start prefix width)
  "Measure words starting at START, after PREFIX columns, for WIDTH.
Save the widths and source positions of the spaces between words so
resizing does not require parsing inline formatting again."
  (let ((end (line-end-position)) (word start) words)
    (save-excursion
      (goto-char start)
      (while (search-forward " " end t)
        (let ((space (1- (point))))
          (unless (or (get-text-property space 'codex-display)
                      (get-text-property space 'invisible))
            (push (cons (- space start)
                        (string-width (codex--app-server-visible-cell word space)))
                  words)
            (setq word (point))))))
    (when words
      (setq words (nreverse words))
      (put-text-property start (1+ start) 'codex-block (list 'wrap prefix words))
      (codex--app-server-edge-breaks start prefix words width 'codex-display))))

(defun codex--app-server-edge-breaks (start prefix words width prop)
  "Use PROP for spaces after WORDS that exactly reach WIDTH.
Offsets are relative to START.  PREFIX is the list indentation.
Emacs normally moves a fitting word to the next line when the space
following it would cross the edge.  The CLI keeps the word in place."
  (let ((available (max 1 (- width prefix))) (col 0))
    (pcase-dolist (`(,offset . ,size) words)
      (let ((pos (+ start offset)))
        (setq col (if (> (+ col size) available) size (+ col size)))
        (cond ((= col available)
               (put-text-property pos (1+ pos) prop (concat "\n" (make-string prefix ?\s)))
               (setq col 0))
              (t
               (when (get-text-property pos prop)
                 (remove-text-properties pos (1+ pos) (list prop nil)))
               (cl-incf col)))))))

(defun codex--app-server-layout-links ()
  "Give each label and its displayed destination a single link keymap."
  (while (re-search-forward "\\[[^]\n]+\\](" nil t)
    (let ((start (match-beginning 0))
          (suffix (- (point) 2)))
      (when (and (get-text-property start 'invisible)
                 (not (markdown-code-block-at-point-p start)))
        (pcase-let ((`(,from ,end ,label ,url . ,_) (markdown-link-at-pos start)))
          (when (and (equal from start) (stringp url) (stringp label)
                     (not (string-empty-p url)) (> end suffix))
            (let* ((path (string-remove-prefix "file://" url))
                   (target (if (file-name-absolute-p path)
                               (file-relative-name (url-unhex-string path))
                             url)))
              (put-text-property (1+ start) end 'keymap markdown-mode-mouse-map)
              (unless (equal label target)
                (remove-list-of-text-properties suffix end '(invisible))
                ;; Emacs hit-tests the replacement at the closing bracket.
                (let ((display (concat " (" (propertize target 'face 'codex-app-server-link-face)
                                       ")")))
                  (add-text-properties suffix end
                                       (list 'mouse-face 'markdown-highlight-face
                                             'help-echo url 'codex-display display))
                  (add-text-properties 0 (length display)
                                       (list 'keymap markdown-mode-mouse-map
                                             'mouse-face 'markdown-highlight-face
                                             'help-echo url)
                                       display))))
            (goto-char end)))))))

(defun codex--app-server-layout-table (width)
  "Render a pipe table in WIDTH columns and move to its last row.
Return nil without moving if the following line is not a separator."
  (when (save-excursion
          (forward-line 1)
          (looking-at-p "[ \t|:-]*-[ \t|:-]*$"))
    (let* ((header (codex--app-server-table-cells))
           (spec (save-excursion (forward-line 1) (codex--app-server-table-cells))))
      (when (and header (= (length header) (length spec))
                 (cl-every (lambda (x) (string-match-p "\\`:?-+:?\\'" x)) spec))
        (let ((start (point)) (rows (list header)))
          (forward-line 1)
          (while (save-excursion
                   (forward-line 1)
                   (search-forward "|" (line-end-position) t))
            (forward-line 1)
            (push (codex--app-server-table-cells) rows))
          (save-excursion
            (goto-char start)
            (codex--app-server-display-table (nreverse rows) spec width))
          t)))))

(defun codex--app-server-table-cells ()
  "Split this row on unescaped pipes and return its visible cell strings."
  (save-excursion
    (let ((end (line-end-position)) start cells)
      (skip-chars-forward " \t" end)
      (when (eq (char-after) ?|) (forward-char))
      (setq start (point))
      (while (re-search-forward "\\\\\\(.\\)\\||" end t)
        (unless (match-beginning 1)
          (push (codex--app-server-visible-cell start (1- (point))) cells)
          (setq start (point))))
      (unless (string-blank-p (buffer-substring-no-properties start end))
        (push (codex--app-server-visible-cell start end) cells))
      (nreverse cells))))

(defun codex--app-server-visible-cell (start end)
  "Return the visible text between START and END without Markdown delimiters."
  (let (parts)
    (while (< start end)
      (let* ((display (get-text-property start 'codex-display))
             (next (next-single-property-change
                    start (if display 'codex-display 'invisible) nil end)))
        (cond
         (display (push display parts))
         ((not (get-text-property start 'invisible))
          (setq next (next-single-property-change start 'codex-display nil next))
          (setq next (next-single-property-change start 'face nil next))
          (let ((part (buffer-substring-no-properties start next))
                (face (get-text-property start 'face)))
            (when face
              (put-text-property 0 (length part) 'face
                                 (codex--app-server-markdown-face face) part))
            (push part parts))))
        (setq start next)))
    (string-trim (apply #'concat (nreverse parts)))))

(defun codex--app-server-display-table (rows spec width &optional live)
  "Format ROWS using alignment SPEC within WIDTH, in scratch or LIVE output."
  (let* ((count (length spec))
         (metrics (codex--app-server-table-metrics rows count))
         (widths (codex--app-server-table-widths rows count width metrics))
         (prop (if live 'display 'codex-display))
         (end (save-excursion (forward-line (length rows)) (line-end-position))))
    (unless live
      ;; Save parsed cells, since once displayed a row hides its inline markup.
      (put-text-property (point) (1+ (point)) 'codex-block (list 'table rows spec)))
    (if (text-property-not-all (point) end 'codex-tex nil)
        (codex--app-server-tex-table rows (or widths (make-list count 3)) prop)
      (remove-list-of-text-properties (point) end (list prop 'invisible))
      (cond
       ((and (cdr rows)
             (or (null widths)
                 (codex--app-server-table-records-p (cdr rows) widths metrics)))
        (put-text-property (point) end prop
                           (codex--app-server-table-records rows metrics width)))
       (widths
        (let ((light (codex--app-server-table-rule widths ?─))
              (first t))
          (put-text-property
           (point) (line-end-position) prop
           (propertize (codex--app-server-table-row (car rows) widths spec)
                       'face 'codex-app-server-table-header-face))
          (forward-line 1)
          (put-text-property (point) (line-end-position) prop
                             (codex--app-server-table-rule widths ?━))
          (dolist (row (cdr rows))
            (forward-line 1)
            (put-text-property (point) (line-end-position) prop
                               (concat (unless first (concat light "\n"))
                                       (codex--app-server-table-row row widths spec)))
            (setq first nil))))))))

(defun codex--app-server-tex-table (rows widths prop)
  "Align ROWS using WIDTHS and PROP without covering equation images.
A display string replacing a whole row cannot itself display images.
Replace only the pipes between cells with graphical tab stops."
  (let ((start (point)))
    (dotimes (row (1+ (length rows)))
      (let ((end (line-end-position)) (column 2) (remaining widths))
        (if (= row 1)
            (put-text-property (point) end prop
                               (codex--app-server-table-rule widths ?━))
          (when (and (zerop row) (eq prop 'codex-display))
            (add-face-text-property (point) end 'bold))
          (skip-chars-forward " \t" end)
          (let ((first (point)))
            (while (search-forward "|" end t)
              (let ((pos (1- (point))))
                (unless (or (get-text-property pos 'codex-tex)
                            (codex--app-server-escaped-p pos))
                  (put-text-property
                   pos (point) prop
                   (if (or (= pos first) (not (cdr remaining)))
                       ""
                     (cl-incf column (+ 4 (pop remaining)))
                     (list 'space :align-to column))))))))
        (forward-line 1)))
    (goto-char start)))

(defun codex--app-server-resize-blocks (width)
  "Reflow tables and list spacing at WIDTH without re-fontifying messages."
  (save-excursion
    (with-silent-modifications
      (save-restriction
        ;; A streaming table can end immediately before the composer rule.
        (narrow-to-region (point-min) (codex--app-server-output-point))
        (goto-char (point-min))
        (let (pos)
          (while (setq pos (text-property-not-all (point) (point-max) 'codex-block nil))
            (goto-char pos)
            (pcase (get-text-property pos 'codex-block)
              (`(table ,rows ,spec)
               (codex--app-server-display-table rows spec width t))
              (`(wrap ,prefix ,words)
               (codex--app-server-edge-breaks pos prefix words width 'display))
              (`(item ,size ,previous ,bullet)
               (put-text-property pos (+ pos size) 'display
                                  (if (> previous width) (concat "\n" bullet) bullet))))
            (goto-char (1+ pos))))))))

(defun codex--app-server-table-metrics (rows count)
  "Return kind, preferred minimum and natural width for COUNT columns of ROWS.
Use the Codex CLI 0.179 table categories.  Short labels resist wrapping
while long tokens and prose can give up more space."
  (cl-loop
   for i below count
   for header = (or (nth i (car rows)) "")
   for cells = (delq nil (mapcar (lambda (row) (nth i row)) (cdr rows)))
   for body = (seq-remove #'string-blank-p cells)
   for tokens = (mapcar #'string-width (mapcan #'split-string body))
   for words = (length tokens)
   for longest = (apply #'max 0 tokens)
   for natural = (apply #'max 3 (string-width header) (mapcar #'string-width cells))
   for kind = (cond ((and (> words 0)
                          (>= (* 2 (seq-count (lambda (n) (>= n 20)) tokens)) words))
                     'token)
                    ((if body
                         (or (>= words (* 4 (length body)))
                             (>= (apply #'+ (mapcar #'string-width body))
                                 (* 28 (length body))))
                       (or (>= (length (split-string header)) 4)
                           (>= (string-width header) 28)))
                     'prose)
                    (t 'compact))
   for preferred = (if (eq kind 'compact)
                       (apply #'max 3 (min 16 longest)
                              (mapcar #'string-width (split-string header)))
                     16)
   collect (list kind (min preferred natural) natural)))

(defun codex--app-server-table-widths (rows count width &optional metrics)
  "Fit COUNT columns of ROWS within WIDTH, reusing METRICS if available.
Reserve padding, gutters and three characters per column.  Distribute
space up to preferred minima first, then up to natural widths."
  (let ((free (- (+ width 2) (* count 7)))
        (sizes (make-vector count 3))
        (columns (or metrics (codex--app-server-table-metrics rows count))))
    (when (>= free 0)
      (dolist (target '(1 2))
        (dolist (kind '(compact prose token))
          (when (> free 0)
            (let ((needs (cl-loop for col in columns for i from 0
                                  when (eq (car col) kind)
                                  collect (cons i (- (nth target col) (aref sizes i))))))
              (setq free (codex--app-server-share-columns sizes needs free))))))
      (append sizes nil))))

(defun codex--app-server-share-columns (sizes needs free)
  "Share FREE columns across NEEDS, updating SIZES and returning the surplus.
Each entry of NEEDS is an index and the space that column can use."
  (let ((remaining (length needs)))
    (setq needs (sort needs (lambda (a b) (< (cdr a) (cdr b)))))
    (while (and needs (<= (cdar needs) (/ free remaining)))
      (pcase-let ((`(,i . ,amount) (pop needs)))
        (cl-incf (aref sizes i) amount)
        (cl-decf free amount)
        (cl-decf remaining)))
    ;; The rightmost columns get any odd characters.
    (dolist (need (sort needs (lambda (a b) (< (car a) (car b)))))
      (let ((amount (/ free remaining)))
        (cl-incf (aref sizes (car need)) amount)
        (cl-decf free amount)
        (cl-decf remaining)))
    free))

(defun codex--app-server-table-records-p (body widths metrics)
  "Whether BODY would be easier to read as records given WIDTHS and METRICS."
  (let ((threshold (if (cdr body) (max 2 (ceiling (length body) 3)) 1))
        (affected 0))
    (catch 'records
      (dolist (row body)
        (let ((tall 0))
          (when (cl-loop
                 for text in row for width in widths for (kind) in metrics
                 for height = (unless (eq kind 'compact)
                                (length (codex--app-server-wrap-cell text width)))
                 thereis
                 (or (and (or (eq kind 'compact) (and (eq kind 'token) (< width 12)))
                          (seq-some (lambda (word) (> (string-width word) width))
                                    (split-string text)))
                     (and height (>= height 4) (>= (cl-incf tall) 2))
                     (and (eq kind 'prose) (< width 12) (>= height 7))))
            (when (>= (cl-incf affected) threshold) (throw 'records t)))))
      nil)))

(defun codex--app-server-table-records (rows metrics width)
  "Format narrow ROWS as labeled records according to METRICS and WIDTH."
  (let* ((labels (car rows))
         (indent (+ 3 (apply #'max (mapcar #'string-width labels))))
         (aligned (>= (- width indent)
                      (if (seq-every-p (lambda (c) (eq (car c) 'compact)) metrics) 12 24)))
         (gap (make-string (if aligned indent 2) ?\s))
         (rule (propertize (make-string (max 1 width) ?─) 'face 'codex-app-server-status-face)))
    (mapconcat
     (lambda (row)
       (string-join
        (cl-loop for label in labels for i from 0
                 for value = (or (nth i row) "")
                 for head = (if aligned
                                (concat label (make-string (- indent 1 (string-width label)) ?\s))
                              (concat (string-join (codex--app-server-wrap-cell
                                                    label (max 1 (1- width))) "\n ")
                                      "\n" gap))
                 collect
                 (concat " " (propertize head 'face 'codex-app-server-table-header-face)
                         (string-join (codex--app-server-wrap-cell
                                       value (max 1 (- width (length gap))))
                                      (concat "\n" gap))))
        "\n"))
     (cdr rows) (concat "\n" rule "\n"))))

(defun codex--app-server-table-rule (widths char)
  "Join runs of CHAR following column WIDTHS."
  (propertize (mapconcat (lambda (width) (make-string (+ 2 width) char)) widths "  ")
              'face 'codex-app-server-status-face))

(defun codex--app-server-table-row (row widths spec)
  "Wrap and align ROW according to WIDTHS and SPEC."
  (let ((columns (mapcar (lambda (width)
                           (codex--app-server-wrap-cell (or (pop row) "") width))
                         widths))
        lines)
    (while (seq-some #'identity columns)
      (let ((cells nil))
        (cl-loop for column on columns for width in widths for align in spec do
                 (push (codex--app-server-align-cell
                        (or (pop (car column)) "") width align)
                       cells))
        (push (string-trim-right (string-join (nreverse cells) "  ")) lines)))
    (string-join (nreverse lines) "\n")))

(defun codex--app-server-wrap-cell (text width)
  "Wrap TEXT at word boundaries and split long tokens to fit WIDTH."
  (setq text (subst-char-in-string ?\t ?\s text))
  (if (<= (string-width text) width) (list text)
    (with-temp-buffer
      (insert text)
      (goto-char (point-min))
      (let (lines)
        (while (not (eobp))
          (narrow-to-region (point) (point-max))
          (when (and (> (move-to-column width) width) (> (point) (1+ (point-min))))
            (backward-char))
          (unless (or (eobp) (eq (char-after) ?\s))
            (when-let* ((space (save-excursion (search-backward " " nil t))))
              (goto-char space)))
          (push (buffer-substring-no-properties (point-min) (point)) lines)
          (skip-chars-forward " "))
        (nreverse lines)))))

(defun codex--app-server-align-cell (text width spec)
  "Pad TEXT to WIDTH as specified by the Markdown separator SPEC."
  (let* ((space (max 0 (- width (string-width text))))
         (left (cond ((not (string-suffix-p ":" spec)) 0)
                     ((string-prefix-p ":" spec) (/ space 2))
                     (t space))))
    (concat (make-string (1+ left) ?\s) text (make-string (1+ (- space left)) ?\s))))

(defun codex--app-server-transplant-markdown (rendered start)
  "Copy display properties from RENDERED onto the buffer from START.
Copy our layout replacements and Markdown faces.  Leave editor-specific
alignment and other display properties in the scratch buffer."
  (let ((pos 0)
        (len (length rendered)))
    (while (< pos len)
      (let ((next (or (next-property-change pos rendered) len)))
        (when-let* ((display (get-text-property pos 'codex-display rendered)))
          (put-text-property (+ start pos) (+ start next) 'display display))
        (when (and (display-graphic-p)
                   (memq (get-text-property pos 'face rendered)
                         '(markdown-header-delimiter-face markdown-header-rule-face)))
          (put-text-property (+ start pos) (+ start next) 'display ""))
        (dolist (prop '(face invisible composition keymap mouse-face help-echo
                        codex-math codex-tex codex-block wrap-prefix))
          (when-let* ((value (get-text-property pos prop rendered)))
            (when (eq prop 'face)
              (setq value (codex--app-server-markdown-face value)))
            (put-text-property (+ start pos) (+ start next) prop value)))
        (setq pos next)))))

(defun codex--app-server-heading-style (level)
  "Return the CLI style for a heading of LEVEL."
  (pcase level
    (1 '(bold underline codex-app-server-accent-face))
    (2 'codex-app-server-heading-face)
    (3 '(bold italic codex-app-server-model-face))
    (_ '(italic codex-app-server-model-face))))

(defun codex--app-server-markdown-face (value)
  "Translate Markdown face VALUE to the native session palette."
  (let ((faces (ensure-list value)))
    (cond
     ((memq 'markdown-inline-code-face faces) 'codex-app-server-code-face)
     ((seq-intersection faces '(markdown-link-face markdown-url-face
                                markdown-plain-url-face))
      'codex-app-server-link-face)
     ((memq 'markdown-bold-face faces) '(bold codex-app-server-accent-face))
     ((memq 'markdown-italic-face faces) '(italic codex-app-server-accent-face))
     ((memq 'markdown-blockquote-face faces) 'codex-app-server-quote-face)
     ((cl-loop for face in '(markdown-header-face-1 markdown-header-face-2
                             markdown-header-face-3 markdown-header-face-4
                             markdown-header-face-5 markdown-header-face-6)
               for level from 1
               when (memq face faces)
               return (append (ensure-list (codex--app-server-heading-style level))
                              faces)))
     (t value))))

(defun codex--app-server-fontify-markdown-basic (start end)
  "Apply lightweight Markdown faces to the region between START and END.
The region is narrowed so a heading on the first line is recognized even
when it follows the item bullet, which precedes START on the same line."
  (let ((inhibit-read-only t))
    (save-restriction
      (narrow-to-region start end)
      (codex--app-server-fontify-matches
       "^#+ .*$" 'codex-app-server-heading-face (point-min) (point-max))
      (codex--app-server-fontify-matches
       "\\*\\*[^*\n]+\\*\\*" 'bold (point-min) (point-max))
      (codex--app-server-fontify-matches
       "`[^`\n]+`" 'codex-app-server-code-face (point-min) (point-max))
      (codex--app-server-fontify-matches
       "^```\\(?:.\\|\n\\)*?^```$" 'codex-app-server-code-face
       (point-min) (point-max)))))

(defun codex--app-server-fontify-matches (regexp face start end)
  "Put FACE on each match of REGEXP between START and END."
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char start)
      (while (re-search-forward regexp end t)
        (put-text-property (match-beginning 0) (match-end 0) 'face face)))))

(defun codex--app-server-handle-server-request (message)
  "Answer app-server request MESSAGE, deferring interactive approvals."
  (pcase (alist-get 'method message)
    ("currentTime/read"
     (codex--app-server-send-response
      (alist-get 'id message) `((currentTimeAt . ,(floor (float-time))))))
    ("item/tool/requestUserInput" (codex--app-server-queue-question message))
    ((and "mcpServer/elicitation/request"
          (guard (equal (alist-get 'mode (alist-get 'params message))
                        "openai/userVerification")))
     (codex--app-server-queue-verification message))
    (_ (let ((buffer (current-buffer)))
         (run-at-time 0 nil #'codex--app-server-answer-server-request
                      buffer message)))))

(defun codex--app-server-queue-verification (message)
  "Register identity verification MESSAGE before deferring its approval UI."
  (unless (hash-table-p codex--app-server-verifications)
    (setq codex--app-server-verifications (make-hash-table :test 'equal)))
  (let* ((params (alist-get 'params message))
         (key (cons (alist-get 'threadId params) (alist-get 'id message)))
         (record (list :key key :process codex--app-server-process
                       :callbacks codex--app-server-pending-requests
                       :params params :turn (alist-get 'turnId params)
                       :timer nil :native-id nil :finished nil)))
    (when-let* ((old (gethash key codex--app-server-verifications)))
      (codex--app-server-cancel-verification old))
    (puthash key record codex--app-server-verifications)
    (if (codex--app-server-verification-current-p record)
        (setf (plist-get record :timer)
              (run-at-time 0 nil #'codex--app-server-prompt-verification
                           (current-buffer) record))
      (codex--app-server-cancel-verification record t))))

(defun codex--app-server-verification-current-p (record)
  "Return non-nil if RECORD still belongs to this live connection and thread."
  (and (not (plist-get record :finished))
       (hash-table-p codex--app-server-verifications)
       (eq record (gethash (plist-get record :key)
                          codex--app-server-verifications))
       (eq (plist-get record :process) codex--app-server-process)
       (process-live-p codex--app-server-process)
       (equal (car (plist-get record :key)) codex--app-server-thread-id)))

(defun codex--app-server-prompt-verification (buffer record)
  "Offer Verify and approve or Cancel for RECORD in its original BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (codex--app-server-verification-current-p record)
        (if (or codex--app-server-verification-prompt-active
                (active-minibuffer-window))
            (setf (plist-get record :timer)
                  (run-at-time 0.1 nil #'codex--app-server-prompt-verification
                               buffer record))
          (let ((codex--app-server-verification-prompt-active t))
            (condition-case nil
                (let ((choice (codex--app-server-read-verification
                               (plist-get record :params))))
                  (when (codex--app-server-verification-current-p record)
                    (if (eq choice ?y)
                        (codex--app-server-start-verification record)
                      (codex--app-server-cancel-verification record t))))
              (quit (codex--app-server-cancel-verification record t))
              (error (codex--app-server-verification-failed record)))))))))

(defun codex--app-server-read-verification (params)
  "Validate PARAMS and return the explicit native approval choice."
  (let ((title (alist-get 'title params))
        (description (alist-get 'description params))
        (server (alist-get 'serverName params))
        (challenge (alist-get 'challenge params)))
    (unless (and (stringp title) (> (string-bytes title) 0)
                 (<= (string-bytes title) 256)
                 (stringp description) (<= (string-bytes description) 4096)
                 (stringp server) (stringp challenge)
                 (not (string-empty-p challenge)))
      (error "Invalid identity verification request"))
    (car (read-multiple-choice
          (format "%s\nServer: %s\n%s" title server description)
          '((?y "Verify and approve" "Approve this verification only")
            (?c "Cancel this request" "Cancel this request"))))))

(defun codex--app-server-start-verification (record)
  "Start the explicitly approved local signing operation for RECORD."
  (let ((buffer (current-buffer))
        (params (plist-get record :params)))
    ;; Reserve the identity before send-json can reenter through a filter.
    ;; send-request allocates this exact next id before touching the transport.
    (setf (plist-get record :native-id) (1+ codex--app-server-next-request-id))
    (codex--app-server-send-request
     "userVerification/verify"
     `((challenge . ,(alist-get 'challenge params))
       (title . ,(alist-get 'title params))
       (description . ,(alist-get 'description params)))
     (lambda (result error)
       (when (buffer-live-p buffer)
         (with-current-buffer buffer
           (codex--app-server-complete-verification record result error)))))))

(defun codex--app-server-complete-verification (record result error)
  "Complete RECORD with RESULT or ERROR without exposing private payloads."
  (condition-case nil
      (when (codex--app-server-verification-current-p record)
        (let ((proof (and (not error) (alist-get 'proof result))))
          (if (codex--app-server-verification-proof-p proof)
              (let ((id (cdr (plist-get record :key))))
                (codex--app-server-forget-verification record)
                (codex--app-server-send-response
                 id `((action . "accept") (content . ,proof)))
                (codex--app-server-insert-status "Identity verification completed"))
            (codex--app-server-verification-failed record))))
    (error (codex--app-server-verification-failed record))))

(defun codex--app-server-verification-proof-p (proof)
  "Return non-nil if PROOF contains exactly the two nonempty proof strings."
  (and (proper-list-p proof) (= (length proof) 2)
       (seq-every-p (lambda (entry)
                      (and (consp entry)
                           (memq (car entry) '(credentialId signature))
                           (stringp (cdr entry))
                           (not (string-empty-p (cdr entry)))))
                    proof)
       (assq 'credentialId proof) (assq 'signature proof)))

(defun codex--app-server-verification-failed (record)
  "Cancel RECORD and report failure without rendering response or error data."
  (codex--app-server-cancel-verification record t)
  (codex--app-server-insert-status "Identity verification failed or unavailable"))

(defun codex--app-server-forget-verification (record)
  "Invalidate RECORD and remove its timer, callback and private parameters."
  (setf (plist-get record :finished) t)
  (when (and (hash-table-p codex--app-server-verifications)
             (eq record (gethash (plist-get record :key)
                                codex--app-server-verifications)))
    (remhash (plist-get record :key) codex--app-server-verifications))
  (when (timerp (plist-get record :timer))
    (cancel-timer (plist-get record :timer)))
  (when (and (plist-get record :native-id)
             (hash-table-p (plist-get record :callbacks)))
    (remhash (plist-get record :native-id) (plist-get record :callbacks)))
  (setf (plist-get record :timer) nil
        (plist-get record :params) nil
        (plist-get record :callbacks) nil))

(defun codex--app-server-cancel-verification (record &optional respond)
  "Cancel RECORD's native operation and, when RESPOND is non-nil, elicitation."
  (unless (plist-get record :finished)
    (codex--app-server-forget-verification record)
    (when (and (eq (plist-get record :process) codex--app-server-process)
               (process-live-p codex--app-server-process))
      (when-let* ((id (plist-get record :native-id)))
        (condition-case nil
            (codex--app-server-send-request
             "userVerification/cancel" `((requestId . ,id))
             (lambda (_result _error) nil))
          (error (message "Could not cancel identity verification"))))
      (when respond
        (condition-case nil
            (codex--app-server-send-response
             (cdr (plist-get record :key)) '((action . "cancel")))
          (error (message "Could not send identity verification cancellation")))))
    t))

(defun codex--app-server-dismiss-verifications (&optional respond)
  "Cancel pending native verifications, optionally RESPOND to elicitations."
  (when (hash-table-p codex--app-server-verifications)
    (let ((records (hash-table-values codex--app-server-verifications)))
      (dolist (record records)
        (codex--app-server-cancel-verification record respond))
      (and records t))))

(defun codex--app-server-resolve-verification (params)
  "Invalidate the already resolved elicitation identified by PARAMS."
  (when (hash-table-p codex--app-server-verifications)
    (when-let* ((record (gethash (cons (alist-get 'threadId params)
                                      (alist-get 'requestId params))
                                codex--app-server-verifications)))
      (codex--app-server-cancel-verification record))))

(defun codex--app-server-resolve-verification-turn (params)
  "Invalidate pending native verifications for the completed turn in PARAMS."
  (when (hash-table-p codex--app-server-verifications)
    (let ((thread (or (alist-get 'threadId params) codex--app-server-thread-id))
          (turn (alist-get 'id (alist-get 'turn params))))
      (dolist (record (hash-table-values codex--app-server-verifications))
        (when (and turn (equal turn (plist-get record :turn))
                   (equal thread (car (plist-get record :key))))
          (codex--app-server-cancel-verification record))))))

(defun codex--app-server-answer-server-request (buffer message)
  "Answer app-server MESSAGE in BUFFER."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((spec (codex--app-server-approval-spec message)))
        (if spec
            (codex--app-server-send-response
             (alist-get 'id message)
             (codex--app-server-read-approval spec))
          (codex--app-server-send-error
           (alist-get 'id message)
           -32601
           (format "Unsupported app-server request: %s"
                   (alist-get 'method message))))))))

(defun codex--app-server-approval-spec (message)
  "Return an approval prompt and decision map for server MESSAGE, or nil."
  (let ((method (alist-get 'method message nil nil #'equal))
        (params (alist-get 'params message)))
    (pcase method
      ((or "item/commandExecution/requestApproval" "execCommandApproval")
       (list :prompt (codex--app-server-command-approval-prompt params)
             :choices (codex--app-server-command-approval-choices params method)))
      ((or "item/fileChange/requestApproval" "applyPatchApproval")
       (list :prompt (codex--app-server-file-approval-prompt params)
             :choices (codex--app-server-file-approval-choices method)))
      ("mcpServer/elicitation/request"
       (list :ask (lambda () (codex--app-server-answer-elicitation params))))
      ("item/tool/requestUserInput"
       (list :ask (lambda () (codex--app-server-answer-user-input params))))
      ("item/permissions/requestApproval"
       (list :ask (lambda () (codex--app-server-grant-permissions params))))
      (_ nil))))

(defconst codex--app-server-permission-choices
  '((?y "Yes, grant these permissions for this turn" turn nil)
    (?r "Yes, grant for this turn with strict auto review" turn t)
    (?a "Yes, grant these permissions for this session" session nil)
    (?d "No, continue without permissions" nil nil))
  "Permission-grant choices, worded and keyed as the CLI words and keys them.
Each entry is (CHAR LABEL SCOPE STRICT-AUTO-REVIEW); a nil SCOPE denies.
Captured from the CLI's own prompt.")

(defun codex--app-server-grant-permissions (params)
  "Ask whether to grant the permissions requested in PARAMS.
Codex sends this when it wants access the sandbox denies it.  The reply is
not a decision but a granted profile: you return the subset you allow, so
denying means returning an empty profile.  Granting echoes back exactly
what was asked for, since narrowing it silently would leave the agent
believing it had access it does not have.

Captured CLI prompt:

  Would you like to grant these permissions?
  Environment: local
  Reason: Create the requested file with the exact text DONE.
  Permission rule: write `/private/tmp/codex-gt/perm-tui2.txt`
  1. Yes, grant these permissions for this turn (y)
  2. Yes, grant for this turn with strict auto review (r)
  3. Yes, grant these permissions for this session (a)
  4. No, continue without permissions (d)"
  (let* ((chosen (read-multiple-choice
                  (codex--app-server-permission-prompt params)
                  (mapcar (lambda (c) (list (nth 0 c) (nth 1 c)))
                          codex--app-server-permission-choices)))
         (entry (assq (car chosen) codex--app-server-permission-choices))
         (scope (nth 2 entry))
         (strict (nth 3 entry)))
    (append
     `((permissions . ,(if scope (alist-get 'permissions params) '())))
     (when scope `((scope . ,(symbol-name scope))))
     (when strict '((strictAutoReview . t))))))

(defun codex--app-server-permission-prompt (params)
  "Return the prompt describing the permissions requested in PARAMS."
  (let ((reason (alist-get 'reason params))
        (environment (alist-get 'environmentId params))
        (rules (codex--app-server-permission-rules
                (alist-get 'permissions params))))
    (concat "Grant these permissions?"
            (when environment (format " [%s]" environment))
            (when reason (format " %s" reason))
            (when rules (format " (%s)" rules)))))

(defun codex--app-server-permission-rules (permissions)
  "Return a human-readable summary of the requested PERMISSIONS, or nil."
  (let* ((filesystem (alist-get 'fileSystem permissions))
         (network (alist-get 'network permissions))
         (entries (append (alist-get 'entries filesystem) nil))
         (rules (mapcar #'codex--app-server-permission-entry-rule entries)))
    (when (eq (alist-get 'enabled network) t)
      (setq rules (append rules '("network access"))))
    (when rules (string-join (delq nil rules) ", "))))

(defun codex--app-server-permission-entry-rule (entry)
  "Return \"ACCESS PATH\" for a filesystem permission ENTRY."
  (when-let* ((access (alist-get 'access entry))
              (path (alist-get 'path (alist-get 'path entry))))
    (format "%s %s" access path)))

(defun codex--app-server-queue-question (message)
  "Queue tool question MESSAGE without nesting another active minibuffer."
  (unless (member (codex--app-server-question-turn message)
                  codex--app-server-question-canceled-turns)
    (setq codex--app-server-question-queue
          (nconc codex--app-server-question-queue (list message)))
    (codex--app-server-schedule-question)))

(defun codex--app-server-question-turn (message)
  "Return MESSAGE's thread and turn identifiers."
  (let ((params (alist-get 'params message)))
    (cons (alist-get 'threadId params) (alist-get 'turnId params))))

(defun codex--app-server-schedule-question ()
  "Schedule the next queued tool question when none is already active."
  (when (and codex--app-server-question-queue
             (not codex--app-server-question-active)
             (not (timerp codex--app-server-question-queue-timer)))
    (setq codex--app-server-question-queue-timer
          (run-at-time 0.1 nil #'codex--app-server-show-next-question
                       (current-buffer)))))

(defun codex--app-server-show-next-question (buffer)
  "Show the next queued question in BUFFER once the minibuffer is free."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (setq codex--app-server-question-queue-timer nil)
      (if (active-minibuffer-window)
          (codex--app-server-schedule-question)
        (when-let* ((message (pop codex--app-server-question-queue)))
          (codex--app-server-run-question message))))))

(defun codex--app-server-run-question (message)
  "Read answers for MESSAGE, handling interruption and timed dismissal."
  (let* ((buffer (current-buffer))
         (params (alist-get 'params message))
         (context (list :message message :started (float-time) :snoozed nil
                        :status nil :tag (make-symbol "codex-question")))
         (codex--app-server-question-context context)
         (timer nil))
    (setq codex--app-server-question-active context)
    (unwind-protect
        (condition-case err
            (let ((result
                   (catch (plist-get context :tag)
                     (setq timer
                           (run-at-time 1 1 #'codex--app-server-question-tick
                                        buffer context))
                     (codex--app-server-answer-user-input params))))
              (pcase (plist-get context :status)
                ('interrupted (codex--app-server-interrupt-question message))
                ((or 'nil 'timeout)
                 (when (eq (plist-get context :status) 'timeout)
                   (setq result `((answers . ,(make-hash-table :test 'equal)))))
                 (codex--app-server-send-response (alist-get 'id message) result)
                 (setf (plist-get context :status) 'answered)
                 (codex--app-server-render-question-result params result))))
          (quit
           (unless (plist-get context :status)
             (codex--app-server-interrupt-question message)))
          (error
           (when (buffer-live-p buffer)
             (with-current-buffer buffer
               (codex--app-server-insert-status
                (format "Codex question failed: %s" (error-message-string err)))
               (when (and (not (plist-get context :status))
                          (process-live-p codex--app-server-process))
                 (codex--app-server-interrupt-question message))))))
      (when (timerp timer) (cancel-timer timer))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (setq codex--app-server-question-active nil)
          (codex--app-server-schedule-question))))))

(defun codex--app-server-question-tick (buffer context)
  "Update CONTEXT's timeout or dismiss its resolved prompt from BUFFER."
  (unless (buffer-live-p buffer)
    (setf (plist-get context :status) 'disconnected))
  (when (or (plist-get context :status)
            (and (buffer-live-p buffer)
                 (eq (buffer-local-value 'codex--app-server-question-active buffer)
                     context)))
    (let* ((params (alist-get 'params (plist-get context :message)))
           (elapsed (- (float-time) (plist-get context :started)))
           (nonblocking (and (assq 'isBlocking params)
                             (null (alist-get 'isBlocking params))))
           (window (active-minibuffer-window)))
      (when (and nonblocking (not (plist-get context :snoozed))
                 (not (plist-get context :status)) (>= elapsed 120))
        (setf (plist-get context :status) 'timeout))
      (when (and window
                 (local-variable-p 'codex--app-server-question-context
                                   (window-buffer window))
                 (eq (buffer-local-value 'codex--app-server-question-context
                                         (window-buffer window)) context))
        (if (plist-get context :status)
            (throw (plist-get context :tag) nil)
          (when (and nonblocking (not (plist-get context :snoozed))
                     (>= elapsed 60))
            (minibuffer-message
             "Auto-resolves in %ds; any key keeps this question open"
             (ceiling (- 120 elapsed)))))))))

(defun codex--app-server-render-question-result (params result)
  "Render PARAMS's question summary and RESULT, masking secret answers."
  (let* ((questions (append (alist-get 'questions params) nil))
         (answers (alist-get 'answers result))
         (answered (seq-count
                    (lambda (question)
                      (> (length (alist-get 'answers
                                            (gethash (alist-get 'id question)
                                                     answers))) 0))
                    questions)))
    (codex--app-server-insert-message
     codex--app-server-bullet
     (concat (format "Questions %d/%d answered" answered (length questions))
             (mapconcat
              (lambda (question)
                (codex--app-server-question-result-text
                 question (alist-get 'answers
                                     (gethash (alist-get 'id question) answers))))
              questions "")))))

(defun codex--app-server-question-result-text (question answers)
  "Return QUESTION's summary text for its ANSWERS vector."
  (concat "\n  • " (alist-get 'question question)
          (cond
           ((zerop (length answers)) " (unanswered)")
           ((eq (alist-get 'isSecret question) t) "\n    answer: ••••••")
           (t (mapconcat
               (lambda (answer)
                 (if (string-prefix-p "user_note: " answer)
                     (concat (if (alist-get 'options question)
                                 "\n    note: " "\n    answer: ")
                             (substring answer 11))
                   (concat "\n    answer: " answer)))
               (append answers nil) "")))))

(defun codex--app-server-interrupt-question (message)
  "Interrupt MESSAGE's own turn, discarding its other queued questions."
  (let ((turn (codex--app-server-question-turn message)))
    (setq codex--app-server-question-canceled-turns
          (seq-take (cons turn (delete turn codex--app-server-question-canceled-turns))
                    32))
    (setq codex--app-server-question-queue
          (seq-remove (lambda (queued)
                        (equal turn (codex--app-server-question-turn queued)))
                      codex--app-server-question-queue))
    (codex--app-server-send-request
     "turn/interrupt" `((threadId . ,(car turn)) (turnId . ,(cdr turn)))
     (lambda (_result error)
       (when error
         (codex--app-server-insert-status
          (format "Codex question interrupt failed: %S" error)))))))

(defun codex--app-server-resolve-question (params)
  "Dismiss the question whose request identity is carried by PARAMS."
  (let ((matches
         (lambda (message)
           (and (equal (alist-get 'requestId params) (alist-get 'id message))
                (equal (alist-get 'threadId params)
                       (alist-get 'threadId (alist-get 'params message)))))))
    (setq codex--app-server-question-queue
          (seq-remove matches codex--app-server-question-queue))
    (when (and codex--app-server-question-active
               (funcall matches
                        (plist-get codex--app-server-question-active :message)))
      (setf (plist-get codex--app-server-question-active :status) 'resolved))))

(defun codex--app-server-resolve-question-turn (params)
  "Dismiss tool questions belonging to the completed turn in PARAMS."
  (let* ((turn-id (alist-get 'id (alist-get 'turn params)))
         (thread-id (or (alist-get 'threadId params) codex--app-server-thread-id))
         (matches (lambda (message)
                    (equal (codex--app-server-question-turn message)
                           (cons thread-id turn-id)))))
    (setq codex--app-server-question-queue
          (seq-remove matches codex--app-server-question-queue))
    (when (and codex--app-server-question-active
               (funcall matches
                        (plist-get codex--app-server-question-active :message)))
      (setf (plist-get codex--app-server-question-active :status) 'resolved))))

(defun codex--app-server-dismiss-questions ()
  "Dismiss pending tool questions when their session disconnects or closes."
  (setq codex--app-server-question-queue nil)
  (when (timerp codex--app-server-question-queue-timer)
    (cancel-timer codex--app-server-question-queue-timer))
  (setq codex--app-server-question-queue-timer nil)
  (when codex--app-server-question-active
    (setf (plist-get codex--app-server-question-active :status) 'disconnected)))

(defun codex--app-server-answer-user-input (params)
  "Ask PARAMS's tool questions, confirming any unanswered entries."
  (let ((answers (make-hash-table :test 'equal))
        (pending (append (alist-get 'questions params) nil)))
    (while pending
      (dolist (question pending)
        (let ((answer (codex--app-server-user-input-answer question)))
          (puthash (car answer) (cdr answer) answers)))
      (setq pending
            (seq-filter
             (lambda (question)
               (zerop (length (alist-get 'answers
                                        (gethash (alist-get 'id question) answers)))))
             pending))
      (when (and pending
                 (equal (codex--app-server-read-question
                         (lambda ()
                           (completing-read
                            (format "Leave %d question(s) unanswered? " (length pending))
                            '("Revisit unanswered" "Submit unanswered")
                            nil t nil nil "Revisit unanswered")))
                        "Submit unanswered"))
        (setq pending nil)))
    `((answers . ,answers))))

(defun codex--app-server-user-input-answer (question)
  "Ask QUESTION and return its answers entry, keyed by its exact id."
  (let* ((id (alist-get 'id question))
         (prompt (codex--app-server-user-input-prompt question))
         (options (append (alist-get 'options question) nil))
         (codex--app-server-question-notes nil)
         (answer
          (cond
           ((eq (alist-get 'isSecret question) t)
            (codex--app-server-read-question
             (lambda () (read-passwd prompt))))
           (options (codex--app-server-read-question-choice prompt options
                     (eq (alist-get 'isOther question) t)))
           (t (codex--app-server-read-question
               (lambda () (read-string prompt))))))
         (selected (and options (not (eq (alist-get 'isSecret question) t))))
         (notes (if selected codex--app-server-question-notes answer))
         (entries (and selected (list answer))))
    (when (and notes (not (string-blank-p notes)))
      (setq entries (append entries (list (concat "user_note: "
                                                 (string-trim notes))))))
    (cons id `((answers . ,(vconcat entries))))))

(defun codex--app-server-read-question-choice (prompt options other)
  "Read PROMPT's OPTIONS, allowing OTHER with optional explanatory notes."
  (let* ((choices (mapcar (lambda (option) (alist-get 'label option)) options))
         (descriptions
          (mapconcat (lambda (option)
                       (format "  %s: %s" (alist-get 'label option)
                               (alist-get 'description option)))
                     options "\n")))
    (when other
      (setq choices (append choices '("None of the above"))))
    (let* ((minibuffer-local-completion-map
            (copy-keymap minibuffer-local-completion-map))
           (minibuffer-local-must-match-map
            (copy-keymap minibuffer-local-must-match-map))
           (answer
            (progn
              (define-key minibuffer-local-completion-map (kbd "C-c C-n")
                          #'codex--app-server-question-add-notes)
              (define-key minibuffer-local-must-match-map (kbd "C-c C-n")
                          #'codex--app-server-question-add-notes)
              (codex--app-server-read-question
               (lambda ()
                 (completing-read
                  (concat prompt "\n" descriptions
                          "\nChoice (C-c C-n notes; C-g interrupt): ")
                  choices nil t nil nil (car choices)))))))
      (when (and (equal answer "None of the above")
                 (null codex--app-server-question-notes))
        (codex--app-server-question-add-notes))
      answer)))

(defun codex--app-server-question-add-notes ()
  "Add optional notes to the tool question currently being answered."
  (interactive)
  (let ((enable-recursive-minibuffers t))
    (setq codex--app-server-question-notes
          (codex--app-server-read-question
           (lambda ()
             (read-string "Notes (optional): "
                          codex--app-server-question-notes))))))

(defun codex--app-server-read-question (reader)
  "Call READER with request-owned minibuffer interaction tracking."
  (let ((context codex--app-server-question-context))
    (minibuffer-with-setup-hook
        (lambda ()
          (setq-local codex--app-server-question-context context)
          (when context
            (use-local-map (copy-keymap (current-local-map)))
            (local-set-key (kbd "C-g") #'codex--app-server-question-quit))
          (add-hook 'pre-command-hook #'codex--app-server-question-interacted
                    nil t))
      (funcall reader))))

(defun codex--app-server-question-quit ()
  "Interrupt the entire tool request, including a nested notes prompt."
  (interactive)
  (if codex--app-server-question-context
      (progn
        (setf (plist-get codex--app-server-question-context :status) 'interrupted)
        (throw (plist-get codex--app-server-question-context :tag) nil))
    (keyboard-quit)))

(defun codex--app-server-question-interacted ()
  "Permanently snooze the active tool question when its user interacts."
  (when codex--app-server-question-context
    (setf (plist-get codex--app-server-question-context :snoozed) t)))

(defun codex--app-server-user-input-prompt (question)
  "Return the minibuffer prompt for QUESTION, showing its header."
  (let ((header (alist-get 'header question))
        (text (alist-get 'question question)))
    (if (and header (not (string-empty-p header)))
        (format "%s: %s " header text)
      (format "%s " text))))

(defun codex--app-server-answer-elicitation (params)
  "Read an MCP elicitation described by PARAMS and return its reply.
Quit or unsupported input cancels the request instead of leaving it pending."
  (condition-case err
      (let ((mode (alist-get 'mode params))
            (schema (alist-get 'requestedSchema params)))
        (unless (member mode '(nil "form"))
          (user-error "MCP elicitation mode %s is not supported" mode))
        (if (or (null schema)
                (and (equal (alist-get 'type schema) "object")
                     (assq 'properties schema)
                     (null (alist-get 'properties schema))))
            (codex--app-server-read-approval
             (list :prompt (or (alist-get 'message params) "MCP server request")
                   :choices (codex--app-server-elicitation-choices params)
                   :responder #'codex--app-server-elicitation-response))
          (codex--app-server-read-elicitation-form params schema)))
    (quit '((action . "cancel")))
    (error
     (codex--app-server-insert-status
      (format "MCP request canceled: %s" (error-message-string err)))
     '((action . "cancel")))))

(defun codex--app-server-elicitation-choices (&optional params)
  "Return MCP choices, including persistence advertised by PARAMS."
  (let* ((meta (alist-get '_meta params))
         (persist (alist-get 'persist meta))
         (modes (if (stringp persist) (list persist) (append persist nil)))
         (tool-p (equal (alist-get 'codex_approval_kind meta) "mcp_tool_call")))
    (append
     '((?a "Allow" "Allow this request and continue" "accept"))
     (when (member "session" modes)
       '((?s "Allow for this session" "Remember for this session" "session")))
     (when (member "always" modes)
       '((?w "Always allow" "Remember for future requests" "always")))
     (unless tool-p
       '((?d "Deny" "Decline this request and continue" "decline")))
     '((?c "Cancel" "Cancel this request" "cancel")))))

(defun codex--app-server-elicitation-response (value)
  "Return the elicitation reply body for choice VALUE."
  (if (member value '("session" "always"))
      `((action . "accept") (_meta . ((persist . ,value))))
    `((action . ,value))))

(defun codex--app-server-read-elicitation-form (params schema)
  "Read the form in SCHEMA for elicitation PARAMS."
  (unless (and (equal (alist-get 'type schema) "object")
               (consp (alist-get 'properties schema)))
    (user-error "Unsupported MCP form schema"))
  (let ((fields (alist-get 'properties schema))
        (required (alist-get 'required schema))
        (content (make-hash-table :test #'equal)))
    (dolist (name required)
      (unless (and (stringp name) (assq (intern name) fields))
        (user-error "MCP form requires an unknown field: %s" name)))
    (dolist (field fields)
      (codex--app-server-elicitation-field-kind (cdr field)))
    (dolist (field fields)
      (let* ((name (symbol-name (car field)))
             (property (cdr field))
             (needed (member name required))
             (prompt (format "%s\n%s%s: "
                             (or (alist-get 'message params) "MCP server request")
                             (concat (or (alist-get 'title property) name)
                                     (when-let* ((description
                                                  (alist-get 'description property)))
                                       (concat " — " description)))
                             (if needed " (required)" " (optional)"))))
        (when (or needed
                  (eq (car (read-multiple-choice
                            prompt '((?a "Answer") (?s "Skip")))) ?a))
          (puthash name
                   (codex--app-server-read-elicitation-field prompt property)
                   content))))
    `((action . "accept") (content . ,content))))

(defun codex--app-server-elicitation-field-kind (property)
  "Validate PROPERTY and return its supported form field kind."
  (let ((type (alist-get 'type property)))
    (cond
     ((and (equal type "string")
           (or (assq 'enum property) (assq 'oneOf property)))
      (unless (codex--app-server-elicitation-enum-options property)
        (user-error "MCP enum has no choices"))
      'enum)
     ((equal type "string") 'string)
     ((equal type "boolean") 'boolean)
     (t (user-error "Unsupported MCP form field type: %s" type)))))

(defun codex--app-server-read-elicitation-field (prompt property)
  "Read one typed PROPERTY value using PROMPT."
  (pcase (codex--app-server-elicitation-field-kind property)
    ('string
     (let ((value ""))
       (while (string-empty-p value)
         (setq value
               (string-trim
                (read-string prompt nil nil (alist-get 'default property)))))
       value))
    ('boolean
     (let* ((default (if (and (assq 'default property)
                              (not (alist-get 'default property)))
                         "False" "True"))
            (value (completing-read prompt '("True" "False") nil t nil nil default)))
       (if (equal value "True") t :json-false)))
    ('enum
     (let* ((options (codex--app-server-elicitation-enum-options property))
            (default (or (car (rassoc (alist-get 'default property) options))
                         (caar options)))
            (choice (completing-read prompt options nil t nil nil default)))
       (cdr (assoc choice options))))))

(defun codex--app-server-elicitation-enum-options (property)
  "Return display labels paired with wire values for enum PROPERTY."
  (let ((values (alist-get 'enum property))
        (titles (alist-get 'enumNames property))
        (entries (alist-get 'oneOf property))
        (index 0)
        options)
    (dolist (entry (or entries values))
      (let* ((value (if entries (alist-get 'const entry) entry))
             (label (if entries (alist-get 'title entry)
                      (or (nth index titles) value))))
        (unless (and (stringp value) (stringp label))
          (user-error "Unsupported MCP enum choice"))
        (let ((base label)
              (suffix (1+ index)))
          (while (assoc label options)
            (setq label (format "%s [%d]" base suffix)
                  suffix (1+ suffix))))
        (push (cons label value) options)
        (setq index (1+ index))))
    (nreverse options)))

(defun codex--app-server-command-approval-prompt (params)
  "Return an approval prompt string for command request PARAMS."
  (format "Run command: %s"
          (codex--app-server-strip-shell-wrapper
           (or (alist-get 'command params) "(unknown)"))))

(defun codex--app-server-file-approval-prompt (params)
  "Return an approval prompt string for file-change request PARAMS."
  (let ((reason (alist-get 'reason params)))
    (if reason (format "Apply file changes (%s)" reason) "Apply file changes")))

(defun codex--app-server-command-approval-choices (params method)
  "Return command-approval choices for PARAMS, honoring `availableDecisions'.
Each choice is (CHAR NAME HELP VALUE); VALUE is the decision sent back.
Falls back to a fixed set for the legacy METHOD when no decisions are
advertised."
  (let ((available (append (alist-get 'availableDecisions params) nil)))
    (if available
        (delq nil (mapcar #'codex--app-server-decision-choice available))
      (codex--app-server-file-approval-choices method))))

(defun codex--app-server-decision-choice (decision)
  "Map an advertised DECISION to a (CHAR NAME HELP VALUE) approval choice.
DECISION is a string like \"accept\" or \"cancel\", or an amendment
object such as the \"don't ask again\" execpolicy amendment."
  (cond
   ((equal decision "accept") (list ?y "yes" "Yes, proceed" "accept"))
   ((equal decision "cancel")
    (list ?n "no" "No, and tell Codex what to do differently" "cancel"))
   ((and (consp decision) (assq 'acceptWithExecpolicyAmendment decision))
    (list ?p "prefix" "Yes, and don't ask again for this command" decision))
   ((stringp decision) (list (aref decision 0) decision decision decision))
   (t nil)))

(defun codex--app-server-file-approval-choices (method)
  "Return the fixed file-change approval choices for METHOD."
  (if (equal method "applyPatchApproval")
      '((?y "yes" "apply once" "approved")
        (?a "always" "apply for the rest of the session" "approved_for_session")
        (?n "no" "decline" "denied")
        (?c "cancel" "cancel the turn" "abort"))
    '((?y "yes" "apply once" "accept")
      (?a "always" "apply for the rest of the session" "acceptForSession")
      (?n "no" "decline" "decline")
      (?c "cancel" "cancel the turn" "cancel"))))

(defun codex--app-server-read-approval (spec)
  "Prompt with SPEC and return the chosen app-server approval response.
Most requests answer with a `decision' field.  SPEC may carry a
`:responder' function instead, for requests whose reply has a different
shape, such as an elicitation's `action'."
  (if-let* ((ask (plist-get spec :ask)))
      (funcall ask)
    (let* ((choices (plist-get spec :choices))
           (chosen (read-multiple-choice
                    (plist-get spec :prompt)
                    (mapcar (lambda (c) (list (nth 0 c) (nth 1 c) (nth 2 c)))
                            choices)))
           (value (nth 3 (assq (car chosen) choices))))
      (if-let* ((responder (plist-get spec :responder)))
          (funcall responder value)
        `((decision . ,value))))))

(defun codex--app-server-send-initialize ()
  "Send the app-server initialize request."
  (codex--app-server-send-request
   "initialize"
   '((clientInfo
      (name . "codex.el")
      (title . "codex.el")
      (version . "0.3.0"))
     (capabilities
      (experimentalApi . t)
      (requestAttestation . :json-false)))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Codex app-server initialize failed: %S" error))
       (setq codex--app-server-user-agent (alist-get 'userAgent result))
       (codex--app-server-read-rate-limits-before-startup)))))

(defun codex--app-server-read-rate-limits-before-startup ()
  "Read account rate limits before rendering the initial idle composer."
  (codex--app-server-send-request
   "account/rateLimits/read" nil
   (lambda (result _error)
     (when result
       (codex--app-server-rate-limits-updated result))
     (codex--app-server-after-initialize))))

(defun codex--app-server-after-initialize ()
  "Continue app-server startup after initialize-time setup."
  (pcase codex--app-server-startup-action
    ('edit-prompt (codex--app-server-begin-edit-branch))
    ('resume (codex--app-server-begin-resume "thread/resume"))
    ('resume-session
     (codex--app-server-begin-resume-session-id
      codex--app-server-startup-session-id))
    ('fork-session
     (codex--app-server-begin-resume-session-id
      codex--app-server-startup-session-id "thread/fork"))
    ('fork (codex--app-server-begin-resume "thread/fork"))
    (_ (codex--app-server-send-thread-start))))

(defun codex-app-server-edit-previous-prompt ()
  "Open a source-preserving branch with a previous prompt ready to edit.
The original conversation and its draft remain untouched.  No prompt is sent."
  (interactive)
  (codex--app-server-check-edit-source)
  (when codex--app-server-edit-selection
    (user-error "A previous-prompt selection is already loading"))
  (let ((token (list codex--app-server-thread-id)))
    (setq codex--app-server-edit-selection token)
    (codex--app-server-collect-edit-turns token nil nil)))

(defun codex--app-server-check-edit-source ()
  "Reject a source buffer that cannot safely prepare a prompt-edit branch."
  (unless (and codex--app-server-thread-id
               (eq codex--app-server-direct-input-p t))
    (user-error "Prompt editing requires a directly editable conversation"))
  (unless codex--app-server-launch-origin
    (user-error "Reopen this conversation before editing a previous prompt"))
  (when (or codex--app-server-history-loading-p
            codex--app-server-turn-active-p
            codex--app-server-turn-start-pending-p
            codex--app-server-mode-change-pending-p
            codex--app-server-queued-turn-inputs)
    (user-error "Wait for pending conversation work before editing a prompt")))

(defun codex--app-server-collect-edit-turns (token cursor turns)
  "Collect canonical TURNS for selection TOKEN, continuing at CURSOR."
  (condition-case err
      (codex--app-server-send-request
       "thread/turns/list"
       `((threadId . ,(car token)) (limit . 100)
         (sortDirection . "asc") (itemsView . "full")
         ,@(when cursor `((cursor . ,cursor))))
       (lambda (result error)
         (when (eq token codex--app-server-edit-selection)
           (cond
            ((not (equal (car token) codex--app-server-thread-id))
             (setq codex--app-server-edit-selection nil))
            (error
             (setq codex--app-server-edit-selection nil)
             (codex--app-server-insert-status
              (format "Cannot load previous prompts: %S" error)))
            (t
             (let ((all (append turns (alist-get 'data result))))
               (if-let* ((next (alist-get 'nextCursor result)))
                   (codex--app-server-collect-edit-turns token next all)
                 (run-at-time 0 nil #'codex--app-server-finish-edit-selection
                              (current-buffer) token all))))))))
    (error
     (setq codex--app-server-edit-selection nil)
     (signal (car err) (cdr err)))))

(defun codex--app-server-finish-edit-selection (buffer token turns)
  "Choose from TURNS for TOKEN in BUFFER, outside the process filter."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (eq token codex--app-server-edit-selection)
        (unwind-protect
            (when (equal (car token) codex--app-server-thread-id)
              (codex--app-server-choose-edit-prompt (car token) turns))
          (when (buffer-live-p buffer)
            (with-current-buffer buffer
              (when (eq token codex--app-server-edit-selection)
                (setq codex--app-server-edit-selection nil)))))))))

(defun codex--app-server-choose-edit-prompt (thread-id turns)
  "Choose a prompt from canonical TURNS belonging to THREAD-ID."
  (condition-case err
      (let* ((choices (codex--app-server-edit-candidates turns))
             (source (current-buffer)))
        (codex--app-server-check-edit-source)
        (unless choices (user-error "No completed prompts are available to edit"))
        (let* ((choice (completing-read "Edit previous prompt: " choices nil t))
               (selected (cdr (assoc choice choices))))
          (unless selected (user-error "No prompt selected"))
          (unless (and (buffer-live-p source)
                       (equal thread-id codex--app-server-thread-id))
            (user-error "The source conversation changed during selection"))
          (codex--app-server-check-edit-source)
          (codex--app-server-check-edit-permissions
           codex--app-server-effective-permissions)
          (codex--app-server-launch-edit-branch
           (list :thread-id thread-id
                 :permissions (copy-tree codex--app-server-effective-permissions)
                 :before-turn-id (plist-get selected :before-turn-id)
                 :submission (codex--app-server-edit-submission
                              (plist-get selected :content))
                 :model codex--app-server-current-model-id
                 :effort codex--app-server-current-reasoning-effort))))
    (quit nil)
    (error (codex--app-server-insert-status (error-message-string err)))))

(defun codex--app-server-edit-candidates (turns)
  "Return uniquely identified initial prompt candidates from canonical TURNS."
  (let ((index 0) review candidates)
    (dolist (turn turns)
      (let (seen-user)
        (dolist (item (alist-get 'items turn))
          (pcase (alist-get 'type item)
            ("enteredReviewMode" (setq review t))
            ("exitedReviewMode" (setq review nil))
            ("userMessage"
             (unless (or seen-user review
                         (equal (alist-get 'status turn) "inProgress"))
               (let ((text (codex--app-server-content-text
                            (alist-get 'content item)))
                     (id (alist-get 'id turn)))
                 (when (and (stringp id) (not (string-blank-p text)))
                   (push (cons (format "%d. %s  [%s]" (1+ index)
                                       (truncate-string-to-width
                                        (replace-regexp-in-string "[\n\r]+" " " text) 70)
                                       id)
                               (list :before-turn-id (and (> index 0) id)
                                     :content (alist-get 'content item)))
                         candidates))))
             (setq seen-user t)))))
      (setq index (1+ index)))
    (nreverse candidates)))

(defun codex--app-server-edit-submission (content)
  "Convert canonical CONTENT to a lossless supported editable submission."
  (let (text images mentions)
    (dolist (part content)
      (pcase (alist-get 'type part)
        ("text"
         (when (or text
                   (not (seq-empty-p (alist-get 'text_elements part)))
                   (not (seq-empty-p (alist-get 'textElements part))))
           (user-error "This prompt has text elements that cannot be restored"))
         (setq text (alist-get 'text part)))
        ("localImage"
         (let ((path (alist-get 'path part)))
           (unless (and (stringp path) (file-name-absolute-p path)
                        (file-readable-p path))
             (user-error "An image from this prompt is no longer available"))
           (push path images)))
        ("mention"
         (let ((name (alist-get 'name part)) (path (alist-get 'path part)))
           (unless (and (stringp name) (stringp path))
             (user-error "This prompt has an invalid mention"))
           (push (cons name path) mentions)))
        (_ (user-error "Cannot restore prompt input type: %s"
                       (alist-get 'type part)))))
    (unless (and (stringp text) (not (string-blank-p text)))
      (user-error "This prompt has no editable text"))
    (list :text text :images (nreverse images) :mentions (nreverse mentions))))

(defun codex--app-server-launch-edit-branch (edit)
  "Launch a fresh buffer preparing prompt EDIT with this source's origin."
  (let* ((origin codex--app-server-launch-origin)
         (dir codex--buffer-directory)
         (name (generate-new-buffer-name
                (codex--buffer-name-for-directory dir "edit")))
         (codex-program (plist-get origin :program))
         (codex-app-server-listen-url (plist-get origin :listen))
         (process-environment (copy-sequence (plist-get origin :environment)))
         (exec-path (copy-sequence (plist-get origin :exec-path)))
         (codex-process-environment-functions nil)
         (codex-default-images nil)
         (codex--app-server-pending-startup-action 'edit-prompt)
         (codex--app-server-pending-edit edit))
    (unless origin (user-error "The source launch context is unavailable"))
    (codex--launch-session dir 'app-server name "edit"
                           (copy-tree (plist-get origin :switches)) t)))

(defun codex--app-server-begin-edit-branch ()
  "Start the branch described by this buffer's pending edit specification."
  (let* ((edit codex--app-server-startup-edit)
         (boundary (plist-get edit :before-turn-id))
         (method (if boundary "thread/fork" "thread/start")))
    (setq codex--app-server-history-loading-p t)
    (condition-case err
        (codex--app-server-send-request
         method (codex--app-server-edit-start-params edit)
         (lambda (result error)
           (if error
               (codex--app-server-insert-status
                (format "Cannot prepare prompt-edit branch: %S" error))
             (codex--app-server-thread-started result t)
             (codex--app-server-prepare-edit-history edit))))
      (error (codex--app-server-insert-status (error-message-string err))))))

(defun codex--app-server-edit-start-params (edit)
  "Return a boundary fork or fresh-thread request for EDIT."
  (let* ((settings (plist-get edit :permissions))
         (profile (alist-get 'id (alist-get 'activePermissionProfile settings)))
         (boundary (plist-get edit :before-turn-id)))
    (codex--app-server-check-edit-permissions settings)
    (append
     (if boundary
         `((threadId . ,(plist-get edit :thread-id))
           (beforeTurnId . ,boundary) (excludeTurns . t)
           (deferGoalContinuation . t))
       `((cwd . ,codex--buffer-directory)
         (model . ,(plist-get edit :model))
         (config . ,(when (plist-get edit :effort)
                      `((model_reasoning_effort . ,(plist-get edit :effort)))))))
     `((approvalPolicy . ,(alist-get 'approvalPolicy settings))
       (approvalsReviewer . ,(alist-get 'approvalsReviewer settings))
       ,@(when profile `((permissions . ,profile)))))))

(defun codex--app-server-check-edit-permissions (settings)
  "Require authoritative permission SETTINGS before preparing an edit branch."
  (unless (and (assq 'approvalPolicy settings)
               (assq 'approvalsReviewer settings)
               (alist-get 'sandboxPolicy settings))
    (user-error "Source permission settings are unavailable; reopen this conversation")))

(defun codex--app-server-prepare-edit-history (edit)
  "Apply EDIT's custom sandbox when needed before hydrating the branch."
  (let* ((settings (plist-get edit :permissions))
         (thread-id codex--app-server-thread-id))
    (if (alist-get 'id (alist-get 'activePermissionProfile settings))
        (codex--app-server-load-edit-history edit)
      (codex--app-server-send-request
       "thread/settings/update"
       `((threadId . ,thread-id)
         (sandboxPolicy . ,(alist-get 'sandboxPolicy settings))
         (approvalPolicy . ,(alist-get 'approvalPolicy settings))
         (approvalsReviewer . ,(alist-get 'approvalsReviewer settings)))
       (lambda (_result error)
         (when (equal thread-id codex--app-server-thread-id)
           (if error
               (codex--app-server-insert-status
                (format "Cannot preserve source permissions; branch input blocked: %S" error))
             (codex--app-server-load-edit-history edit))))))))

(defun codex--app-server-load-edit-history (edit)
  "Load retained turns for EDIT, or prepare its fresh thread immediately."
  (if (plist-get edit :before-turn-id)
      (codex--app-server-load-history-page
       codex--app-server-thread-id nil #'codex--app-server-finish-edit-branch)
    (codex--app-server-finish-edit-branch t)))

(defun codex--app-server-finish-edit-branch (success)
  "Restore the unsent edited prompt after history hydration SUCCESS."
  (when success
    (let ((submission (plist-get codex--app-server-startup-edit :submission)))
      (setq codex--app-server-startup-edit nil
            codex--app-server-startup-submissions nil
            codex--app-server-deferred-resume-prompt nil)
      (codex--app-server-finish-history)
      (codex--app-server-restore-submission submission)
      (setq codex--app-server-edit-literal-p t))))

(defun codex--app-server-begin-resume (method)
  "List threads and resume or fork one via METHOD."
  (codex--app-server-send-request
   "thread/list"
   `((cwd . ,codex--buffer-directory)
     (limit . 30)
     (sortKey . "updated_at")
     (sortDirection . "desc"))
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Codex thread list failed: %S" error))
       (codex--app-server-prompt-resume method (alist-get 'data result))))))

(defun codex--app-server-prompt-resume (method threads)
  "Prompt to pick one of THREADS and resume or fork it via METHOD."
  (if (null threads)
      (codex--app-server-insert-status "No previous Codex threads found")
    (let* ((choices (mapcar (lambda (thread)
                              (cons (codex--app-server-thread-label thread) thread))
                            (append threads nil)))
           (selection (completing-read "Codex thread: " choices nil t))
           (thread (cdr (assoc selection choices))))
      (when thread
        (codex--app-server-send-resume method thread)))))

(defun codex--app-server-thread-label (thread)
  "Return a completion label for THREAD."
  (let ((preview (alist-get 'preview thread))
        (id (alist-get 'id thread)))
    (format "%s  [%s]"
            (if (and preview (not (string-empty-p preview)))
                (truncate-string-to-width preview 70)
              "(no preview)")
            (or id "?"))))

(defun codex--app-server-send-resume (method thread)
  "Resume or fork THREAD via METHOD and render its history.
The request carries the buffer's current settings, as `thread/start'
does, so the resumed or forked thread does not fall back to the stored
or default sandbox and approval policy."
  (setq codex--app-server-history-loading-p t)
  (codex--app-server-send-request
   method
   `((path . ,(alist-get 'path thread))
     (threadId . ,(alist-get 'id thread))
     (excludeTurns . t)
     ,@(codex--app-server-thread-settings-params))
   (lambda (result error)
     (if error
         (progn
           (setq codex--app-server-history-loading-p nil)
           (codex--app-server-insert-status
            (format "Codex resume failed: %S" error)))
       (codex--app-server-thread-started result t)
       (if (codex--app-server-render-transcript-history
            codex--session-transcript-file)
           (codex--app-server-finish-history)
         (codex--app-server-load-history-page
          codex--app-server-thread-id nil))))))

(defun codex--app-server-load-history-page (thread-id cursor &optional completion)
  "Render a full history page for THREAD-ID at CURSOR, then continue.
Call COMPLETION with success or failure when provided.  Otherwise enable
input after the final page or a visible loading error."
  (codex--app-server-send-request
   "thread/turns/list"
   `((threadId . ,thread-id)
     (limit . 100)
     (sortDirection . "asc")
     (itemsView . "full")
     ,@(when cursor `((cursor . ,cursor))))
   (lambda (result error)
     (when (equal thread-id codex--app-server-thread-id)
       (if error
           (progn
             (codex--app-server-insert-status
              (format "Codex history incomplete: %S" error))
             (if completion (funcall completion nil)
               (codex--app-server-finish-history)))
         (codex--app-server-render-history (alist-get 'data result))
         (if-let* ((next (alist-get 'nextCursor result)))
             (codex--app-server-load-history-page thread-id next completion)
           (if completion (funcall completion t)
             (codex--app-server-finish-history))))))))

(defun codex--app-server-finish-history ()
  "Finish loading history and enable this thread's permitted input controls."
  (setq codex--app-server-history-loading-p nil)
  (codex--app-server-setup-thread-input))

(defun codex--app-server-begin-resume-session-id (session-id &optional method)
  "Resume SESSION-ID in the current app-server buffer.
METHOD defaults to `thread/resume'; pass `thread/fork' to fork
SESSION-ID into a new thread instead of continuing it."
  (let ((file (codex--find-session-transcript session-id)))
    (if (not file)
        (codex--app-server-insert-status
         (format "No Codex transcript found for session %s" session-id))
      (codex--app-server-send-resume
       (or method "thread/resume")
       `((id . ,session-id)
         (path . ,file))))))

(defun codex--app-server-send-thread-start ()
  "Send the app-server thread/start request."
  (codex--app-server-send-request
   "thread/start"
   (codex--app-server-thread-settings-params)
   (lambda (result error)
     (if error
         (codex--app-server-insert-status
          (format "Codex thread startup failed: %S" error))
       (codex--app-server-thread-started result)))))

(defun codex--app-server-thread-settings-params ()
  "Return the current buffer's settings as thread request params.
They are the fields `thread/start', `thread/resume' and `thread/fork'
share.  A nil value is sent as JSON null, which leaves that setting to
the server: its configured default for a new thread, the stored value
for a resumed or forked one."
  `((cwd . ,codex--buffer-directory)
    (model . ,codex-model)
    (approvalPolicy . ,(codex--app-server-approval-policy))
    (sandbox . ,(codex--app-server-sandbox-mode))
    (config . ,(codex--app-server-config))
    ,@(pcase codex-app-server-fast-mode
        ('on '((serviceTier . "fast")))
        ('off '((serviceTier . "default"))))))

(defun codex--app-server-approval-policy ()
  "Return the app-server approval policy for the current settings."
  (cond
   (codex-full-auto "never")
   (codex-approval-policy (symbol-name codex-approval-policy))
   (t nil)))

(defun codex--app-server-sandbox-mode ()
  "Return the app-server sandbox mode for the current settings."
  (cond
   (codex-full-auto "danger-full-access")
   (codex-sandbox-mode (symbol-name codex-sandbox-mode))
   (t nil)))

(defun codex--app-server-config ()
  "Return app-server config overrides for the current settings."
  (when codex-reasoning-effort
    `((model_reasoning_effort . ,codex-reasoning-effort))))

(defun codex--app-server-submit-command (command &optional submission)
  "Submit COMMAND to the current app-server thread.
Slash commands are dispatched locally, a leading \"!\" runs a shell
command, and everything else is sent to the model as a turn.
When SUBMISSION is non-nil, it owns COMMAND's already-captured
attachments."
  (codex--app-server-ensure-direct-input)
  (when (and (null submission) codex--app-server-edit-literal-p)
    (setq submission (codex--app-server-take-submission command)))
  (codex--run-command-submitted-hook)
  (let ((trimmed (string-trim-left command)))
    (cond
     ((and (not (plist-get submission :literal))
           (string-prefix-p "/" trimmed))
      (when submission
        (codex--app-server-restore-submission-attachments submission))
      (codex--app-server-dispatch-slash (string-trim command)))
     ((and (not (plist-get submission :literal))
           (string-prefix-p "!" trimmed))
      (when submission
        (codex--app-server-restore-submission-attachments submission))
      (codex--app-server-run-shell-command
       (string-trim (substring trimmed 1))))
     (t
      (let ((submission (or submission
                            (codex--app-server-take-submission command))))
        (codex--app-server-record-input command)
        (codex--app-server-render-prompt command)
        (if codex--app-server-thread-id
            (codex--app-server-send-turn-input submission)
          (push submission codex--app-server-startup-submissions)))))))

(defun codex--app-server-render-prompt (text)
  "Render submitted TEXT with the terminal's blank rows above and below."
  (codex--app-server-ensure-section-break)
  (let ((start (codex--app-server-output-point))
        (inhibit-read-only t))
    (codex--app-server-insert "\n")
    (codex--app-server-insert codex--app-server-user-prefix 'bold)
    (codex--app-server-append-message text)
    (codex--app-server-insert "\n\n\n")
    (add-face-text-property start (1- (codex--app-server-output-point))
                            'codex-app-server-user-face t)))

(defun codex--app-server-record-input (command)
  "Record COMMAND in this buffer's input history."
  (unless (string-empty-p (string-trim command))
    (setq codex--app-server-input-history
          (cons command (delete command codex--app-server-input-history))))
  (setq codex--app-server-input-history-index nil))

(defun codex--app-server-run-shell-command (command)
  "Run COMMAND as a shell command in the current thread.
Its output arrives as a command-execution item like the CLI's \"!\"."
  (cond
   ((string-empty-p command) (message "Empty shell command"))
   (codex--app-server-thread-id
    (codex--app-server-send-request
     "thread/shellCommand"
     `((threadId . ,codex--app-server-thread-id) (command . ,command))
     (lambda (_result error)
       (when error
         (codex--app-server-insert-status
          (format "Shell command failed: %S" error))))))
   (t (message "No active Codex thread"))))

(defun codex--app-server-send-turn-input (submission)
  "Send captured SUBMISSION to the app-server as a turn input."
  (cond
   (codex--app-server-mode-change-pending-p
    (user-error "Waiting for Codex mode selection"))
   (codex--app-server-history-loading-p
    (user-error "Waiting for Codex history to finish loading"))
   ((not (eq codex--app-server-direct-input-p t))
    (codex--app-server-ensure-direct-input))
   (codex--app-server-pending-reasoning-steps
      (setq codex--app-server-reasoning-waiting-submissions
            (append codex--app-server-reasoning-waiting-submissions
                    (list submission))))
   (codex--app-server-turn-start-pending-p
    (codex--app-server-enqueue-submission submission))
   (codex--app-server-turn-active-p
    (codex--app-server-send-turn-steer submission))
   (t
    (codex--app-server-send-turn-start submission))))

(defun codex--app-server-ensure-direct-input ()
  "Signal a user error unless the current thread accepts direct input."
  (when codex--app-server-mode-change-pending-p
    (user-error "Waiting for Codex mode selection"))
  (when codex--app-server-history-loading-p
    (user-error "Waiting for Codex history to finish loading"))
  (pcase codex--app-server-direct-input-p
    ('t t)
    ('unknown
     (user-error "Waiting for the resumed thread input capability"))
    (_
     (user-error
      "This sub-agent is controlled by its parent. Direct input is disabled"))))

(defun codex--app-server-enqueue-submission (submission &optional front)
  "Queue SUBMISSION for a later turn.
When FRONT is non-nil, preserve it ahead of already queued submissions."
  (setq codex--app-server-queued-turn-inputs
        (if front
            (cons submission codex--app-server-queued-turn-inputs)
          (append codex--app-server-queued-turn-inputs (list submission))))
  (codex--app-server-render-queue))

(defun codex--app-server-send-turn-start (submission)
  "Send captured SUBMISSION as a new app-server turn."
  (codex--app-server-clear-prediction)
  (setq codex--app-server-turn-start-pending-p t)
  (condition-case err
      (codex--app-server-send-request
       "turn/start"
       `((threadId . ,codex--app-server-thread-id)
         (input . ,(codex--app-server-user-input-vector submission))
         (cwd . ,codex--buffer-directory)
         ,@(unless (assq 'approvalPolicy codex--app-server-effective-permissions)
             `((approvalPolicy . ,(codex--app-server-approval-policy))))
         (effort . ,codex-reasoning-effort)
         ,@(when codex--app-server-collaboration-mode
             `((collaborationMode
                . ,(codex--app-server-collaboration-settings
                    codex--app-server-collaboration-mode
                    codex--app-server-current-model-id
                    codex-reasoning-effort)))))
       (lambda (result error)
         (setq codex--app-server-turn-start-pending-p nil)
         (if error
             (progn
               (codex--app-server-restore-submission submission)
               (codex--app-server-insert-status
                (format "Codex turn failed to start: %S" error)))
           (codex--app-server-accept-submission submission)
           (codex--app-server-turn-started
            `((threadId . ,codex--app-server-thread-id)
              (turn . ,(alist-get 'turn result)))))))
    (error
     (setq codex--app-server-turn-start-pending-p nil)
     (codex--app-server-restore-submission submission)
     (signal (car err) (cdr err)))))

(defun codex--app-server-send-turn-steer (submission)
  "Send captured SUBMISSION as app-server same-turn steering."
  (condition-case err
      (codex--app-server-send-request
       "turn/steer"
       `((threadId . ,codex--app-server-thread-id)
         (input . ,(codex--app-server-user-input-vector submission))
         (expectedTurnId . ,codex--app-server-current-turn-id))
       (lambda (_result error)
         (if error
             (progn
               (codex--app-server-enqueue-submission submission t)
               (codex--app-server-insert-status
                (format "Codex turn steering failed: %S" error)))
           (codex--app-server-accept-submission submission))))
    (error
     (codex--app-server-enqueue-submission submission t)
     (signal (car err) (cdr err)))))

(defun codex--app-server-user-input-vector (submission-or-text)
  "Return the app-server input vector for SUBMISSION-OR-TEXT.
When given a string for compatibility, take and clear the current
pending attachments before building the vector.  Normal send paths pass
an already captured submission plist and do not consume buffer state."
  (let* ((submission
          (if (stringp submission-or-text)
              (codex--app-server-take-submission submission-or-text)
            submission-or-text))
         (text (plist-get submission :text))
         (images (mapcar (lambda (path)
                          `((type . "localImage") (path . ,path)))
                        (plist-get submission :images)))
        (mentions (mapcar (lambda (mention)
                            `((type . "mention")
                              (name . ,(car mention))
                              (path . ,(cdr mention))))
                          (plist-get submission :mentions))))
    (apply #'vector
           (append images mentions
                   (list `((type . "text")
                           (text . ,text)
                           (text_elements . [])))))))

(defun codex--app-server-take-submission (text)
  "Take TEXT and pending attachments as one submission plist.
The result has `:text', `:images', `:mentions', and `:owned-images'
keys.  Taking a submission clears the buffer's pending images and
mentions; `:owned-images' identifies clipboard files whose lifetime
must follow server acceptance and turn completion.  A restored edited
prompt also carries `:literal', consumed here for every submission path."
  (let ((submission
         (list :text text
               :images codex--app-server-pending-images
               :mentions codex--app-server-pending-mentions
               :owned-images
               (seq-filter
                (lambda (path)
                  (member path codex--app-server-owned-image-files))
                codex--app-server-pending-images))))
    (when codex--app-server-edit-literal-p
      (setq submission (plist-put submission :literal t)))
    (setq codex--app-server-pending-images nil
          codex--app-server-pending-mentions nil
          codex--app-server-edit-literal-p nil)
    submission))

(defun codex--app-server-restore-submission (submission)
  "Restore failed or edited SUBMISSION to the composer."
  (let ((newer-text (codex--app-server-input-text)))
    (when (or (not (string-empty-p (string-trim newer-text)))
              codex--app-server-pending-images
              codex--app-server-pending-mentions)
      (codex--app-server-enqueue-submission
       (codex--app-server-take-submission newer-text))))
  (codex--app-server-restore-submission-attachments submission)
  (setq codex--app-server-edit-literal-p (plist-get submission :literal))
  (codex--app-server-replace-input (plist-get submission :text)))

(defun codex--app-server-restore-submission-attachments (submission)
  "Restore only the attachments captured in SUBMISSION."
  (setq codex--app-server-pending-images
        (append (plist-get submission :images)
                codex--app-server-pending-images)
        codex--app-server-pending-mentions
        (append (plist-get submission :mentions)
                codex--app-server-pending-mentions)))

(defun codex--app-server-accept-submission (submission)
  "Keep SUBMISSION's owned images alive until its turn has finished.
A successful `turn/start' or `turn/steer' response only means that the
server queued the input.  The worker reads local-image paths later."
  (setq codex--app-server-active-owned-image-files
        (delete-dups
         (append codex--app-server-active-owned-image-files
                 (plist-get submission :owned-images)))))

(defun codex-app-server-attach-image (path)
  "Attach image at PATH to the next app-server turn input."
  (interactive "fAttach image: ")
  (setq codex--app-server-pending-images
        (append codex--app-server-pending-images
                (list (expand-file-name path))))
  (message "Image attached for next Codex turn: %s" path))

(defun codex-app-server-paste-image ()
  "Attach a clipboard image and insert its composer placeholder.
Like the Codex CLI, this inserts an `[Image #N]' token into the composer
at point and attaches the image to the next turn's input."
  (interactive)
  (let ((file (codex--app-server-clipboard-image-file)))
    (if file
        (progn (setq codex--app-server-pending-images
                     (append codex--app-server-pending-images (list file))
                     codex--app-server-owned-image-files
                     (append codex--app-server-owned-image-files (list file)))
               (insert (format "[Image #%d]"
                               (codex--app-server-next-image-number))))
      (user-error "No image found on the clipboard"))))

(defun codex--app-server-next-image-number ()
  "Return the next `[Image #N]' number for the current composer.
Numbering restarts at 1 for each message, matching the Codex CLI, by
counting the placeholders already present in the input region."
  (let ((text (codex--app-server-input-text)) (highest 0) (pos 0))
    (while (string-match "\\[Image #\\([0-9]+\\)\\]" text pos)
      (setq highest (max highest (string-to-number (match-string 1 text)))
            pos (match-end 0)))
    (1+ highest)))

(defun codex--app-server-clipboard-image-file ()
  "Save a clipboard image to a temporary PNG file and return its path, or nil."
  (when-let* ((data (codex--app-server-clipboard-image-data)))
    (let ((file (make-temp-file "codex-clipboard-" nil ".png"))
          (coding-system-for-write 'binary))
      (with-temp-file file
        (set-buffer-multibyte nil)
        (insert data))
      file)))

(defun codex--app-server-cleanup-owned-image-files ()
  "Delete every clipboard image temp file owned by this buffer."
  (codex--app-server-delete-owned-image-files
   codex--app-server-owned-image-files))

(defun codex--app-server-cleanup-active-image-files ()
  "Delete owned image files whose accepted turn has ended."
  (codex--app-server-delete-owned-image-files
   codex--app-server-active-owned-image-files))

(defun codex--app-server-delete-owned-image-files (files)
  "Delete owned image FILES, retaining failed deletions for a later retry."
  (dolist (file (copy-sequence files))
    (when (member file codex--app-server-owned-image-files)
      (when (or (not (file-exists-p file))
                (condition-case nil
                    (progn (delete-file file) t)
                  (error nil)))
        (setq codex--app-server-owned-image-files
              (delete file codex--app-server-owned-image-files)
              codex--app-server-active-owned-image-files
              (delete file codex--app-server-active-owned-image-files))))))

(defun codex--app-server-clipboard-image-data ()
  "Return raw PNG bytes from the clipboard, or nil."
  (or (ignore-errors (gui-get-selection 'CLIPBOARD 'image/png))
      (codex--app-server-clipboard-image-via-program)))

(defun codex--app-server-clipboard-image-via-program ()
  "Return clipboard PNG bytes via an external program, or nil."
  (cond
   ((and (eq system-type 'darwin) (executable-find "pngpaste"))
    (let ((tmp (make-temp-file "codex-pngpaste-" nil ".png")))
      (unwind-protect
          (when (and (zerop (call-process "pngpaste" nil nil nil tmp))
                     (> (file-attribute-size (file-attributes tmp)) 0))
            (with-temp-buffer
              (set-buffer-multibyte nil)
              (insert-file-contents-literally tmp)
              (buffer-string)))
        (ignore-errors (delete-file tmp)))))
   ((and (eq system-type 'gnu/linux) (executable-find "wl-paste"))
    (with-temp-buffer
      (set-buffer-multibyte nil)
      (when (zerop (call-process "wl-paste" nil t nil "--type" "image/png"))
        (buffer-string))))))

(defun codex-app-server-insert-file-reference ()
  "Insert an @-file reference, completing over project files."
  (interactive)
  (insert "@")
  (when-let* ((file (condition-case nil
                        (codex--app-server-read-project-file)
                      (quit nil))))
    (insert file)))

(defun codex--app-server-read-project-file ()
  "Read a project file path relative to the session directory."
  (when-let* ((files (codex--app-server-project-files)))
    (completing-read "File: " files nil t)))

(defun codex--app-server-project-files ()
  "Return project file paths under the session directory.
Lists tracked and untracked files while honoring ignore rules, matching
the set the CLI offers.  Plain `git ls-files' omitted untracked files, so
a file the CLI finds could not be @-mentioned here: its `fuzzyFileSearch'
returns untracked files, verified against a freshly created one."
  (let ((dir (or codex--buffer-directory default-directory)))
    (when (and dir (file-directory-p dir))
      (let ((default-directory dir))
        (split-string
         (shell-command-to-string
          (concat "git ls-files --cached --others --exclude-standard 2>/dev/null"
                  " || find . -type f -not -path './.*' 2>/dev/null"))
         "\n" t)))))

(defun codex-app-server-previous-input ()
  "Replace the input region with the previous prompt from history."
  (interactive)
  (let ((count (length codex--app-server-input-history)))
    (if (zerop count)
        (message "No Codex input history")
      (setq codex--app-server-input-history-index
            (min (1- count) (1+ (or codex--app-server-input-history-index -1))))
      (codex--app-server-replace-input
       (nth codex--app-server-input-history-index
            codex--app-server-input-history)))))

(defun codex-app-server-next-input ()
  "Replace the input region with the next prompt from history."
  (interactive)
  (let ((index codex--app-server-input-history-index))
    (cond
     ((null index) (message "Not navigating Codex input history"))
     ((<= index 0)
      (setq codex--app-server-input-history-index nil)
      (codex--app-server-replace-input ""))
     (t (setq codex--app-server-input-history-index (1- index))
        (codex--app-server-replace-input
         (nth codex--app-server-input-history-index
              codex--app-server-input-history))))))

(defun codex--app-server-conditional-binding (command predicate)
  "Return a key binding that runs COMMAND only while PREDICATE returns non-nil.
Otherwise the lookup falls through to the next active keymap, so the key keeps
whatever meaning it has outside the composer."
  `(menu-item "" ,command
              :filter ,(lambda (binding) (and (funcall predicate) binding))))

(defun codex--app-server-on-first-composer-line-p ()
  "Return non-nil when moving up from point would leave the composer."
  (and (codex--app-server-point-in-composer-p)
       (save-excursion
         (if line-move-visual (codex--app-server-row-start) (forward-line 0))
         (<= (point) codex--app-server-input-marker))))

(defun codex--app-server-on-last-composer-line-p ()
  "Return non-nil when moving down from point would leave the composer."
  (and (codex--app-server-point-in-composer-p)
       (save-excursion
         (if line-move-visual
             (let ((pos (point)))
               (goto-char (point-max))
               (codex--app-server-row-start)
               (>= pos (point)))
           (end-of-line)
           (eobp)))))

(defun codex--app-server-row-start ()
  "Move to the start of the visual row, excluding the footer at point."
  (let* ((footer codex--app-server-footer)
         (text (and (eobp) (overlayp footer) (overlay-get footer 'after-string))))
    (unwind-protect
        (progn
          (when text (overlay-put footer 'after-string nil))
          (vertical-motion 0))
      (when text (overlay-put footer 'after-string text)))))

(defun codex--app-server-point-in-composer-p ()
  "Return non-nil when point is in this buffer's editable input region."
  (and (codex--app-server-input-active-p)
       (>= (point) codex--app-server-input-marker)))

(defun codex-app-server-kill-to-input-line-start ()
  "Kill from point back to the start of input on the current line.
On the composer's first line that is the end of the prompt.  Do nothing, and
leave the kill ring alone, when point is already there."
  (interactive)
  (let ((start (max (pos-bol) codex--app-server-input-marker)))
    (when (< start (point))
      (kill-region start (point)))))

(defun codex-app-server-search-input-history ()
  "Insert a prompt chosen from the input history by completion."
  (interactive)
  (if codex--app-server-input-history
      (codex--app-server-replace-input
       (completing-read "Input history: "
                        codex--app-server-input-history nil t))
    (message "No Codex input history")))

(defun codex--app-server-replace-input (text)
  "Replace the input region contents with TEXT."
  (codex--app-server-clear-input)
  (goto-char codex--app-server-input-marker)
  (when (and text (not (string-empty-p text)))
    (insert text)))

(defun codex-app-server-open-editor ()
  "Compose a Codex prompt in a separate buffer; C-c C-c sends it."
  (interactive)
  (let ((target (current-buffer))
        (initial (codex--app-server-input-text)))
    (codex--app-server-clear-input)
    (let ((buffer (get-buffer-create "*codex-compose*")))
      (with-current-buffer buffer
        (text-mode)
        (erase-buffer)
        (when initial (insert initial))
        (setq-local codex--app-server-compose-target target)
        (local-set-key (kbd "C-c C-c") #'codex-app-server-compose-send)
        (local-set-key (kbd "C-c C-k") #'codex-app-server-compose-cancel)
        (setq header-line-format
              "Compose Codex prompt — C-c C-c to send, C-c C-k to cancel"))
      (pop-to-buffer buffer))))

(defun codex-app-server-compose-send ()
  "Send the composed prompt back to its Codex buffer."
  (interactive)
  (let ((text (string-trim (buffer-string)))
        (target codex--app-server-compose-target))
    (kill-buffer (current-buffer))
    (when (and (buffer-live-p target) (not (string-empty-p text)))
      (with-current-buffer target
        (codex--app-server-submit-command text)
        (goto-char (point-max))))))

(defun codex-app-server-compose-cancel ()
  "Discard the compose buffer without sending."
  (interactive)
  (kill-buffer (current-buffer)))

(defun codex--app-server-flush-startup-submissions ()
  "Submit captured submissions queued before app-server thread startup."
  (let ((submissions (nreverse codex--app-server-startup-submissions)))
    (setq codex--app-server-startup-submissions nil)
    (dolist (submission submissions)
      (codex--app-server-send-turn-input submission))))

(defun codex--app-server-interrupt-turn ()
  "Cancel pending identity verifications and interrupt the active turn."
  (let ((canceled (codex--app-server-dismiss-verifications t)))
    (if (and codex--app-server-thread-id codex--app-server-current-turn-id)
      (codex--app-server-send-request
       "turn/interrupt"
       `((threadId . ,codex--app-server-thread-id)
         (turnId . ,codex--app-server-current-turn-id))
       (lambda (_result error)
         (when error
           (codex--app-server-insert-status
            (format "Codex interrupt failed: %S" error)))))
      (unless canceled
        (message "No active Codex turn to interrupt")))))

(defun codex--app-server-send-request (method params callback)
  "Send app-server METHOD with PARAMS and CALLBACK."
  (let ((id (cl-incf codex--app-server-next-request-id)))
    (puthash id callback codex--app-server-pending-requests)
    (condition-case err
        (codex--app-server-send-json
         `((id . ,id) (method . ,method)
           (params . ,(codex--app-server-request-params params))))
      (error
       (remhash id codex--app-server-pending-requests)
       (signal (car err) (cdr err))))
    id))

(defun codex--app-server-request-params (params)
  "Return PARAMS in the shape the server accepts on the wire.
Argument-free methods pass nil, which `json-encode' renders as `null'.
The server deserializes `params' into a required field and rejects null
with -32600 \"Invalid request: missing field `params'\", so send the
empty hash table that renders as the `{}' it expects."
  (or params (make-hash-table :test 'equal)))

(defun codex--app-server-send-response (id result)
  "Send an app-server response for ID with RESULT."
  (codex--app-server-send-json `((id . ,id) (result . ,result))))

(defun codex--app-server-send-error (id code message)
  "Send an app-server error response for ID with CODE and MESSAGE."
  (codex--app-server-send-json
   `((id . ,id) (error (code . ,code) (message . ,message)))))

(defun codex--app-server-send-json (message)
  "Send JSON-RPC MESSAGE to the app-server process."
  (unless (process-live-p codex--app-server-process)
    (error "Codex app-server process is not running"))
  (let ((json-encoding-pretty-print nil))
    (process-send-string codex--app-server-process
                         (concat (json-encode message) "\n"))))

(defun codex--app-server-open-message (prefix)
  "Begin a CLI-style item led by PREFIX, returning the text-start marker.
PREFIX is a short lead such as `codex--app-server-bullet' or
`codex--app-server-user-prefix'.  The returned marker points just after
PREFIX so callers can stream text and later fontify the region."
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert prefix 'codex-app-server-role-face)
  (copy-marker (codex--app-server-output-point)))

(defun codex--app-server-append-message (text &optional face)
  "Append TEXT with optional FACE to the open message item.
Continuation lines are indented under the leading bullet to match the
Codex CLI."
  (let ((start (codex--app-server-output-point)))
    (codex--app-server-insert text face)
    (codex--app-server-set-hanging-indent
     start (codex--app-server-output-point) 2)))

(defun codex--app-server-insert-message (prefix text &optional face)
  "Insert a complete CLI-style item: PREFIX then TEXT with FACE.
Return the marker at the start of TEXT for later fontification."
  (let ((start (codex--app-server-open-message prefix)))
    (codex--app-server-append-message text face)
    start))

(defun codex--app-server-set-hanging-indent (start end columns)
  "Indent continuation lines between START and END by COLUMNS spaces.
Sets `line-prefix' and `wrap-prefix' so soft- and hard-wrapped lines
align under a leading bullet, matching the Codex CLI."
  (let ((inhibit-read-only t)
        (indent (make-string columns ?\s)))
    (put-text-property start end 'wrap-prefix indent)
    (put-text-property start end 'line-prefix indent)))

(defun codex--app-server-insert-status (text)
  "Insert app-server status TEXT."
  (codex--app-server-ensure-section-break)
  (codex--app-server-insert (concat text "\n")
                            'codex-app-server-status-face))

(defun codex--app-server-insert (text &optional face)
  "Insert TEXT with optional FACE into the app-server output region.
Output is inserted before the input prompt and marked read-only."
  (let ((inhibit-read-only t)
        (start (codex--app-server-output-point)))
    (save-excursion
      (goto-char start)
      (insert text)
      (let ((end (point)))
        (when face (put-text-property start end 'face face))
        (add-text-properties start end '(read-only t front-sticky t))))))

(defun codex--app-server-output-point ()
  "Return the position where app-server output should be inserted."
  (if (and (markerp codex--app-server-output-marker)
           (marker-position codex--app-server-output-marker))
      (marker-position codex--app-server-output-marker)
    (point-max)))

(defun codex--app-server-ensure-section-break ()
  "Ensure a blank line separates the next item from earlier output.
The Codex CLI shows one blank line between successive output items."
  (unless (= (codex--app-server-output-point) (point-min))
    (codex--app-server-ensure-trailing-newline)
    (let ((point (codex--app-server-output-point)))
      (unless (and (> point (1+ (point-min)))
                   (eq (char-before (1- point)) ?\n))
        (codex--app-server-insert "\n")))))

(defun codex--app-server-ensure-trailing-newline ()
  "Ensure the app-server output region ends in a newline."
  (let ((point (codex--app-server-output-point)))
    (unless (or (= point (point-min))
                (eq (char-before point) ?\n))
      (codex--app-server-insert "\n"))))

(defun codex--app-server-process-sentinel (process event)
  "Report PROCESS lifecycle EVENT in its app-server buffer."
  (when-let* ((buffer (process-buffer process)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when (and (eq process codex--app-server-process)
                   (not (process-live-p process)))
          (codex--app-server-dismiss-verifications)
          (let ((message (format "Codex app-server %s"
                                 (string-trim event))))
            (setq codex--app-server-running-commands nil
                  codex--app-server-turn-active-p nil
                  codex--app-server-turn-start-pending-p nil
                  codex--app-server-current-turn-id nil
                  codex--app-server-turn-start-time nil
                  codex--app-server-mcp-statuses nil
                  codex--app-server-mcp-start-time nil)
            (codex--app-server-dismiss-questions)
            (codex--app-server-cancel-markdown-render)
            (codex--app-server-stop-status-timer)
            (codex--app-server-remove-status-overlay)
            (codex--app-server-fail-pending-requests message)
            (codex--app-server-cleanup-active-image-files)
            (force-mode-line-update)
            (codex--app-server-insert-status message)
            (when-let* (((string-prefix-p "exited abnormally" event))
                        (stderr (codex--app-server-stderr-text
                                 codex--app-server-stderr-buffer)))
              (codex--app-server-insert-status
               (format "Codex app-server error output:\n%s" stderr))))
          (codex--app-server-kill-stderr-buffer
           codex--app-server-stderr-buffer)
          (setq-local codex--app-server-stderr-buffer nil))))))

(defun codex--app-server-stderr-text (buffer)
  "Return the end of app-server stderr BUFFER, or nil when it is empty.
A failed start usually explains itself only on stderr, which is
discarded with BUFFER, so the text is kept for display first."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((text (string-trim
                   (buffer-substring-no-properties
                    (max (point-min) (- (point-max) 2000)) (point-max)))))
        (unless (string-empty-p text) text)))))

(defun codex--app-server-fail-pending-requests (message)
  "Fail and clear every pending request with error MESSAGE."
  (when (hash-table-p codex--app-server-pending-requests)
    (let (callbacks)
      (maphash (lambda (_id callback) (push callback callbacks))
               codex--app-server-pending-requests)
      (clrhash codex--app-server-pending-requests)
      (dolist (callback callbacks)
        (condition-case err
            (funcall callback nil `((code . -32000) (message . ,message)))
          (error
           (message "Codex app-server exit callback failed: %s"
                    (error-message-string err))))))))


(defun codex--app-server-launch-startup (action &optional instance-name)
  "Launch an app-server Codex session performing ACTION on startup.
When INSTANCE-NAME is non-nil, use it for the new buffer instead of
prompting."
  (let* ((dir (codex--directory))
         (instance-name (or instance-name (codex--session-instance-name dir)))
         (buffer-name (codex--buffer-name-for-directory dir instance-name))
         (codex--app-server-pending-startup-action action))
    (codex--launch-session dir 'app-server buffer-name instance-name
                           (codex--build-backend-switches 'app-server nil) t)))

(defun codex--app-server-launch-startup-with-session-id (action session-id &optional instance-name)
  "Launch an app-server Codex session performing ACTION on SESSION-ID.
ACTION is the pending startup action symbol (`resume-session' or
`fork-session') to run once the app-server initializes.  SESSION-ID is
the session id carried alongside ACTION.  When INSTANCE-NAME is
non-nil, use it for the new buffer instead of prompting."
  (let* ((dir (codex--directory))
         (instance-name (or instance-name (codex--session-instance-name dir)))
         (buffer-name (codex--buffer-name-for-directory dir instance-name))
         (codex--app-server-pending-startup-action action)
         (codex--app-server-pending-startup-session-id session-id))
    (codex--launch-session dir 'app-server buffer-name instance-name
                           (codex--build-backend-switches 'app-server nil) t)))

(defun codex--app-server-launch-resume-session (session-id &optional instance-name)
  "Launch an app-server Codex session resuming SESSION-ID.
When INSTANCE-NAME is non-nil, use it for the new buffer instead of
prompting."
  (codex--app-server-launch-startup-with-session-id
   'resume-session session-id instance-name))

(defun codex--app-server-launch-fork-session (session-id &optional instance-name)
  "Launch an app-server Codex session forking SESSION-ID.
The forked thread starts as a copy of SESSION-ID and diverges from it;
SESSION-ID itself is left untouched.  When INSTANCE-NAME is non-nil, use
it for the new buffer instead of prompting."
  (codex--app-server-launch-startup-with-session-id
   'fork-session session-id instance-name))

(provide 'codex-app-server)

;;; codex-app-server.el ends here
