# VoxCPM2

[トップ](../../README.ja.md) · [English](voxcpm2.md)

音声生成

OpenBMB VoxCPM2 の 6 つの FP32 の Core AI 資産は、記録した基準の範囲で元の部品と一致し、文章からの FP32 の生成を Python のホストで確かめました。アプリ用の bundle を 3 つ(FP32、FP16、`proj` だけ FP32 の FP16)作りました。Mac のアプリが使う FP16 の bundle は [okayuji/voxcpm2-coreai](https://huggingface.co/okayuji/voxcpm2-coreai) に公開し、アプリは Models からダウンロードして、ネイティブで音声を生成します([デモの使い方](../voxcpm2.ja.md))。2026-11-18 に本人が、Mac のアプリでダウンロード・生成・再生・保存ができたことを報告し、既定の構成を全部品 FP16 のままにしました([受け入れの記録](../validation/voxcpm2-mac-acceptance-20261118.md))。

この音声は、同じ重みを Core AI で実行したものです。モデルの内部の丸めの境目の近くの数値の差で、同じ seed でも参照の実装と生成の結果が変わる場合があります。

FP16 の資産を含む構成は、FP32 と別の軌道の音声になります。停止したパッチが FP32 と一致したのは 15 回中 10 回です。音質の点数の記録はありません。本人は、アプリで声に問題が無いと報告しました。

2026-12-06、再構築した参照FP32版をM5 Maxで実行した。公開音声2話者の各5秒・10秒から48 kHzのWAVを生成し、停止したパッチ数は元実装と一致した。話者の声の特徴と自然さは本人の試聴待ち。[再構築の検証記録](../validation/voxcpm2-reference-rebuild-20261206.json)

今後の検証対象はiPhone、ほかのMac構成、逐次再生、Neural Engine、8bit / 4bit、一般の文とseedでの挙動、音質の定量評価。

<!-- model-report:start -->
<a id="model-report"></a>

## 共通の検証サマリー

[計測プロトコル](../benchmarking.ja.md) · [元の記録](records/voxcpm2.json)

元の測定日・入力条件を保持しています。行ごとに異なるrunを使う場合があり、条件をそろえた速度比較ではありません。旧記録で不足する条件も明示します。未計測はゼロや合格を意味しません。

### デモ対応

| OS | 状態 | 確認した範囲・残る確認 | 根拠 |
|---|---|---|---|
| macos | ✅ | ModelsのFP16のbundleを使うMacのネイティブデモ。自動の確認は合格: Pythonのホストの記録とのSwiftのパイプラインの照合、本番の実行部のsmoke、Modelsへの取込、Modelsからサービスでの生成、公開先からの新しい取得。2026-11-18に本人が、通常のアプリでダウンロード・生成・再生・保存ができ、Irodoriはこれまでどおりで、声に問題が無いと報告し、既定の構成を全部品FP16のままにした。案内した手順には停止と声の説明つきの例文も含まれるが、回答はそれらを個別には挙げていない。2026-11-19に、mainで画面を変えた後(声質の欄を文の欄と分ける、seedの説明、ひらがなかカタカナを含む声質をMacの中で英語に翻訳、文の欄を固定の高さにして画面を縦にスクロール、サイドバーの間隔を詰める)、これらの確認を依頼したところ、本人は「とてもいい感じでした！」と答え、音声のトラックの無い36.8秒の画面の録画を示した。録画には、日本語の表示で、同梱の例文3つをそれぞれ選んで生成し再生する操作と、声質の欄・seedの欄とその説明が映っている。録画では、日本語の表示なのに、生成中と再生中の進行中の表示が英語で出ている(#612)。日本語で書いた声質、生成に使った文の中身、seedの変更、停止、保存、英語の表示、Irodoriは映っていない。報告と記録に無いもの: 採点した試聴、ほかの機種、長時間の連続利用。 | [E4](https://github.com/oka-yuji/coreai-samples/pull/589) · [E5](https://github.com/oka-yuji/coreai-samples/pull/590) · [E6](https://github.com/oka-yuji/coreai-samples/pull/591) · [E7](https://github.com/oka-yuji/coreai-samples/pull/592) · [E8](../validation/voxcpm2-download-20261118/README.md) · [E9](../validation/voxcpm2-mac-acceptance-20261118.md) |
| ios | — | ネイティブデモは未提供。Pythonのホストの結果はアプリの対応ではない。 | — |

### 性能と品質

| 指標 | 結果 | 集計・件数 | 条件と根拠 |
|---|---|---|---|
| バンドル・資産容量 | 9,349,325,520 B | single; n=1 | [E1](../validation/voxcpm2-conversion-20261117.md) · fp32のbundle。manifest・tokenizer・license・noticeを含む22ファイル。 |
| バンドル・資産容量 | 4,677,413,664 B | single; n=1 | [E1](../validation/voxcpm2-conversion-20261117.md) · fp16のbundle。22ファイル。FP16の結果は記録だけ。 |
| バンドル・資産容量 | 4,715,188,166 B | single; n=1 | [E1](../validation/voxcpm2-conversion-20261117.md) · fp16_proj32のbundle(projだけFP32)。22ファイル。FP16の結果は記録だけ。 |
| バンドル・資産容量 | 9,541,520,509 B | single; n=1 | [E10](../validation/voxcpm2-reference-rebuild-20261206.json) · 再構築した参照FP32の全25ファイル。 |
| 特殊化キャッシュ容量 | 未計測 | — | 未計測。特殊化のcacheの大きさは記録していない。 |
| 初回ロード（特殊化を含む） | 未計測 | — | 定義どおりには未計測。メモリの計測のロード時間(fp32 7.07秒、fp16 3.40秒)は特殊化のcacheの状態を制御していない。 |
| 特殊化済みキャッシュからのロード | 未計測 | — | 定義どおりには未計測。メモリの計測のロード時間は特殊化のcacheの状態を制御していない。 |
| 要求・パイプライン完了時間 | 7.81934967 s | single; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp32。新しいプロセスで最初のlongの生成(音声16.8秒)。7.07秒のロードを除く。 |
| 要求・パイプライン完了時間 | 5.10555254 s | single; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp16。新しいプロセスで最初のlongの生成(音声16.8秒)。3.40秒のロードを除く。 |
| ピークRSS | 22,462,464,000 B | max; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp32。プロセスの生涯の最大常駐(getrusage)。ファイルにmapした重みのページを含む。Pythonのホストで、アプリのメモリではない。 |
| ピークRSS | 11,290,116,096 B | max; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp16。プロセスの生涯の最大常駐(getrusage)。Pythonのホストで、アプリのメモリではない。 |
| ピークphysical footprint | 842,347,816 B | max; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp32。カーネルが記録したプロセスの生涯の最大physical footprint。Pythonのホストで、アプリのメモリではない。 |
| ピークphysical footprint | 662,626,224 B | max; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp16。カーネルが記録したプロセスの生涯の最大physical footprint。Pythonのホストで、アプリのメモリではない。 |
| 推論中の常駐メモリ | 16,731,029,504 B | single; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp32。資産を保持したまま生成の後に採取した常駐サイズ。 |
| 推論中の常駐メモリ | 8,580,218,880 B | single; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp16。資産を保持したまま生成の後に採取した常駐サイズ。 |
| 解放後メモリの基準との差 | 670,462,648 B | single; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp32。部品を閉じた後のphysical footprintからロード前を引いた値。その時点でシステムのwiredは減っていない(根拠を参照)。 |
| 解放後メモリの基準との差 | 533,831,024 B | single; n=1 | [E3](../validation/voxcpm2-conversion-20261117.md) · fp16。部品を閉じた後のphysical footprintからロード前を引いた値。その時点でシステムのwiredは減っていない(根拠を参照)。 |
| 課題達成率 | 未計測 | — | 未計測。用途の品質の評価セットはない。 |
| 参照との誤差（定義は根拠参照） | 4.62576051e-06 error | max; n=2151 | [E1](../validation/voxcpm2-conversion-20261117.md) · FP32の部品の最大誤差(最大絶対誤差/参照の最大絶対値)、dit.main。proj.fuseは分類で判定(一致233・境界整合1・不合格0)。nはdit.mainの呼び出し数。 |
| 参照との誤差（定義は根拠参照） | 3.04334664e-06 error | max; n=4 | [E10](../validation/voxcpm2-reference-rebuild-20261206.json) · 各条件の最大絶対誤差を元の特徴量の絶対値の最大で正規化し、4条件の最大値を記録。 |
| 停止受付から完了までの時間 | 未計測 | — | 定義どおりには未計測。生成の後の待機中の停止を1回だけ測った(ダウンロードの確認)。生成の途中の停止は測っていない。 |
| 再生可能な最初の音声までの時間 | 未計測 | — | 未計測。Pythonのホストもアプリも逐次に再生せず、アプリは生成の全体が終わってから音声を返す。 |
| RTF（生成時間／音声長） | 0.455897562 ratio | median; n=15 | [E2](../validation/voxcpm2-conversion-20261117.md) · fp32。音声1秒あたりの生成秒数。warm-up 1回の後。ロードと保存を除く。 |
| RTF（生成時間／音声長） | 0.294079473 ratio | median; n=15 | [E2](../validation/voxcpm2-conversion-20261117.md) · fp16。同上。FP32と別の軌道の音声。 |
| RTF（生成時間／音声長） | 0.294309107 ratio | median; n=15 | [E2](../validation/voxcpm2-conversion-20261117.md) · fp16_proj32。同上。FP32と別の軌道の音声。 |
| 文字誤り率CER | 未計測 | — | 未計測。音声認識による評価はしていない。 |
| 人による品質評点（採点基準を固定） | 未計測 | — | 未計測。採点基準を固定した試聴の評点の記録は無い。2026-11-18の本人の報告に点数は無い。 |

### 検証した範囲

| 確認項目 | 状態 | 対象範囲・残る確認 | 根拠 |
|---|---|---|---|
| 変換・参照との一致 | 合格（記載範囲） | FP32の部品、置き換え3パッチでの5文のFP32の生成、FP32のbundleの再照合が合格。FP16は記録だけ。2026-11-18の本人のアプリでの試聴の報告は、参照との照合の記録ではない。 | [E1](../validation/voxcpm2-conversion-20261117.md) · [E10](../validation/voxcpm2-reference-rebuild-20261206.json) |
| 用途の品質 | 未計測 | 採点した品質の評価の記録は無い。2026-11-18に本人が、アプリで音声に問題が無いと報告し、既定の構成を全部品FP16のままにした。報告に点数は無い。 | — |
| 連続利用・資源解放 | 未計測 | 実モデルでの解放と読み直しは実行部で確認した(#590)。Modelsのサービスの通し(#592)は、生成の後に利用を終えてleaseを返しただけ。アプリでの連続利用は未計測。 再構築した参照FP32の実行部では、失敗と取消を注入した後の再生成も成功した。 | [E10](../validation/voxcpm2-reference-rebuild-20261206.json) |
| 停止・再試行・回復 | 合格（記載範囲） | 参照FP32の実Runtimeで、参照エンコーダー完了直後に失敗と取消を各1回注入した。どちらも音声を返さず終了し、モデルを読み直した次の生成は成功した。3世代すべての解放を確認。旧版のCPU試験と待機中の停止は #590・#592 に記録した。取消の所要時間、GPU演算中の割込み、参照版の画面からの停止は未計測。 | [E10](../validation/voxcpm2-reference-rebuild-20261206.json) |

### 根拠と測定条件

| 根拠 | 日付・記録区分・経路 | 機種・OS・ツール | 入力と記録済みの条件 |
|---|---|---|---|
| [E1](../validation/voxcpm2-conversion-20261117.md) | 2026-11-17 / legacy / conversion | Apple M5 Max / 137438953472 B RAM / macOS 27.2.1 (26B131) / Xcode 27.2 (27B52); Python 3.11.9; torch 2.9.0; transformers 4.57.3; coreai-core 1.0.0b3; coreai-torch 0.4.3 | 固定の5文・seed 1708。合否に使う部品の照合3,934件、文章からのFP32の生成(置き換えは各文1パッチ以下、239中3)、デバッグ情報を除いたFP32のbundleでの同じ照合。アプリではなくPythonのホストだけ。 · variant=fp32 bundle; backend=Python Core AI host, GPU-preferred specialization; compute units not profiled; route=VoxCPM2 recipe: original FP32 CPU reference -> component comparisons -> FP32 generation from text -> debug-information removal -> FP32 bundle re-check; source_revision=7936080b41163874f38610f46f438e2c0757f9fd; artifact_revision=f771b72d2b18eb01b0a832cadee4bfff37ca7c76a3627defbf1f868d158d70e8; batch_size=1; concurrency=1; 未記録: code_revision, warmups, power, thermal, plan_sha256 |
| [E2](../validation/voxcpm2-conversion-20261117.md) | 2026-11-17 / legacy / diagnostic | Apple M5 Max / 137438953472 B RAM / macOS 27.2.1 (26B131) / Xcode 27.2 (27B52); Python 3.11.9; torch 2.9.0; transformers 4.57.3; coreai-core 1.0.0b3; coreai-torch 0.4.3 | 構成ごとに5文×seed 1708〜1710。各生成は同じworkerでのwarm-up 1回の後に計時。load average 4.1〜6.1。合否なしの記録。bundleはデバッグ情報を除いた同じprogram。 · variant=fp32, fp16 and fp16_proj32 configurations; backend=Python Core AI host, GPU-preferred specialization; compute units not profiled; route=VoxCPM2 recipe synthesis_compare: exported assets, one worker process per generation; source_revision=7936080b41163874f38610f46f438e2c0757f9fd; batch_size=1; concurrency=1; warmups=1; 未記録: artifact_revision, code_revision, power, thermal, plan_sha256 |
| [E3](../validation/voxcpm2-conversion-20261117.md) | 2026-11-17 / legacy / diagnostic | Apple M5 Max / 137438953472 B RAM / macOS 27.2.1 (26B131) / Xcode 27.2 (27B52); Python 3.11.9; torch 2.9.0; transformers 4.57.3; coreai-core 1.0.0b3; coreai-torch 0.4.3 | 文long(97 token、105パッチ、音声16.8秒)、seed 1708、プロセスで最初の生成。ロードの前後、生成の後、解放の後にプロセスのメモリを、リポジトリの外の1回限りのスクリプトで採取。合否なしの記録で、アプリのメモリではない。 · variant=fp32 and fp16 bundles; backend=Python Core AI host, GPU-preferred specialization; compute units not profiled; route=One new Python process per bundle: load -> one generation of long -> release, under the shared heavy-job lock; source_revision=7936080b41163874f38610f46f438e2c0757f9fd; artifact_revision=bundles of 20261116T204724-264d1994 (same main.mlirb and main.hash as the current fp32 and fp16 bundles); batch_size=1; concurrency=1; warmups=0; 未記録: code_revision, power, thermal, plan_sha256 |
| [E4](https://github.com/oka-yuji/coreai-samples/pull/589) | 2026-11-17 / legacy / diagnostic | M5 Max / 未記録 / 未記録 | 固定の5文。FP32で、呼び出しごとの照合3,590件はすべてビット一致。記録の潜在を毎パッチ与えた通しは、dit_hidden・停止のlogits・音声がビット一致、解法の潜在の差は最大1.92e-5、停止したパッチは5文とも一致。自走の結果は記録だけ。3構成の15回の生成で、標本数はパッチ数×7680と合い、非有限値なし。Swiftのパッケージの試験で、アプリではない。 · variant=FP32 for the comparisons; fp32, fp16 and fp16_proj32 for generation; backend=GPU preference; route=VoxCPMNativeTests: per-call comparison with the recorded inputs, a pass fed with the recorded latent each patch, and free-running generation with seed 1708; 未記録: os, toolchain, source_revision, artifact_revision, code_revision, batch_size, concurrency, warmups, power, thermal, plan_sha256 |
| [E5](https://github.com/oka-yuji/coreai-samples/pull/590) | 2026-11-17 / legacy / diagnostic | M5 Max / 未記録 / 未記録 | seed 1708。音声2.40秒と5.44秒の文。3構成とも合格。資産の読み込みは初回と解放の後。解放の前→後のプロセスのRSSは、fp32で16.49→0.21 GB、fp16で8.35→0.20 GB、fp16_proj32で8.42→0.21 GB。読み直した後のWAVは最初の生成とバイト単位で同じ。releaseのSwiftのパッケージの試験で、アプリではない。 · variant=fp32, fp16 and fp16_proj32; backend=GPU preference; route=VoxCPMRuntimeNativeTests: open -> generate -> generate another sentence -> release -> generate the same sentence -> release; 未記録: os, toolchain, source_revision, artifact_revision, code_revision, batch_size, concurrency, warmups, power, thermal, plan_sha256 |
| [E6](https://github.com/oka-yuji/coreai-samples/pull/591) | 2026-11-17 / legacy / diagnostic | M5 Max / 未記録 / 未記録 | 22ファイル・4,677,413,664 B。コピー1.7〜2.4秒、昇格1.5〜1.7秒、全量の再検査1.5〜1.7秒。元のhashは不変。lease中の削除は拒否。検査済みの複製の鍵を変えた後、開く→生成→解放→再生成が合格し、音声はバイト単位で同じ(fp16だけ)。Swiftのパッケージの試験で、アプリではない。 · variant=All-FP16 bundle; two other configurations only as rejected inputs; route=VoxCPMImportTests.knownBundle: import of the real bundle into Models (copy, full inspection, ready, deletion refused while in use, deletion after release, rejection of other configurations and four damaged copies); then VoxCPMRuntimeNativeTests with the new verified-copy key; 未記録: os, toolchain, backend, source_revision, artifact_revision, code_revision, batch_size, concurrency, warmups, power, thermal, plan_sha256 |
| [E7](https://github.com/oka-yuji/coreai-samples/pull/592) | 2026-11-17 / legacy / diagnostic | M5 Max / 未記録 / 未記録 | 22ファイル・4,677,413,664 Bの取込は3.62秒、全hashの検査を含む開くは1.83秒。例文3つで、資産の読み込みを含む6.42秒で2.40秒の音声、1.51秒で5.44秒、1.49秒で5.28秒。WAVは48 kHz・mono・Float32。leaseは0→1→1→0。元のhashは不変。releaseのSwiftのパッケージの試験で、アプリの画面ではなく、再生も試聴もしていない。 · variant=All-FP16 bundle; route=VoxCPMMacIntegrationTests: import into a temporary Models area -> usage lease -> open through the same store path as the screen -> three examples -> stop -> lease return; 未記録: os, toolchain, backend, source_revision, artifact_revision, code_revision, batch_size, concurrency, warmups, power, thermal, plan_sha256 |
| [E8](../validation/voxcpm2-download-20261118/README.md) | 2026-11-18 / legacy / diagnostic | Apple M5 Max / 137438953472 B RAM / macOS 27.2.1 (26B131) / Xcode 27.2 (27B52); Swift 6.4.2; release package tests | okayuji/voxcpm2-coreaiのfp16/へのheaderの無い22件の取得がすべてHTTP 200で、4,677,413,664 Bを移行候補の無い新しい一時のモデルの領域へ取得。ダウンロード145.8秒・検査1.52秒(通信に依存し、性能の計測ではない)。例文1つで、資産の読み込みを含む5.40秒で2.40秒の音声。leaseは0→1→1→0、その後に削除。アプリの画面・再生・試聴はしていない。 · variant=fp16; backend=Swift Core AI, GPU preference; actual delegate not profiled; route=Fresh Models download without credentials from the pinned revision into a temporary model library -> full inspection -> usage lease -> production speech store and service -> one example -> stop -> lease release -> deletion; source_revision=7936080b41163874f38610f46f438e2c0757f9fd; artifact_revision=afe11d61de9dd7c3609140aa040b777ef77b2555; batch_size=1; concurrency=1; warmups=0; 未記録: code_revision, power, thermal, plan_sha256 |
| [E9](../validation/voxcpm2-mac-acceptance-20261118.md) | 2026-11-18 / legacy / native_app | Apple M5 Max (Mac17,6) / macOS 27.2.1 (26B131) / 未記録 | 2026-11-18の本人の報告(通常のMacのアプリでの手動の確認): ダウンロード・生成・再生・保存ができた。Irodoriはこれまでどおり。声に問題なし。既定は全部品FP16のまま。事前に案内した手順には声の説明つきの例文と停止も含まれるが、回答はそれらを個別には挙げていない。後から観測したこと: Macのアプリのモデルの領域は、FP16の資産(VoxCPM2では唯一の行)を、ここに記した上流の版とともに04:54 UTCに記録した。この行はダウンロードと取込で同じで、その時刻は確認の時刻として記録されたものではない(確認の時刻は記録が無い)。モデルの領域が資産を記録した時点で、リポジトリの作業ツリーはmainのc90a4aaだった。アプリのビルドと起動の方法は観測していない。機種とOSはそのMacのもの。確認がそのMacで、この構成(その版のアプリが使う唯一の構成)で行われたことは、この行からの推定。その版のアプリの設定は、公開先okayuji/voxcpm2-coreaiの固定のrevision afe11d61de9dd7c3609140aa040b777ef77b2555のfp16/を指す。モデルの領域が記録する版はmanifestのSHA-256で、配布元のコミットは記録しない。本人の取得に使われた配布元のコミットは観測していない。文・seed・回数・時間は記録していない。報告に試聴の点数や性能の計測は無い。 · variant=fp16; route=Normal Mac app, as reported by the owner: download -> generation -> playback -> save; Irodori as before; source_revision=7936080b41163874f38610f46f438e2c0757f9fd; 未記録: toolchain, backend, artifact_revision, code_revision, batch_size, concurrency, warmups, power, thermal, plan_sha256 |
| [E10](../validation/voxcpm2-reference-rebuild-20261206.json) | 2026-12-06 / standard / diagnostic | Apple M5 Max / 137438953472 B RAM / macOS 27.2.1 (26B131) / Xcode 27.2; Swift 6.4.2; Python 3.11.9; torch 2.9.0; coreai-core 1.0.0b3; coreai-torch 0.4.3 | 公開CC0の2話者を各5秒・10秒で比較。元のPyTorchエンコーダー48,640値を照合し、seed 1708で参照なしを含む5条件の48 kHz WAVを生成。空のModelsで全25ファイルの取込と検査を実施。 · variant=reference_fp32, 7 assets; backend=Swift Core AI runtime, requested GPU-preferred specialization; actual compute units unprofiled; route=VoxCPMReferenceNativeTests.packagedEncoder, VoxCPMReferenceMacImportNativeTests.realLocalImport and VoxCPMReferenceWorkflowNativeTests.generateAndRecover; source_revision=7936080b41163874f38610f46f438e2c0757f9fd; artifact_revision=d60f77283fb4d9f00d1f3f2aa249b389e76e02548c76f6af340502dfe8af6a9d; code_revision=451b00992f145918d85806d4e902af60632d9257; batch_size=1; concurrency=1; warmups=0; power=AC power on the host; power draw not sampled; thermal=Thermal state was not sampled during the model run |

### 導入・制限・進捗

- [#573](https://github.com/oka-yuji/coreai-samples/issues/573)

- [変換手順](../../Tools/Conversion/recipes/voxcpm2/README.md)

- [変換とbundleの検証記録](../validation/voxcpm2-conversion-20261117.md)
<!-- model-report:end -->
