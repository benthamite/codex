EMACS ?= emacs
# Dependencies sit beside the main checkout.  A linked worktree lives
# elsewhere, so find the main checkout through Git rather than from here.
GIT_COMMON_DIR := $(shell git rev-parse --git-common-dir 2>/dev/null)
MAIN_CHECKOUT := $(if $(GIT_COMMON_DIR),$(patsubst %/,%,$(dir $(abspath $(GIT_COMMON_DIR)))),$(CURDIR))
DEPS_DIR ?= $(dir $(MAIN_CHECKOUT))
LOAD_PATH_EXTRA ?=
LOAD_PATH := -L "$(CURDIR)" \
             -L "$(DEPS_DIR)compat" \
             -L "$(DEPS_DIR)seq" \
             -L "$(DEPS_DIR)inheritenv" \
             -L "$(DEPS_DIR)transient/lisp" \
             -L "$(DEPS_DIR)cond-let" \
             -L "$(DEPS_DIR)llama" \
             -L "$(DEPS_DIR)markdown-mode" \
             $(LOAD_PATH_EXTRA)

.PHONY: test compile clean protocol-coverage

protocol-coverage:
	python3 ground-truth/protocol_coverage.py

test:
	$(EMACS) -Q --batch $(LOAD_PATH) \
	  -l codex.el \
	  -l codex-test.el \
	  -f ert-run-tests-batch-and-exit
	bash codex-hook-wrapper-test.sh
	python3 -m unittest discover -s ground-truth -p '*_test.py'

compile:
	$(EMACS) -Q --batch $(LOAD_PATH) \
	  --eval '(setq byte-compile-error-on-warn t)' \
	  -f batch-byte-compile codex.el codex-math.el codex-math-tex.el codex-app-server.el codex-eat.el codex-vterm.el

clean:
	rm -f *.elc
