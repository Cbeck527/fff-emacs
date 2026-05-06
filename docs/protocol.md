# fff Emacs Helper Protocol

The helper speaks newline-delimited JSON over stdin and stdout. Each request and
response is exactly one JSON object followed by one newline.

Stdout is reserved for protocol messages. Logs and diagnostics must go to
stderr so Emacs can parse stdout line-by-line.

## Request Envelope

Every request has an integer `id`, a lower-snake-case `method`, and optional
`params`.

```json
{"id":1,"method":"health"}
```

Project-scoped requests include a `root` field in `params`.

```json
{"id":2,"method":"search_files","params":{"root":"/Users/chris/src/example","query":"init","limit":50,"current_file":null}}
```

## Response Envelope

Successful responses include `ok: true` and `result`.

```json
{"id":1,"ok":true,"result":{"version":"0.1.0"}}
```

Failed responses include `ok: false` and `error`.

```json
{"id":2,"ok":false,"error":{"code":"request_failed","message":"project root does not exist: /missing/root"}}
```

JSON keys are the external compatibility contract. Rust enum and struct names
may change, but existing JSON keys should remain stable unless the protocol
version changes.

## Methods

### `health`

Returns the helper version.

```json
{"id":1,"method":"health"}
```

### `search_files`

Searches indexed project files.

```json
{"id":2,"method":"search_files","params":{"root":"/Users/chris/src/example","query":"main","limit":50,"current_file":null}}
```

Result:

```json
{"id":2,"ok":true,"result":{"items":[{"path":"/Users/chris/src/example/src/main.rs","relative_path":"src/main.rs","file_name":"main.rs","git_status":null,"score":945,"line":null,"column":null}],"total_matched":1,"total_files":42}}
```

### `grep`

Searches file contents. `mode` is `plain_text`, `regex`, or `fuzzy`.

```json
{"id":3,"method":"grep","params":{"root":"/Users/chris/src/example","query":"needle","limit":50,"mode":"plain_text","smart_case":true,"current_file":null}}
```

Result:

```json
{"id":3,"ok":true,"result":{"items":[{"path":"/Users/chris/src/example/src/main.rs","relative_path":"src/main.rs","file_name":"main.rs","git_status":null,"line":2,"column":4,"byte_offset":12,"content":"    println!(\"needle\");","ranges":[{"start":14,"end":20}]}],"total_matched":1,"total_files":42,"next_file_offset":0}}
```

### `track_selection`

Records the selected file for future query-history boosting.

```json
{"id":4,"method":"track_selection","params":{"root":"/Users/chris/src/example","query":"main","path":"/Users/chris/src/example/src/main.rs"}}
```

### `refresh`

Triggers a project rescan and git-status refresh.

```json
{"id":5,"method":"refresh","params":{"root":"/Users/chris/src/example"}}
```

### `drop_project`

Drops the helper-side index for one project root.

```json
{"id":6,"method":"drop_project","params":{"root":"/Users/chris/src/example"}}
```

### `shutdown`

Asks the helper to write a final response and exit cleanly.

```json
{"id":7,"method":"shutdown"}
```
