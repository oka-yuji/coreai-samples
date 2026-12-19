# iOS 版の内部テスト配信

main に入った iOS 版 Core AI Tools を Xcode Cloud でアーカイブし、TestFlight の本人用の内部グループだけに配信する手順です。Mac 版の配信は別に管理し、ここでは扱いません。外部テストと App Store への提出は行いません。

## リポジトリの設定

| 項目 | 内容 |
| --- | --- |
| スキーム | 共有スキーム `CoreAISamples-iOS`。Archive は Release 構成です。 |
| 識別子 | bundle ID `com.coreai-samples.DemoApp.ios`、表示名 Core AI Tools（英語・日本語）、iOS 27.0 以降。 |
| バージョン | `MARKETING_VERSION` は 1.0。`Config/Info-iOS.plist` は `$(MARKETING_VERSION)` と `$(CURRENT_PROJECT_VERSION)` を読みます。 |
| ビルド番号 | `CURRENT_PROJECT_VERSION = $(COREAI_IOS_BUILD_NUMBER:default=1)`。手元の既定は 1、Xcode Cloud は `CI_BUILD_NUMBER` です。手元で変えるときは `xcodebuild` に `CURRENT_PROJECT_VERSION=<番号>` を渡します。1.0 (1) は bootstrap で本人がアップロード済みなので、Xcode Cloud は 2 から始めます。 |
| 端末と向き | iPhone と iPad（`TARGETED_DEVICE_FAMILY` は 1,2）。iPhone は縦と左右の横、iPad はマルチタスクの要件どおり 4 方向です。起動画面は従来どおり生成した `UILaunchScreen` です。 |
| アイコン | `CoreAISamples/iOS/Assets.xcassets` の `AppIcon`。1024×1024 の RGB（透過なし）の画像をそのまま使います。Mac のターゲットはこのカタログを含めません。 |
| 権限 | カメラ・マイク・音声認識の説明と、メモリ上限を上げる entitlement（`com.apple.developer.kernel.increased-memory-limit`）は従来どおりです。 |
| 暗号の申告 | `ITSAppUsesNonExemptEncryption` は NO。bootstrap の確認どおり、iOS 版の暗号の利用は CryptoKit の SHA-256（ファイルの照合）と、Apple の OS が行う HTTPS の通信だけです。Rust のトークナイザが使う ChaCha は乱数の生成で、データの暗号化には使いません。 |
| 署名 | チーム ID・証明書・鍵をリポジトリに置きません。手元で `Config/Local.xcconfig` が無ければ、iPhone 向けのビルドは従来どおり署名しません。 |

モデルの重みはアプリにもリポジトリにも含めません。モデルは従来どおりアプリの Models から取得します。

## Xcode Cloud の前処理

Xcode Cloud は clone の後に `ci_scripts/ci_post_clone.sh` を実行します。

1. `CI_XCODE_SCHEME` が `CoreAISamples-iOS` でなければ、何も変更せずに終わります。別のスキームのワークフローと手元での実行が該当します。
2. `CI_BUNDLE_ID` が `com.coreai-samples.DemoApp.ios`、`CI_BUILD_NUMBER` が 2 以上の整数であることを確かめます。どちらかが違えば、取得の前に失敗します。`CI_TEAM_ID` は 10 文字のチーム ID（英大文字と数字）のときだけ、チームとして使います。`CI_XCODE_CLOUD` が `TRUE`（大文字と小文字を区別しません）か `1` の Xcode Cloud の実行で、`CI_TEAM_ID` が無いか 10 文字のチーム ID でなければ、その値を使わずに、チームの選択を Xcode Cloud の自動署名に任せます。それ以外の環境では、従来どおり取得の前に失敗します。
3. Rust 1.96.0 の `rustc`・`cargo` と、`aarch64-apple-darwin`・`aarch64-apple-ios` の標準ライブラリを、static.rust-lang.org の 2026-05-28 の配布から取得します。`ci_scripts/rust-toolchain.sha256` の SHA-256（1.96.0 のチャンネルマニフェストの `xz_hash`）とすべて一致したときだけ、`~/.cargo` に展開します。1 つでも一致しなければ、何も導入せずに失敗します。
4. `~/.cargo/config.toml` に `build.rustc` を書き、`cargo fetch --locked` で `Vendor/IrodoriInputKit/rust/Cargo.lock` の固定版と checksum のとおりに依存を取得します。アーカイブの前処理の `Tools/Irodori/build-inputs.sh iphoneos` は、この `~/.cargo/bin/cargo` を `--locked` で使います。
5. Git が無視する `Config/Local.xcconfig` に、自動署名と `COREAI_IOS_BUILD_NUMBER`（`CI_BUILD_NUMBER` の値）を書きます。`DEVELOPMENT_TEAM` は `CI_TEAM_ID` が 10 文字のチーム ID のときだけ書き、チームの選択を Xcode Cloud に任せるときは書きません。既にあれば上書きせずに失敗します。ログにはチーム ID も、使わなかった `CI_TEAM_ID` の値も出しません。

Apple silicon の実行環境を前提にしています。`build-inputs.sh` は PATH 上の `cargo` を先に使うので、ワークフローの環境に別の Rust を追加しないでください。Rust を更新するときは、スクリプトの版と配布日、`rust-toolchain.sha256` の 4 つの値をそのチャンネルマニフェストからまとめて更新し、下の試験を実行します。

## 配信設定を変更する場合の検査

`project.yml`、生成した Xcode プロジェクト、アイコン、署名設定、`ci_scripts` を変更したときは、PR 前に次を実行します。署名や配信を行わずに検査できます。

```sh
/usr/bin/python3 -I -B -m unittest discover -s Tools/CloudArchive -p 'test_*.py' -v
```

この検査では macOS のツールと実行可能ファイルの権限を使います。共通の `check.sh` には追加せず、配信に関係する変更の必須検査として扱います。依存関係を変更したときは、次のコマンドを新しいチェックアウトで実行します。

```sh
cache=$(mktemp -d)
xcodebuild -resolvePackageDependencies -project CoreAISamples.xcodeproj \
  -scheme CoreAISamples-iOS -destination 'generic/platform=iOS' \
  -derivedDataPath "$cache/DerivedData" -clonedSourcePackagesDirPath "$cache/packages" \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates
```

Xcode 27.2 で上記の解決結果は `CoreAISamplesKit/Package.resolved` の 11 件のリビジョンと一致しました。クラウドのビルドでは別途、依存関係の解決ログとアーカイブの結果を確認してください。

## 初回の設定

最初の製品登録は Xcode から行います。下記の手順をリポジトリに追加しただけでは、自動配信は始まりません。最初は手動起動にしておき、`main` の自動配信を有効にする前に、配信担当者が `AGENTS.md` の「ブランチ運用」に対象と配信先を反映します。

1. App Store Connect に、bootstrap で作った `com.coreai-samples.DemoApp.ios` のアプリ（1.0 (1) をアップロード済み）があることを確かめます。
2. Xcode で `CoreAISamples.xcodeproj` を開き、Integrate › Create Workflow でこのアプリの product を作り、GitHub のリポジトリへのアクセスを許可します。
3. App Store Connect の Xcode Cloud の Settings › Build Number で、次のビルド番号を 2 以上にします。
4. ワークフローを次のようにします。
   - Start Conditions: Branch Changes で `main` だけ。
   - Environment: 手元で確かめている版の Xcode（現在 27.2）。環境変数と Secret は追加しません。
   - Actions: Archive だけ。Platform は iOS、Scheme は `CoreAISamples-iOS`、Deployment Preparation は TestFlight (Internal Testing Only)。
   - Post-Actions: TestFlight Internal Testing で、本人だけの内部グループを選びます。External Testing と App Store への提出は追加しません。
5. 署名は Xcode Cloud の自動署名とクラウドで管理する証明書に任せます。Increased Memory Limit の capability は bootstrap と同じ App ID の設定を使います。

## 確認

手元ではチームなしで確かめられます。出力先は新しいフォルダにします。

```sh
/usr/bin/python3 -I -B -m unittest discover -s Tools/CloudArchive -v
xcodebuild -project CoreAISamples.xcodeproj -scheme CoreAISamples-iOS -configuration Release \
  -destination 'generic/platform=iOS' -onlyUsePackageVersionsFromResolvedFile \
  -archivePath /path/to/new/CoreAISamples-iOS.xcarchive archive
app=/path/to/new/CoreAISamples-iOS.xcarchive/Products/Applications/CoreAISamples-iOS.app
plutil -p "$app/Info.plist" | grep -E 'CFBundle(Identifier|DisplayName|ShortVersionString|Version|Icons)|UIDeviceFamily|UISupportedInterfaceOrientations|ITSAppUsesNonExemptEncryption|UsageDescription'
find "$app" \( -name '*.aimodel*' -o -name '*.mlmodel*' -o -name '*.safetensors' -o -name '*.xcconfig' \) -print
```

- Info.plist: 識別子 `com.coreai-samples.DemoApp.ios`、表示名 Core AI Tools、1.0、ビルド番号 1、`UIDeviceFamily` に 1 と 2、iPad の 4 方向、`ITSAppUsesNonExemptEncryption` が false、3 つの権限の説明、`CFBundleIcons` と `CFBundleIcons~ipad` の `AppIcon`。`Assets.car` があること。
- `find` は何も出さないこと（モデルと署名の設定を同梱しない）。
- 同じコマンドに `CURRENT_PROJECT_VERSION=5` を加えると、ビルド番号が 5 になること。

Xcode Cloud では次を確かめます。

- 前処理のログに 4 つの `Verified …` と `Prepared Rust 1.96.0 for aarch64-apple-ios, automatic signing and build number N.` が出ること。チームの選択を Xcode Cloud に任せた実行では、その前に `CI_TEAM_ID is missing or not a 10-character team ID; Xcode Cloud automatic signing selects the team.` が 1 回だけ出て、`CI_TEAM_ID` の値は出ないこと。別のスキームでは `Core AI Tools iOS setup skipped …` だけが出ること。
- Archive と TestFlight の準備が成功し、App Store Connect の TestFlight に 1.0 (N)（N は 2 以上）が内部グループだけに出ること。暗号の質問が出た場合は、そのビルドの申告内容を確認します。
- iPhone と iPad の TestFlight アプリから入れて、ホーム画面の名前とアイコン、起動後の Models、iPad の回転を確かめること。

iOS 版に暗号化・復号や独自の TLS を加えた場合は、暗号の申告を見直します。Mac 版を配信するときは別の product とスキームで設定し、このスクリプトの対象を広げません。
