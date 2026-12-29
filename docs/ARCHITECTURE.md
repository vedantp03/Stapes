# Stapes architecture

Stapes is a small native Mac app for chatting with AI models that run on your own computer.
It is written in Blood 0.0.25 and talks to a separate engine program, `llama-blood-server`, over HTTP on `127.0.0.1`.

## Packages

| Package | Job | May touch |
|---|---|---|
| `domain` | Shared data types. The contract. | nothing |
| `wire` | Builds HTTP requests and decodes streamed replies. Bytes in, events out. | nothing |
| `library` | Finds GGUF files and says which ones the engine can load. | files (read only) |
| `store` | Saves chats and settings. | files |
| `engine` | Starts, watches and stops the engine. Owns the sockets. | processes, network |
| `view` | Draws the window from `view.State`. | nothing |
| `app` | The reducer and window loop. The only package that joins the others. | everything |

`wire`, `library`, `store`, `engine` and `view` depend on `domain` and never on each other.

## Interfaces

Signatures may gain `needs`, `from` or `move` where the compiler asks for them.
Names, argument order and meaning stay as written here.

### `wire`

```blood
pub struct ChatOptions { pub max_tokens: u64, pub thinking: bool }
pub fn chat_request(port: u16, messages: [domain.ChatMessage], opts: wire.ChatOptions) -> std.bytes.Bytes
pub fn health_request(port: u16) -> std.bytes.Bytes

pub enum Event {
    Status { code: u16 }
    Text { text: str }
    Reasoning { text: str }
    Usage { completion_tokens: u64 }
    Done { reason: str }
    Failed { message: str }
}
pub struct Decoder { .. }
pub fn Decoder.new() -> wire.Decoder
pub fn Decoder.feed(mut d: wire.Decoder, bytes: [u8], mut out: Vec<wire.Event>)
pub fn Decoder.finish(mut d: wire.Decoder, mut out: Vec<wire.Event>)
```

`feed` accepts any split of the byte stream, down to one byte at a time, including splits inside a UTF-8 character, a chunk header or an SSE line.
Text between `<think>` and `</think>` becomes `Reasoning`, but only before the answer begins. After that the tags are ordinary text.
Every stream ends in exactly one `Done` or `Failed`.
`finish` is called when the socket closes.

### `library`

```blood
pub fn default_dirs(home: str) -> Vec<str>
pub fn scan(dirs: [str]) -> Vec<domain.ModelInfo> needs { std.sys.Fs }
```

`scan` never fails: unreadable folders are skipped, and unreadable or unsupported model files are listed with a plain reason.

### `store`

```blood
pub struct Loaded { pub settings: domain.Settings, pub conversations: Vec<domain.Conversation>, pub skipped: u64 }
pub fn load(root: str) -> store.Loaded needs { std.sys.Fs }
pub fn save_settings(root: str, s: domain.Settings) needs { std.sys.Fs } fails { std.sys.IoError }
pub fn save_conversation(root: str, c: domain.Conversation) needs { std.sys.Fs } fails { std.sys.IoError }
pub fn delete_conversation(root: str, id: u64) needs { std.sys.Fs } fails { std.sys.IoError }
```

Writes are atomic: a temporary file, then a rename.
Folders are owner-only, because chats are private.
A damaged file is skipped and counted, never deleted or overwritten.

### `engine`

```blood
pub struct Config { pub program: str, pub model_path: str, pub context_tokens: u64, pub reply_tokens: u64, pub thinking: bool, pub log_path: str }
pub linear struct Engine { .. }
pub fn Engine.start(cfg: engine.Config) -> engine.Engine
pub fn Engine.port(e: engine.Engine) -> u16
pub fn Engine.listening(e: engine.Engine) -> bool            // the engine, not another program, holds the port; ask before the first chat
pub fn Engine.exited(mut e: engine.Engine) -> Option<str>   // reason, once it has stopped by itself
pub fn Engine.stop(move e: engine.Engine)                   // terminate, then reap; never leaves a process behind

pub linear struct Link { .. }                               // one non-blocking socket to 127.0.0.1
pub enum Read { Data, Later, Closed }
pub fn Link.open(port: u16, request: std.bytes.Bytes) -> engine.Link
pub fn Link.raw_fd(l: engine.Link) -> i32                   // for `ui.app.Shell.fd`
pub fn Link.read(mut l: engine.Link, mut into: std.bytes.Bytes) -> engine.Read
pub fn Link.close(move l: engine.Link)
```

### `view`

```blood
pub fn draw(s: view.State, mut v: ui.View<view.Msg>)
```

`view.State` and `view.Msg` live in `pkg/view/state.blood`.

## Engine facts

These come from the `llama.blood` 1.0 server docs.

- Command: `llama-blood-server MODEL.gguf --port N --ctx N --tail N --agents 1 [--no-think]`.
- `GET /health` answers once the model is loaded.
- `POST /v1/chat/completions` with `"stream": true` returns OpenAI-style server-sent events.
- POST needs `Content-Type: application/json` and a `Host` of `127.0.0.1` or `localhost` with the port.
- An error can arrive in the body after streaming has started.
- It loads GGUF files whose architecture is `llama` or `qwen3`, with weights in Q4_0, Q4_1, Q4_K, Q6_K, Q8_0, F16 or BF16.

## Rules

- No analytics and no network calls except to `127.0.0.1`.
- Never delete or change a model file.
- Claims in the README are measured, with the method beside them.
