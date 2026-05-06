# fff-emacs

Prototype Emacs package for using [`fff`](https://github.com/dmtrKovalenko/fff)
through a long-lived Rust helper process.

This is intentionally process-isolated: Emacs starts `fff-emacs-helper` with
`make-process`, sends JSON Lines requests over stdin, and reads JSON Lines
responses from stdout. The helper keeps one warm `fff-search` project index per
root for the Emacs session.

## Status

This repository is a working prototype, not a drop-in replacement for existing
Emacs file or grep commands. It provides separate commands:

- `fff-find-file`
- `fff-grep`
- `fff-grep-symbol-at-point`
- `fff-diagnostics`
- `fff-show-log`
- `fff-stop`
- `fff-restart`

The package does not install global keybindings.

## Build

```bash
cargo build
```

The helper binary will be at:

```text
target/debug/fff-emacs-helper
```

## Install

Build or install the helper binary separately, then make sure `fff-emacs-helper`
is on `exec-path`. If the helper lives somewhere else, set `fff-helper-program`
to its absolute path instead. Proper package manager support coming soon.

```elisp
;; straight.el
(straight-use-package
 '(fff :type git
       :host github
       :repo "cbeck527/fff-emacs"
       :files ("lisp/*.el")))

(setq fff-helper-program "fff-emacs-helper")
(require 'fff-consult)

;; elpaca
(elpaca
    (fff :host github
         :repo "cbeck527/fff-emacs"
         :files ("lisp/*.el"))
  (setq fff-helper-program "fff-emacs-helper")
  (require 'fff-consult))


;; Elpaca w/ use-package
(use-package fff-consult
  :ensure (fff :host github
               :repo "cbeck527/fff-emacs"
               :files ("lisp/*.el"))
  :demand t
  :config
  (setq fff-helper-program "fff-emacs-helper"))
```

Then run:

```text
M-x fff-find-file
M-x fff-grep
M-x fff-grep-symbol-at-point
M-x fff-stop
M-x fff-restart
M-x fff-diagnostics
M-x fff-show-log
```

`fff-find-file` searches project files. `fff-grep` searches project contents.
`fff-grep-symbol-at-point` starts grep from the symbol at point.

## Query and UI Behavior

Project prompts include the current project root, for example:

```text
Find file in ~/src/example/:
Grep in ~/src/example/:
```

File search sends the minibuffer text to `fff-search`. Whitespace separates
multi-part fuzzy queries, so `task generate` means both parts must match. The
Consult frontend preserves the helper's result order instead of re-sorting it,
and highlights query parts in file candidates.

Consult's async split wrapper is enabled intentionally. A leading punctuation
separator such as `#` can be used the same way as other Consult async commands:
the text inside the split is sent to the helper, and any trailing filter text is
handled by Consult.

Grep results are grouped by file like `consult-ripgrep`. Each row shows
`line:content`, line numbers use Consult's line-number face, and content
matches use precise ranges returned by the helper.

## Test

```bash
cargo test
emacs --batch -Q -L lisp -L test -l test/fff-test.el -f ert-run-tests-batch-and-exit
emacs --batch -Q -L lisp -f batch-byte-compile lisp/fff.el lisp/fff-consult.el
```

## Troubleshooting

Use `M-x fff-diagnostics` first. It writes helper state to `*fff-log*`,
including:

- configured `fff-helper-program`
- whether Emacs can resolve the helper executable
- whether the helper process is alive
- pending request count

Use `M-x fff-show-log` to inspect the same buffer directly. Helper stderr is
also routed there, while stdout remains reserved for JSONL protocol messages.

For noisy request/response inspection:

```elisp
(setq fff-log-requests t)
```

If `Resolved helper` says `not found`, set `fff-helper-program` to the built
binary:

```elisp
(setq fff-helper-program "/Users/chris/src/fff-emacs/target/debug/fff-emacs-helper")
```

## Architecture

The Elisp side is split into:

- `lisp/fff.el`: process management, JSON serialization, response dispatch, and
  backend-neutral request helpers.
- `lisp/fff-consult.el`: Consult-facing commands and candidate formatting.

The Rust side is split into:

- `crates/fff-emacs-helper/src/protocol.rs`: request and response types.
- `crates/fff-emacs-helper/src/server.rs`: JSONL read/evaluate/write loop.
- `crates/fff-emacs-helper/src/projects.rs`: per-root `fff-search` indexes.

The helper stores frecency and query-history data under:

```text
${XDG_CACHE_HOME:-~/.cache}/fff-emacs/<root-hash>/
```

## Why stdio JSONL

Stdio JSONL is easy to debug manually, keeps Emacs integration boring, and
avoids daemon discovery, sockets, or native crash risk in the first version.
Each message is one line, so both sides can parse incrementally without a custom
framing protocol.

## Protocol

See [docs/protocol.md](docs/protocol.md).

## Future Native Path

The current helper depends on the Rust `fff-search` crate directly. A later
version may explore `libfff_c`, a custom Emacs dynamic module, or `emacs-ffi`
bindings. If that happens, the native path should be pinned, checksum-verified,
isolated behind a feature flag or separate entry point, and should preserve the
same JSONL protocol where possible.
