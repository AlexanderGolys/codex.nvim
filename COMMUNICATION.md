# Codex App-Server Communication Model

This plugin communicates with Codex through `codex app-server`.

The core shape is:

```text
Neovim Lua plugin  <---- newline JSON over stdio ---->  codex app-server  <----> Codex runtime/model/tools
```

Neovim does not talk directly to the model. It talks to app-server. App-server
owns Codex runtime behavior: threads, turns, items, tools, approvals,
persistence, model streaming, filesystem operations, and account/config state.

## Wire Format

The app-server stdio protocol is newline-delimited JSON.

It is not LSP-style `Content-Length` framing.

Every outgoing message is encoded as one JSON object plus `\n`:

```json
{"jsonrpc":"2.0","id":1,"method":"thread/start","params":{"cwd":"/repo"}}
```

The transport writes messages in `lua/codex_ide/transport.lua`:

```lua
local encoded = vim.json.encode(message)
vim.fn.chansend(self.job_id, encoded .. "\n")
```

Incoming stdout is split into lines, decoded as JSON, and then classified by
message shape.

## Message Types

There are four important message shapes.

### 1. Client Request

Neovim asks app-server to do something and expects a response.

Shape:

```json
{
  "jsonrpc": "2.0",
  "id": 7,
  "method": "turn/start",
  "params": {}
}
```

The `id` correlates the later response with this request. The transport stores a
callback in `pending[id]`, sends the message, and resolves or rejects the
callback when app-server responds.

Examples currently sent by the plugin:

- `initialize`
- `thread/start`
- `thread/resume`
- `thread/list`
- `thread/read`
- `turn/start`
- `turn/interrupt`

### 2. Server Response

App-server answers a client request.

Success shape:

```json
{
  "id": 7,
  "result": {
    "turn": {}
  }
}
```

Error shape:

```json
{
  "id": 7,
  "error": {
    "code": -32000,
    "message": "something failed"
  }
}
```

A response has an `id` plus either `result` or `error`.

The response usually confirms that an operation started or returned a snapshot.
For example, `turn/start` returns the created turn, but the assistant answer
does not arrive in that response. The assistant answer arrives later through
streaming notifications.

### 3. Server Notification

App-server tells Neovim that something happened. No response is expected.

Shape:

```json
{
  "method": "item/agentMessage/delta",
  "params": {
    "threadId": "...",
    "turnId": "...",
    "itemId": "...",
    "delta": "hello"
  }
}
```

A notification has a `method` but no `id`.

Important notifications:

- `thread/started`
- `thread/status/changed`
- `thread/tokenUsage/updated`
- `turn/started`
- `turn/completed`
- `turn/diff/updated`
- `item/started`
- `item/completed`
- `item/agentMessage/delta`
- `item/plan/delta`
- `warning`
- `error`

Streaming assistant text arrives as repeated `item/agentMessage/delta`
notifications. The plugin appends each delta to the matching item text and then
refreshes listeners such as the chat UI.

### 4. Server Request

App-server asks Neovim to decide or provide something. Neovim must respond.

Shape:

```json
{
  "id": 12,
  "method": "item/commandExecution/requestApproval",
  "params": {}
}
```

This is how approval and human-input flows work. App-server might ask Neovim to
approve a command, approve a file change, answer an MCP elicitation, or provide
tool input.

Neovim answers with either a result:

```json
{
  "jsonrpc": "2.0",
  "id": 12,
  "result": {
    "decision": "approved"
  }
}
```

or an error:

```json
{
  "jsonrpc": "2.0",
  "id": 12,
  "error": {
    "code": -32603,
    "message": "user cancelled"
  }
}
```

Server requests can be answered immediately or asynchronously. For example, an
approval request should show UI, wait for the user, and then respond using the
original request id.

The transport has an `ASYNC` sentinel for handlers that will respond later.

## Startup Sequence

1. A command such as `:CodexStart`, `:CodexSend`, or `:CodexNew` asks for the
   client.
2. The client starts app-server if needed:

```text
codex app-server --listen stdio://
```

3. The client sends `initialize`:

```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "method": "initialize",
  "params": {
    "clientInfo": {
      "name": "codex_nvim",
      "title": "Codex IDE.nvim",
      "version": "0.1.0"
    },
    "capabilities": {
      "experimentalApi": true
    }
  }
}
```

4. App-server responds with metadata such as `userAgent`, `codexHome`, and
   platform information.
5. The plugin marks the client initialized.
6. The plugin sends the client notification `initialized`.

Before initialization succeeds, the plugin should only send `initialize`.

## Thread, Turn, And Item Model

A `thread` is the conversation container.

A `turn` is one user prompt plus the resulting model and tool activity.

An `item` is a unit inside a turn. Examples:

- `userMessage`
- `agentMessage`
- `plan`
- `reasoning`
- `commandExecution`
- `fileChange`
- `mcpToolCall`
- `dynamicToolCall`
- `webSearch`
- `imageView`
- `imageGeneration`

The plugin keeps local state for:

- current thread id
- current turn id
- thread snapshots
- turn snapshots
- item snapshots
- token usage
- turn diffs
- warnings and errors

This local state is updated from both request responses and notifications.

## Sending A Prompt

When a user runs:

```vim
:CodexSend hello
```

the flow is:

1. The command calls `thread.start_turn("hello")`.
2. If there is no current thread, `start_turn` first sends `thread/start`.
3. The plugin sends `turn/start`:

```json
{
  "method": "turn/start",
  "params": {
    "threadId": "...",
    "input": [
      {
        "type": "text",
        "text": "hello"
      }
    ]
  }
}
```

4. App-server responds with the created turn.
5. App-server emits lifecycle and streaming notifications:
   - `turn/started`
   - `item/started`
   - `item/agentMessage/delta`
   - possibly command, file, tool, or diff events
   - `item/completed`
   - `turn/completed`
6. The plugin updates state.
7. The chat UI refreshes from state.

## When The Plugin Can Send What

Before `initialize` succeeds:

- Send only `initialize`.

After `initialize` succeeds:

- Send general app-server requests:
  - `thread/list`
  - `thread/start`
  - `thread/resume`
  - `model/list`
  - config/account/status methods

After the plugin has a thread id:

- Send thread-specific requests:
  - `thread/read`
  - `thread/resume`
  - `thread/archive`
  - `thread/compact/start`
  - `thread/turns/list`
  - `turn/start`
  - `review/start`

After the plugin has an active turn id:

- Send turn-specific requests:
  - `turn/interrupt`
  - `turn/steer`

When app-server sends a server request:

- The plugin must answer with `result` or `error`.
- Approval and user-input requests should usually be answered asynchronously
  after Neovim UI collects a decision.

## Architectural Rule Of Thumb

Requests are command-shaped:

```text
Do this thing.
```

Notifications are event-shaped:

```text
This thing happened.
```

Server requests are permission/input-shaped:

```text
The runtime needs the editor or human to decide something.
```

Keeping those roles separate is what makes this plugin an IDE client rather than
a terminal wrapper.
