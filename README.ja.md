# Core AI Tools

[English](README.md)

Mac アプリには独立した Swift パッケージ [CATKit](docs/catkit.md) を組み込めます。アプリに推論サービスを同梱する方法と、Core AI Tools の共有サービスを使う方法を選べます。

**Mac** ではモデル管理や既存のデモに加え、[署名したアプリから使うローカル推論](docs/local-tools.md)を利用できます。Xcode のプロジェクトとスキーム名は `CoreAISamples` です。

**iPhone・iPad** ではホーム画面に「Core AI Tools」と表示されます。Xcode で使うスキームは `CoreAISamples-iOS` です。[内部配信の手順](docs/ios-internal.md)も参照してください。

AppleのCore AIとFoundation Modelsでオープンモデルを動かすSwiftサンプル集です。ローカルでの**会話と調査**、**文書の判断と抽出**、**画像検索**、**音声**を、変換手順や検証記録とともに試せます。

<a href="https://x.com/oka_yuuji/status/2123952954755752189"><img src="docs/media/voxcpm2-mac.gif" width="280" alt="MacのVoxCPM2で同じあいさつを2種類の声質で生成して再生する様子"></a>

*MacのVoxCPM2で、同じあいさつを低く落ち着いた男性の声と穏やかな女性の声で読み上げます（1倍速・GIFは無音）。[音声つきの全編](https://x.com/oka_yuuji/status/2123952954755752189) · [VoxCPM2ガイド](docs/voxcpm2.ja.md#デモ録画)*

下の一覧からモデルを選んでください。各ガイドに導入手順・対応端末・実測値・制限をまとめています。状態は変換バンドルの公開状況を表し、アプリへの組み込みとは分けて扱います。

## モデルとロードマップ

**公開済み（Released）**は変換バンドルを一般に取得できる状態、**着手中（In progress）**は変換・検証・公開準備を進めている状態、**対応予定（Planned）**は合意済みで未着手の作業です。「調査」と記したものは実現性の確認予定で、リリースや端末対応の確約ではありません。

GLiNER2.5-multi、EmbeddingGemma 2、Qwen3.8 27B、Clef-Flash 9B、JEV-27B、Chronos-2のリポジトリは公開済みで、匿名で取得できます。JEV-27BはmacOSのCLIで動かせます。変換の完了やアプリ実装のマージだけでは公開済みとせず、確認した範囲を各ガイドとIssueに記載します。

<!-- model-catalog:start -->
確認日: **2026-11-19**. ✅＝該当OSの実機アプリで実行した記録あり（対象の変換版・経路は詳細参照）、△＝実装・旧診断の記録のみ／確認待ち、—＝ネイティブデモ未提供。配布公開、変換成功、本番品質の検収とは別の状態です。

| モデル・バンドル | 用途 | macOS | iOS | 状態 | ダウンロード | ガイド |
|---|---|---|---|---|---|---|
| Qwen3.8 27B · 4ビット、テキスト | Chat・Work・`coreai-chat` | [✅](docs/qwen3.8-27b.ja.md#model-report) | [—](docs/qwen3.8-27b.ja.md#model-report) | 公開済み · Mac通常UIの本人確認待ち | [Hugging Face](https://huggingface.co/okayuji/Qwen3.8-27B-coreai-4bit) | [ガイド・結果](docs/qwen3.8-27b.ja.md) |
| Clef-Flash 9B · uint4＋fp16ヘッド、テキスト | Recipes・Decide | [✅](docs/clef-flash.ja.md#model-report) | [—](docs/clef-flash.ja.md#model-report) | 公開済み · Mac通常UIの本人確認待ち | [Hugging Face](https://huggingface.co/okayuji/clef-flash-9b-coreai-decide) | [ガイド・結果](docs/clef-flash.ja.md) |
| JEV-27B · uint4＋fp32ヘッド、テキスト | レシート分類・型付き判断 | [✅](docs/jev27b.ja.md#model-report) | [—](docs/jev27b.ja.md#model-report) | 公開済み · 公開bundle。MacのReceipt Deskで合成入力の動作を確認。本人受入は未確認。 | [Hugging Face](https://huggingface.co/okayuji/jev-27b-coreai) | [ガイド・結果](docs/jev27b.ja.md) |
| GLiNER2.5-multi · FP32 | 商品情報の抽出・点検メモ | [△](docs/model-reports/gliner25.ja.md#model-report) | [△](docs/model-reports/gliner25.ja.md#model-report) | 公開済み · iOSの実機確認待ち | [Hugging Face](https://huggingface.co/okayuji/gliner2.5-multi-coreai-fp32) | [ガイド・結果](docs/model-reports/gliner25.ja.md) |
| EmbeddingGemma 2 · FP16／INT4-INT8 PTQ | 画像・動画検索、カメラで物探し、録音内の言葉・話題検索 | [✅](docs/model-reports/embeddinggemma2.ja.md#model-report) | [△](docs/model-reports/embeddinggemma2.ja.md#model-report) | 公開済み · iOSの実機確認待ち | [Hugging Face](https://huggingface.co/okayuji/embeddinggemma-2-coreai) | [ガイド・結果](docs/model-reports/embeddinggemma2.ja.md) |
| Irodori · FP32 | 音声の生成・再生 | [△](docs/model-reports/irodori.ja.md#model-report) | [△](docs/model-reports/irodori.ja.md#model-report) | 公開済み · 実験的なFP32変換 | [Hugging Face](https://huggingface.co/okayuji/irodori-v4.1-small-mf-coreai-fp32) | [ガイド・結果](docs/model-reports/irodori.ja.md) |
| Mobile Image Lab | 画像の生成・編集 | [—](docs/model-reports/qwen-image21.ja.md#model-report) | [△](docs/model-reports/qwen-image21.ja.md#model-report) | 公開済み · 研究用bundleを公開しModelsの取得に対応。較正済みの端末・OSに限定し、通常iPhoneの本人受入は未完。 | [Hugging Face](https://huggingface.co/okayuji/mobile-image-lab-coreai) | [ガイド・結果](docs/model-reports/qwen-image21.ja.md) |
| Magpie TTS Multilingual v2607 | 音声生成 | [—](docs/model-reports/magpie-tts.ja.md#model-report) | [—](docs/model-reports/magpie-tts.ja.md#model-report) | 着手中 · 変換検証済み・試聴／公開待ち | — | [ガイド・結果](docs/model-reports/magpie-tts.ja.md) |
| Qwen3-TTS CustomVoice · 0.6B | 音声生成 | [—](docs/model-reports/qwen3-tts-06b.ja.md#model-report) | [—](docs/model-reports/qwen3-tts-06b.ja.md#model-report) | 着手中 · 変換検証済み・試聴／公開待ち | — | [ガイド・結果](docs/model-reports/qwen3-tts-06b.ja.md) |
| Qwen3-TTS CustomVoice · 1.7B | 音声生成 | [—](docs/model-reports/qwen3-tts-17b.ja.md#model-report) | [—](docs/model-reports/qwen3-tts-17b.ja.md#model-report) | 着手中 · 変換検証済み・試聴／公開待ち | — | [ガイド・結果](docs/model-reports/qwen3-tts-17b.ja.md) |
| TeleOCR | 文書OCR | [—](docs/model-reports/teleocr.ja.md#model-report) | [—](docs/model-reports/teleocr.ja.md#model-report) | 着手中 · macOS CLIの固定評価。ネイティブデモと配布の受入は別途。 | — | [ガイド・結果](docs/model-reports/teleocr.ja.md) |
| MiniCPM-V 4.7 1B | 画像・動画の理解 | [—](docs/model-reports/minicpm-v47.ja.md#model-report) | [—](docs/model-reports/minicpm-v47.ja.md#model-report) | 対応予定 · 調査 | — | [ガイド・結果](docs/model-reports/minicpm-v47.ja.md) |
| Depth Anything 3 Small | 深度・カメラ姿勢 | [—](docs/model-reports/depth-anything3.ja.md#model-report) | [—](docs/model-reports/depth-anything3.ja.md#model-report) | 対応予定 · 調査 | — | [ガイド・結果](docs/model-reports/depth-anything3.ja.md) |
| LTX 2.5 | 動画生成 | [—](docs/model-reports/ltx25.ja.md#model-report) | [—](docs/model-reports/ltx25.ja.md#model-report) | 対応予定 · 調査 | — | [ガイド・結果](docs/model-reports/ltx25.ja.md) |
| Chronos-2 | 時系列予測 | [✅](docs/chronos2.ja.md#model-report) | [△](docs/chronos2.ja.md#model-report) | 公開済み · Modelsから取得できるFP32版を公開。MacでNYC・商品売上・CPU専用Seoul Bikeを確認。実iPhoneと本人受入は未確認。 | [Hugging Face](https://huggingface.co/okayuji/chronos-2-coreai-fp32) | [ガイド・結果](docs/chronos2.ja.md) |
| VoxCPM2 | 音声生成 | [✅](docs/model-reports/voxcpm2.ja.md#model-report) | [—](docs/model-reports/voxcpm2.ja.md#model-report) | 公開済み · FP16のbundleを公開し、MacのModelsから取得できる。Macのネイティブデモは自動の確認に合格。デモは、文と、別の欄に書く任意の声質と、seedを受け取り、ひらがなかカタカナを含む声質はMacの中で英語に翻訳してから生成する。この翻訳には、翻訳用の日本語と英語がMacに入っている必要がある。試聴と通常の画面の本人受入は2026-11-18に完了。2026-11-19に本人が、変更後の画面について「とてもいい感じでした！」と答えた。 | [Hugging Face](https://huggingface.co/okayuji/voxcpm2-coreai) | [ガイド・結果](docs/model-reports/voxcpm2.ja.md) |
<!-- model-catalog:end -->

iOSアプリは通常起動で**Models**を開き、7つのデモを各実行部へ接続しています。固定版のGLiNER2.5-multi FP32とEmbeddingGemma 2のFP16（既定）またはINT4/INT8 PTQはHugging Faceから匿名で取得し、Irodori FP32は既知のローカルフォルダを取り込みます。全ファイルの検査後に操作が有効になります。Irodoriでは文・seedの入力、明示生成、再生・停止、WAV保存を試せます。[iPhoneの導入・確認手順（英語）](docs/irodori/iphone.md#use-irodori-from-models)を参照してください。[従来の統合記録](docs/validation/ios-models-integration-20261018.md)と[Irodoriの検証記録（英語）](docs/irodori/managed-validation.md)では、ホスト検証と未完了の実機受入を区別しています。ローカルの診断実行とバンドルの一般公開は別の到達点です。

## カメラ探索デモ

探したい対象をテキストで指定し、入力を変えるだけで追加学習なしに探索対象を切り替えます。[EmbeddingGemma 2のカメラ探索デモをXで見る](https://x.com/oka_yuuji/status/2111307591586578612)。導入手順と制限は[iPhone向けガイド（英語）](docs/object-finder.md)を参照してください。

## はじめる

開発には**AppleシリコンのMac、Xcode 27、Metal Toolchain**が必要です。MacデモはmacOS 27、iPhoneデモは対応を確認したiOS 27の実機を使います。iOSシミュレータではCore AIを実行できません。モデルごとのメモリ要件と検証済み端末は各ガイドで確認してください。

```sh
git clone https://github.com/oka-yuji/coreai-samples.git
cd coreai-samples
```

音声入力アダプター用のRust/Cargoと、リポジトリ検査用のPython 3.9以降をインストールします。`CoreAISamples.xcodeproj` を開き、**CoreAISamples**と**My Mac**を選んで実行してください。このスキームはReleaseでビルドします。デバッグ用には**CoreAISamples-Debug**があります。Macではサイドバーのモデルの見出しから取得し、その節のデモを開きます。会話では上部のメニューから取得済みのQwenを選びます。TeleOCRは公開までローカルの取り込みを使います。重みはGitに含みません。

iPhone向けのビルド・署名、別アプリの音声デモは[アプリの導入手順（英語）](docs/demo-app.md#iphone-app)を参照してください。ビルド成功だけで、すべてのモデルがその端末に対応しているとは判断しません。

## 開発者向けガイド

- [モデルの共通検証と記録](docs/benchmarking.ja.md): 指標、計測計画、根拠の記録、表の自動生成。

- [Swift APIと言語生成ランタイム](docs/runtime.ja.md): 自分で変換する手順、CLI、対応する依頼、キャッシュと文脈、リポジトリ構成。
- [検証と計測](docs/verification.ja.md): ビルド・テスト、ランタイム比較、結果の計測条件。
- [デモアプリ（英語）](docs/demo-app.md): ビルド、ヘッドレス検証、画面確認、ログ。
- [変換ツール](Tools/Conversion/README.md)と[変換レシピ一覧](Tools/Conversion/generated/README.md)で、モデル別の準備、変換、検証の手順を確認できます（英語）。
- [モデル中心の仕様書](docs/specs/model-first-demo.html)、[iOSデザイン](docs/designs/model-first-ios.html)、[macOSデザイン](docs/designs/model-first-macos.html)、[機能画面デザイン](docs/designs/function-screens.html): 設計案と実装状況。HTMLはローカルのファイルをブラウザで開くと整形して読めます。

## 関連

- [coreml-llm-samples](https://github.com/oka-yuji/coreml-llm-samples) — Core ML版。macOS 26／iOS 26向け。

## ライセンス

コードはMITです。[LICENSE](LICENSE)を参照してください。モデルの重みにはそれぞれのライセンスが適用され、各ガイドとバンドルのライセンス・告知ファイルで確認できます。Qwen3.8 27B、Clef-Flash 9B、JEV-27Bは元モデルのApache License 2.0を引き継ぎ、各Hugging Faceリポジトリに `LICENSE` と `NOTICE.md` があります。GLiNER2.5-multiとEmbeddingGemma 2も元モデルのApache License 2.0を引き継ぎ、各バンドルに `LICENSE` と、`THIRD_PARTY_NOTICES.md`（GLiNER2.5-multi。エンコーダーとトークナイザーのmDeBERTaのMITライセンス表記を含む）または `MODEL_LICENSE.txt`（EmbeddingGemma 2）があります。
