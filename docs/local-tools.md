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
