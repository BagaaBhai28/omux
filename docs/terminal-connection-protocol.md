# Paired terminal protocol

These operations run over an authenticated connection between a paired client and the Mac. Each message is one UTF-8 JSON object followed by a newline. The examples show one request and its matching response per block, with synthetic IDs and terminal content.

Every request has an `id` UUID and an `operation`. Each response echoes the request `id`. A new request gets a new `id`, including a retry or receipt lookup. The separate `replyID` identifies a logical prompt reply across requests and connections. Terminal `bytes` are base64-encoded exactly as sent to the shell. The examples with `b2sN` carry `ok` followed by a carriage return.

The host omits unused response fields, and clients must tolerate omitted optional fields. On rejection, a response includes an `error` string, which the Swift client reports as `RemoteSessionError.rejected`. If the connection closes before a response arrives, the client reports a transport error. A request timeout closes the Swift client's connection. Either outcome can leave a write unconfirmed, so reconnect and check the receipt for a prompt reply before deciding whether to resend it.

## List terminals

`list` has no operation-specific request fields. A successful response includes a `sessions` array, which can be empty. Pairing scope determines which terminals appear. Each item includes `id`, `workspaceID`, `title`, `directory`, `columns`, `rows`, and `isRunning`. Activity, attention ID, and capability fields are optional. The response can also include `previewPorts`.

```jsonl
{"id":"00000000-0000-4000-8000-000000000001","operation":"list"}
{"id":"00000000-0000-4000-8000-000000000001","sessions":[{"id":"11111111-1111-4111-8111-111111111111","workspaceID":"22222222-2222-4222-8222-222222222222","title":"Demo","directory":"/tmp/demo","columns":80,"rows":24,"isRunning":true,"activity":"blocked","attentionID":"33333333-3333-4333-8333-333333333333"}],"previewPorts":[]}
```

## Read a terminal snapshot

`screen` requires a visible `sessionID`. The optional `includeAppearance` and `includeScrollback` flags default to false when omitted. A successful response includes `screen` with `session`, `sequence`, and `lines`. Depending on the flags, host capabilities, and access policy, it can also include `appearance` and `scrollback`. The following pair illustrates the screen-only format used by older clients.

```jsonl
{"id":"00000000-0000-4000-8000-000000000002","operation":"screen","sessionID":"11111111-1111-4111-8111-111111111111"}
{"id":"00000000-0000-4000-8000-000000000002","screen":{"session":{"id":"11111111-1111-4111-8111-111111111111","workspaceID":"22222222-2222-4222-8222-222222222222","title":"Demo","directory":"/tmp/demo","columns":80,"rows":24,"isRunning":true},"sequence":1,"lines":["Ready."]}}
```

## Send terminal input

`input` requires a writable, running `sessionID` and nonempty `bytes` of up to 64 KiB after decoding. Ordinary input omits `attentionID`. The host validates it against the current attention when supplied and may restrict input for prompts that require review. A successful response contains only the request `id`. It confirms the host handled the input, with command output available through later snapshots. Repeating an `input` request can write the same bytes again.

```jsonl
{"id":"00000000-0000-4000-8000-000000000003","operation":"input","sessionID":"11111111-1111-4111-8111-111111111111","bytes":"b2sN"}
{"id":"00000000-0000-4000-8000-000000000003"}
```

## Reply to a waiting shell

`reply` requires a writable `sessionID`, the `attentionID` of the current waiting-for-input prompt, a client-generated `replyID`, and nonempty `bytes` of up to 64 KiB after decoding. A successful response has `accepted: true`. Reusing the same session, attention, and reply IDs acknowledges a retained receipt without sending the bytes again. A different `replyID` for a prompt that has already been answered is rejected.

```jsonl
{"id":"00000000-0000-4000-8000-000000000004","operation":"reply","sessionID":"11111111-1111-4111-8111-111111111111","attentionID":"33333333-3333-4333-8333-333333333333","replyID":"44444444-4444-4444-8444-444444444444","bytes":"b2sN"}
{"id":"00000000-0000-4000-8000-000000000004","accepted":true}
```

## Check a reply receipt

`receipt` requires the original `sessionID`, `attentionID`, and `replyID`, plus write access to the visible terminal. Omit `bytes`. This operation only looks up the host's in-memory receipt. `accepted: true` confirms a recorded acceptance, and `accepted: false` means the host has no retained receipt for that tuple. A receipt can be lost when the host process restarts. Loss of the connection before the lookup response leaves the result unknown.

```jsonl
{"id":"00000000-0000-4000-8000-000000000005","operation":"receipt","sessionID":"11111111-1111-4111-8111-111111111111","attentionID":"33333333-3333-4333-8333-333333333333","replyID":"44444444-4444-4444-8444-444444444444"}
{"id":"00000000-0000-4000-8000-000000000005","accepted":true}
```

## Verify compatibility

From a Mac checkout, run the focused tests for older screen requests and responses. The suite also exercises default and opt-in snapshots through an authenticated loopback connection.

```sh
swift test --build-system native --filter RemoteTerminalProtocolTests
```

The [wire types](../Sources/OmuxSessions/RemoteProtocol.swift), [Swift client](../Sources/OmuxSessions/RemoteTerminalClient.swift), and [host dispatcher](../Sources/OmuxSessions/RemoteSessionHost.swift) define the current behavior.
