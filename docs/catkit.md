# CATKit

[Core AI Tools](../README.md) と同じエンジンを macOS 27 以降で使う Swift パッケージです。状態管理の `FeatureStore` は iOS 27 以降でも利用できます。リポジトリのルートに独自のマニフェストと依存の固定版があります。アプリのターゲット、画面、変換用 Python、音声用 Rust、別のチェックアウトは不要です。重みは配布物に含みません。

## 取り込み

Xcode の Add Package Dependencies に `https://github.com/oka-yuji/coreai-samples.git` を指定し、検証したコミットの Revision を固定します。SwiftPM では依存の識別子が `coreai-samples` です。アプリ内の旧パッケージを同じビルドへ重ねて追加しないでください。両パッケージは複数のソースモジュールを共有します。

| Product | Target | 主な役割 |
| --- | --- | --- |
| `CATKit` | Mac アプリ | 入力の検査、モデル名の取得、操作の送信、署名と応答の検査、取消 |
| `CATKitModels` | モデル管理を行うアプリ | 選んだローカルフォルダの検査、取り込み、登録と削除。画面の状態と非同期操作を管理する FeatureStore も利用可能 |
| `CATKitRuntime` | 同梱する XPC Service | 自分のライブラリで Core AI を実行 |
| `FeatureStore` | iOS・Mac アプリ | 状態管理の `Feature`、`Command`、`Store` のみ |

共有だけを使う場合は `CATKit` を選びます。CAT をインストールして [アプリ連携](local-tools.md) を有効にします。内蔵方式では同じチームで署名したサービスをアプリの Contents/XPCServices に入れます。CAT アプリのインストールや登録は不要です。

## 依頼する前に確認する

`CATInput.byteLimit` は UTF-8 で 8,192 バイトです。`CATInput.isValid(_:)` は上限を超える文、空白・改行だけの文、双方向制御文字、タブ・改行・復帰以外の制御文字を含む文を拒否します。`CATInput.containsInvalidCharacters(_:)` は長さや空白の条件を含めずに禁止文字だけを調べるため、入力欄で理由を分けて案内できます。送信後も、受付時と推論の開始前に同じ検査を行います。モデルごとのトークン制限は別に適用されます。

```swift
import CATKit

func draftInfo(_ text: String, for operation: CATOperation) -> (name: String, canSubmit: Bool) {
    (operation.modelName, CATInput.isValid(text))
}
```

`modelName` は案内用の表示名、`modelID` はカタログの識別子です。どちらもモデルの導入状態や接続の可否を問い合わせません。`CATCategory.allCases` で分類の候補を列挙できます。

## 状態管理だけを使う

アプリのターゲットの依存に `.product(name: "FeatureStore", package: "coreai-samples")` を指定し、`import FeatureStore` で使います。この製品のターゲットには他のパッケージへの依存がありません。Mac の推論エンジンや XPC サービスをビルドせずに、既存の [Store](../CoreAISamplesKit/Sources/FeatureStore/Store.swift) を利用できます。

## 組み込み例

同梱 XPC の起動時には、実際のホストの署名識別子を固定し、アプリと同じモデル保存先を指定してください。サービスの Info.plist は XPCService の ServiceType を Application、RunLoopType を dispatch_main にします。次はサンドボックスを使用しない署名済み Mac アプリの例です。サンドボックスや App Groups での動作は未検証です。

```swift
import CATKitRuntime
import Foundation

@main
enum InferenceService {
    @MainActor static func main() async {
        let library = URL.applicationSupportDirectory.appending(path: "org.example.editor/Models")
        exit(await CATRuntime.serve(hostID: "org.example.editor", library: library))
    }
}
```

アプリ側は、自分の保存先に対して一つの `CATModelLibrary` を保持します。管理用フォルダはアプリ専用の固定パスにします。入力から受け取ったパスや別アプリのライブラリを管理用に指定しないでください。

```swift
import CATKitModels
import Foundation

let models = CATModelLibrary(directory: URL.applicationSupportDirectory.appending(path: "org.example.editor/Models"))
```

- `await models.status(.qwen)` は登録の状態を返します。実行部はロード前にもファイル一覧・ハッシュを検査します。
- `try await models.install(.qwen, from: selectedFolder)` は配布されたモデルのフォルダを取り込みます。共有サービスの有効化は不要です。`try await models.importFromTools(.qwen)` は既存の CAT の資産から取り込む操作です。どちらも元を保持し、既に導入済みなら上書きしません。
- `try await models.remove(.qwen)` は自分の管理する登録を消します。利用中なら失敗します。保持期限を過ぎてから再試行してください。対象は Qwen3.8 27B（4bit）、JEV-27B（uint4、ヘッドは FP32）、EmbeddingGemma 2（FP16）です。対応する版は [モデルの一覧](../README.md) とリポジトリの固定カタログに従います。

アプリで依頼する際はサービスの署名識別子を指定します。

```swift
import CATKit

@MainActor
func editDraft(_ text: String, receive: @escaping CATClient.Completion) -> CATClient.Cancel {
    CATClient.start(.rewrite, text: text, using: .embedded(service: "org.example.editor.inference"), completion: receive)
}
```

- `.shared` を選択すると、同じ Mac 上で有効な共有サービスに接続します。接続失敗時に他の実行先へ切り替えません。
- `.rewrite` は `.text`、`.classify` は `.category`、`.embed` は `.vector` を返します。入力制限は [v1 仕様](local-tools.md) を参照してください。下書きの送信・採用は呼び出し側が管理します。
- 完了はメインアクターで最大 1 回です。入力や署名の問題は同期的に返ることがあります。返り値を保持して中止時に呼ぶと、未完了の依頼を無効にし、以降の応答を破棄します。待機上限は既定で 120 秒です。モデルの初期化に時間がかかる環境では、開始時の `timeout` 引数に秒数を指定します（1〜1,800 秒）。
- 各サービスは同時に 1 件を処理し、約 90 秒だけモデルを再利用します。内蔵サービスと共有サービスの間でモデルの常駐状態は共有しません。

## 検証

ルートで `swift test --force-resolved-versions` と `swift build -c release --force-resolved-versions` を実行します。重みがなくても実行可能です。別のアプリで検査する際は、最初に未導入時のエラーを確かめます。重いジョブのロックを取って試験専用の保存先に各モデルを取り込み、合成文で分類・編集・埋め込みを照合します。終了後は利用アプリの試験用の登録だけを削除し、元のモデルを保持します。

## English quick start

On iOS 27 and macOS 27, select the standalone `FeatureStore` product for state management. Its target has no dependencies. The inference products require macOS 27. Use `CATInput.byteLimit` and `CATInput.isValid(_:)` to check drafts before submission. `CATOperation.modelName` and `modelID` describe the expected model without loading it.

Pin a reviewed revision of this repository in SwiftPM. Link CATKit into the client. Choose the shared service to use the existing installation, or link CATKitModels into the app and CATKitRuntime into its own signed XPC service. The examples above show the entry point and the client call. Use the same dedicated library directory for both app and service. Model installation is explicit. Nothing is downloaded by these APIs.

## Local inference

Use a signed macOS client and configure the [version 2 grant](local-tools.md#local-inference-version-2). The default destination is the shared service. For a private embedded service pass `.embedded(service:)` on each call. Handle callbacks on the main actor.

```swift
import CATKit
import Foundation

@MainActor
func capabilities(_ receive: @escaping CATInferenceClient.Receive) -> CATInferenceClient {
    CATInferenceClient.start(.init(id: UUID(), operation: .capabilities), receive: receive)
}

@MainActor
func ask(_ key: String, receive: @escaping CATInferenceClient.Receive) -> CATInferenceClient {
    let request = InferenceRequest(id: UUID(), operation: .chat(model: key, prompt: "Explain this change."))
    return CATInferenceClient.start(request, receive: receive)
}
```

Match the returned `chatModel` or one of the `embeddingModels` against the desired revision. Select one operation per request.

```swift
let question = InferenceOperation.chat(
    model: chatKey, prompt: "Which check failed?",
    history: [.init(user: "What changed?", assistant: "The editor changed.")],
    effort: .high, limit: 1024)
let proposal = InferenceOperation.propose(
    model: chatKey, goal: "Keep the draft on a failed save.",
    observations: ["obs1": "The save test lost its draft."])
let query = InferenceOperation.embed(model: embeddingKey, purpose: .query, text: "Where is the draft?")
let document = InferenceOperation.embed(model: embeddingKey, purpose: .document, text: "Draft recovery")
```

For each callback check `event.id`, retain the latest `event.sequence` and replace the draft with `.partial(text:)`. Commit only `.answer`, `.proposal` or `.embedding` as appropriate. Call `client.cancel()` on the original handle and wait for a terminal event. Treat `.failure(.deliveryUnknown)` as unresolved. For example, a 4,097-token reservation returns `.failure(.limitExceeded)` before connecting. See the [limits and recovery table](local-tools.md#stop-and-recover).

Run `swift test --force-resolved-versions --filter Inference` for client and wire tests and `swift test --package-path CoreAISamplesKit --force-resolved-versions --filter 'Inference|MuseProgress|ToolServer|LocalToolService|DeliveryDiagnosis|ExternalUse'` for service and regression tests. These tests use synthetic inputs. For a signed check, use a dedicated library, an allowed host and a second signing identifier. Check capabilities, a short question, cancellation, a fresh turn, proposal validation and both vector roles under the shared model lock. Confirm the other identifier receives no inference output.
