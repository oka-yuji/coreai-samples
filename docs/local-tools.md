# Core AI Tools on Mac

The Mac app manages models and runs the existing demos. You can also let apps from the same signing team use its local service. The service starts on demand after you enable it. Closing the window or quitting the app leaves this setting in effect.

## Setup

1. Use a team-signed Release build of **Core AI Tools.app**. Keep the Xcode scheme `CoreAISamples`. The executable is still `Contents/MacOS/CoreAISamples`. The bundle identifier and model library location are unchanged.
2. In **Models**, prepare the models you need. The service only uses registered artifacts with a matching inventory. On first use and after eviction it checks the files before loading weights. A cold start for a large model can take over a minute.
3. Place the signed app in Applications. Open **Settings → App Integration** and choose **Enable Integration**. If macOS asks for approval, review **Login Items & Extensions** in System Settings. Reopen the app settings to check the status.
4. Use **Disable Integration** to unregister the service. Disable it before moving or removing the app. Ad hoc builds still support the demos, with app integration disabled.

This grants access to **all apps signed by the same development team** in the same login. The service accepts no network connections, paths, shell commands, or tools. It does not download models or forward text. Callers decide when to submit text. Remove confidential material yourself before using this feature.

## Mac で使う

1. 同じ開発チームで署名した **Core AI Tools.app** を「アプリケーション」に置き、「モデル」で必要なモデルを準備します。既存の保存場所とデモはそのまま使えます。
2. 「設定」→「アプリ連携」→「連携を有効にする」を選びます。macOS が許可を求めた場合はシステム設定の「ログイン項目と機能拡張」で確認し、アプリの設定を開き直します。
3. この Mac の同じログインで、**同じ開発チームが署名したアプリすべて**が依頼できるようになります。下書きから機密情報を取り除いてください。連携はウィンドウやアプリを閉じても有効です。移動・削除の前に「連携を解除」を選びます。

利用中の差し替えや削除は拒否されます。初回とモデルの切替時はファイルの検証と読み込みを行い、1 分以上かかる場合があります。サービスは同時に 1 件だけ処理し、同じモデルを約 90 秒保持します。依頼の分類と配信失敗の調査先の提案は同じ JEV-27B を再利用します。別のモデルを選ぶと前のモデルを解放します。デモのプロセスは別にモデルを読み込むため、メモリが限られるときは実行中のデモを止めてください。

## Version 1 protocol

Use a user-domain `NSXPCConnection` to `com.coreai-samples.DemoApp.LocalTools`. Require an Apple-signed chain, the same team and the server signing identifier `com.coreai-samples.DemoApp` before sending anything. The listener checks the signing team and effective user. The Objective-C protocol name is `CoreAIToolsV1`. Send one `perform:withReply:` message per connection. Both arguments are JSON encoded as Data, with the second delivered by the reply block. The client must invalidate its connection to cancel. An in-flight operation must drain before another can run.

| operation | Registered model | Response on success |
| --- | --- | --- |
| `rewrite` | Qwen3.8 27B | `value` with one draft in the input language |
| `classify` | JEV-27B | `value` with question, research, implementation, review or other |
| `diagnoseDelivery` | JEV-27B | `value` with signing, build, apple, network, implementation or unknown |
| `embed` | EmbeddingGemma 2 | `vector` with 768 query floats |

```json
{"version":1,"operation":"rewrite","text":"Check the instructions. Do not modify files."}
```

Require version 1 and status `ok` before using a result. Other statuses are `busy`, `unavailable`, `invalid`, `failed`, and `cancelled`. Input and draft output are limited to 8,192 UTF-8 bytes. The client, listener and runtime use the same [input rules](catkit.md#依頼する前に確認する). The models have additional token limits. A rewrite that exhausts the output limit is rejected. A formatted draft still needs human review.

For delivery advice, send a short, sanitized description of a failed delivery in `text`. Do not include credentials, raw logs, or personal data. A successful response suggests where to investigate first. The service cannot approve, publish, or retry a build. Treat `unknown` as insufficient evidence. Older services return `invalid` for this operation. The existing `classify` operation still identifies the kind of user request.

```json
{"version":1,"operation":"diagnoseDelivery","text":"Code signing failed. The certificate has expired."}
```

For repeatable checks, run `swift test --package-path CoreAISamplesKit --force-resolved-versions --filter 'ToolSharingTests|ToolServerTests|LocalToolServiceTests|DeliveryDiagnosisTests|ExternalUseTests'`. For signed integration, pair the installed app with a signed client, check an unsupported operation and a mismatched server requirement, then use a synthetic draft for each prepared operation. Confirm that disconnection cancels the request and that the client handles an unavailable service after disabling integration.

## Local inference version 2

Mac clients can use [CATInferenceClient](catkit.md#local-inference) for text, proposals and retrieval vectors. Version 1 keeps its four operations, signature policy and byte limits. Version 2 requires an additional grant and uses a separate connection. It is disabled by default.

### Configure the service

1. Prepare a supported [local text release](model-library-ui.md#pinning-a-compatible-local-text-release-on-mac) or an EmbeddingGemma 2 artifact in Models. The service does not import, repair or fetch anything.
2. Stop the service before changing the configuration. For shared integration, use the Mac app's existing library at `~/Library/Application Support/com.coreai-samples.DemoApp/ModelLibrary`. For embedded integration use the library passed to `CATRuntime.serve`.
3. Place a regular file named `InferenceClient.txt` there, owned by the service user and writable only by that user. Write one trusted code signing identifier such as `org.example.editor` with an optional final newline. Use `codesign -dv --verbose=4` to check the identifier of the intended executable. An embedded service requires the same identifier as its configured host. Restart the service to apply or revoke a grant. Keep grant files and model pins out of input folders.
4. For shared mode enable App Integration in the signed Mac app as described above. A trusted signed Mac executable links CATKit and submits the request. Closing the app window does not cancel the service. Do not expose the client as an unrestricted proxy.

The original endpoint vends an anonymous listener endpoint. The new listener requires an Apple-anchored signature with the same team and the configured identifier. Both listeners check the effective user. The client pins the server team and identifier on both connections and checks version 2 before submitting text. An older service or an absent grant cannot start inference. A failed handshake can indicate missing registration or signature rejection. Verify the installation and both signatures before changing settings.

### Request and result rules

Use the Swift types as the wire definition. The original operations use JSON request and event envelopes limited to 524,288 bytes. One UUID identifies one request on one connection. Choose a new UUID per generation. Retain the mapping to the originating conversation and submission in the calling app. Each request supplies its own completed history. The service retains weights, never conversation history, between requests.

| Operation | Inputs and limits | Final success |
| --- | --- | --- |
| capabilities | No model load. Reports registered artifacts after a structural check. | Operations, model keys, context, limits, efforts and streaming support |
| chat | Model key, prompt and up to 39 earlier user/assistant pairs. Up to 65,536 UTF-8 text bytes in total. | Final text, input and generated token counts |
| propose | Model key, goal and 1–64 observations keyed by unique source ID. Up to 65,536 UTF-8 text bytes in total. | One validated decision |
| embed | Exact embedding key, query or document, up to 8,192 UTF-8 bytes and 128 tokens including prefix and special tokens | Model key, purpose, 768 finite L2-normalized floats |

Treat model keys as opaque strings. Match the expected artifact and revision before submitting. A local text key uses the artifact ID and SHA256SUMS digest separated by `@`. An embedding key uses the artifact ID and fixed distribution revision. Use the same key and dimensions for a query and its index. The service applies the role prefix internally. Build a new index when changing the key or preprocessing.

Text generation reserves 1–4,096 tokens, default 4,096. The tokenized prompt including the template and history plus that reservation must fit in 32,768 tokens. The model's reasoning consumes part of the reservation. Efforts are low, medium, high and xhigh. This interface defaults to xhigh. The demo's default is unchanged. Do not estimate token count from byte length. Identifier characters are ASCII letters, digits and `-._:@` with a maximum length of 160. Blank text, control markers and bidi controls are rejected.

The service sends only user-directed text during chat. Each partial event replaces the current draft. Sequence numbers increase and can skip as newer drafts replace older ones. A partial event never commits a turn. Only the terminal answer is suitable for future history. Proposal generation never streams fragments. The model receives quoted observation data and no tools. Validate the proposed scope, evidence and authorization separately before acting.

```json
{"decision":"candidate","sourceIDs":["obs1"],"reason":"The check failed","change":"Restore the assertion","effect":"Detect a regression","scope":"Editor tests","acceptance":["The negative fixture fails"]}
```

```json
{"decision":"skip","sourceIDs":["obs1"],"reason":"No remaining change"}
```

```json
{"decision":"needsDecision","sourceIDs":["obs1"],"reason":"The intended behavior is unspecified"}
```

A candidate must supply all seven fields. The other two decisions allow only the three shown. Unknown or duplicate source IDs, duplicate or extra fields, multiple objects, incomplete generations and empty required values are rejected. Existing source IDs establish membership only. They cannot prove a claim.

### Optional extended text requests

Use the extended operations only on an endpoint that supports them, with a trusted, installed model verified for long inputs. First submit `extendedCapabilities(model:)` with the expected model key. Require a matching key and the `extendedChat` operation before submitting a turn. The original `capabilities` and `chat` calls keep their existing limits. An unsupported query must not cause a silent retry or model switch.

| Limit | Extended chat |
|---|---|
| Tokenized input plus reservation | 1,048,576 positions, including formatting and history |
| History and generation | At most 39 completed pairs and a reservation of 1–4,096 tokens |
| Combined UTF-8 text | 8 MiB |
| Encoded request | 16 MiB, including JSON escaping and metadata |
| Server deadline | 1–10,800 seconds. Choose the deadline explicitly for long requests. |

The request uses `extendedChat(model:prompt:history:effort:limit:)`. The size check on the text is independent of the encoded request and the token count. Progress events can report `preparing`, `reading` with the processed and total input counts, or `generating`. A progress event is never a partial answer or a terminal result. Only the latest update may be available. The service checks state memory before allocating. A supported context size does not guarantee memory availability or successful completion before the deadline.

A terminal failure can distinguish `generationLimit`, `repeatedPrediction` at the generation limit, `emptyAnswer`, and `memoryPressure`. Discard unconfirmed output and match the terminal event to the original request.

### Optional prefix reuse

A client that can verify the active conversation and its permissions may ask for `prefixCapabilities(model:)` after validating the extended profile. This is a read-only probe. Require the same model and extended profile with `prefixCapabilities` appended to the supported operations. The older capability requests keep their original responses. If an earlier service lacks the new operation, keep using its confirmed profile without a continuation. A failed chat must never be resent as a probe.

On an extended chat, an optional `InferenceContinuation` carries a fresh, unpredictable `retain` UUID. For an immediate follow-up, supply the preceding completed request's retain value as `previous`. Keep these values separate from request IDs. Send the full authorized history and prompt on every turn. A continuation cannot retrieve input, grant permission, or increase the context or byte limits. Forget the previous value on a change of scope, identity or authorization, a break in the accepted history, cancellation, failure or expiry. Never include continuation values in logs.

The service can reuse the latest successful input from the same loaded session. It checks the complete preceding input IDs, date, effort, allocation size and prefill strategy. For long inputs the first reading event may start at a completed window boundary. A miss processes the request from the beginning. The service only keeps state in memory, releases it with the session and does not persist a snapshot or an unfinished answer. The ordinary chat interface never opts in.

### Stop and recover

The server accepts one active inference, including version 1 work. It checks registered files on cold open, keeps at most one loaded model for about 90 seconds of inactivity, and releases it on a switch. A Muse session holds its directory lock through release. Close a conflicting demo before retrying. Cancellation, a deadline, disconnection or memory pressure stops work cooperatively. The service waits for any non-interruptible call before admitting more work. An already committed result can win a cancellation race.

| Failure | Caller behavior |
| --- | --- |
| invalid, limitExceeded | Correct the input or reservation before submitting again. |
| notInstalled, versionMismatch | Inspect registration, the configured release and file integrity. Never substitute a different key. |
| unsupported, unauthorized | Check version, local configuration, service registration, user and signatures. |
| busy | Keep the current request. Do not queue a duplicate. |
| cancelled, deadline, memoryPressure | Discard provisional text. After the terminal event a new request can start. |
| invalidOutput, failed | Do not commit a draft or execute a proposal. Inspect the failure before a deliberate retry. |
| deliveryUnknown | The client lost contact or its watchdog fired after sending. Reconcile the original request with the caller's records. Do not replay or change models automatically. |

Server timeouts for the original operations are 1–1,800 seconds, default 600. The client watchdog also bounds connection setup and cleanup. A watchdog firing does not prove that the service has released a model. This protocol provides no persistent receipt store or cross-process replay.
