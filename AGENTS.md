# AGENTS.md

This repository is a prototype Emacs package for integrating
[`fff`](https://github.com/dmtrKovalenko/fff) with Emacs through a long-lived
Rust helper process.

## Version Control

This repository exclusively uses Jujutsu (`jj`) for version control.

- Use `jj status`, `jj diff`, `jj log`, `jj describe`, and other `jj`
  commands for normal repository work.
- Do not use Git commands for day-to-day version-control operations in this
  repo unless the user explicitly asks for a low-level Git recovery or
  interoperability step.

## Current Direction

Keep the first implementation process-isolated:

- Emacs Lisp starts one helper process with `make-process`.
- Emacs and the helper communicate with JSON Lines over stdin/stdout.
- Every project-scoped request includes a `root` field.
- The Rust helper keeps one in-memory `fff-search` project index per root.
- The UI is separate commands, not a replacement for existing
  `project-find-file` or `consult-ripgrep` commands.
- The Elisp package has a small backend-neutral core plus a Consult frontend.
- File search preserves helper ordering and highlights query parts.
- Grep results use Consult-style grouping by file and helper-provided match
  ranges for content highlighting.
- Diagnostics and request logging are part of the prototype surface.

Do not implement native Emacs modules or direct `emacs-ffi` bindings in the
prototype. Document C API/native-module considerations, but keep the first
working version process-isolated.

## Design Priorities

- Optimize for easy-to-read code over clever abstractions.
- Prefer boring, explicit data flow.
- Keep process management, protocol serialization, project indexing, and UI
  code in separate files.
- Add only the abstractions needed by the first commands.
- Make the helper manually debuggable from a shell.
- Keep stdout reserved for protocol messages. Logs must go to stderr.
- Pin upstream `fff-search` versions exactly while the crate API is still
  treated as unstable.

## Target Layout

Use this layout unless the plan is deliberately revised:

- `Cargo.toml`: Rust workspace root.
- `crates/fff-emacs-helper/`: Rust JSONL helper binary.
- `crates/fff-emacs-helper/src/main.rs`: process entry point.
- `crates/fff-emacs-helper/src/protocol.rs`: request and response types.
- `crates/fff-emacs-helper/src/server.rs`: JSONL read/evaluate/write loop.
- `crates/fff-emacs-helper/src/projects.rs`: per-root `fff-search` state.
- `crates/fff-emacs-helper/tests/`: helper integration tests.
- `lisp/fff.el`: backend-neutral Emacs process/protocol/client API.
- `lisp/fff-consult.el`: Consult commands and candidate UI.
- `test/fff-test.el`: Emacs ERT tests for the Elisp client layer.
- `docs/protocol.md`: protocol reference once the schema stabilizes.
- `README.md`: installation, commands, and prototype status.

## Rust Helper Conventions

- Use `serde` and internally tagged enums for protocol messages.
- Treat every request as fallible and return structured errors.
- Keep project roots canonicalized in the helper.
- Lazily create `fff-search` indexes on first use.
- Keep indexes alive for the Emacs session in the prototype.
- Provide a `drop_project` method so Emacs can explicitly release one root.
- Provide a `shutdown` method for clean process exit.
- Prefer synchronous request handling first. Add request cancellation only after
  the basic flow is proven.

## Emacs Lisp Conventions

- Use `lexical-binding: t` in every Elisp file.
- Use `project.el` for root detection.
- Use `json-serialize` and `json-parse-string`.
- Use `make-process` and a process filter for helper IO.
- Maintain a pending-request table keyed by numeric request id.
- Avoid global keybindings in the package itself.
- Expose commands:
  - `fff-find-file`
  - `fff-grep`
  - `fff-grep-symbol-at-point`
  - `fff-diagnostics`
  - `fff-show-log`
  - `fff-stop`
  - `fff-restart`
- Consult integration belongs in `fff-consult.el`; process and protocol code
  belong in `fff.el`.
- Preserve helper result order in Consult with `:sort nil`.
- Keep Consult's async split wrapper enabled for dynamic commands.
- Use `consult--prefix-group` metadata for grouped grep candidates.
- Keep helper candidate data attached to displayed strings so selection lookup
  and `fff-track-selection` continue to work.

## Testing Expectations

Run these before claiming the package is ready:

```bash
cargo test
emacs --batch -Q -L lisp -L test -l test/fff-test.el -f ert-run-tests-batch-and-exit
emacs --batch -Q -L lisp -f batch-byte-compile lisp/fff.el lisp/fff-consult.el
```

When integration tests need real search data, create temporary fixtures inside
the test process. Do not depend on files from the user's machine.

## Future Native Binding Path

The upstream project also ships `libfff_c`. A later package version may replace
or supplement the helper with:

- a custom Emacs dynamic module, or
- `emacs-ffi` bindings over `libfff_c`.

If that path is explored, avoid hard-coded C struct offsets when upstream
accessor functions exist, pin the `libfff_c` release, and keep crash risk
isolated behind a feature flag or separate package entry point.
