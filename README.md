# KRW Engine

非脱獄 iOS 27 向けの汎用チートエンジン（H5GG ライクなメモリエディタ / モッドエンジン）v0.6。
H5GG の JB 版が dylib インジェクションで行っていることを、[Terminus](https://github.com/Revealer-team/Terminus)
の kernel R/W で非 JB のまま実現する「H5GG 外部版」。GPL-3.0（上流 Terminus の license / credits を保持）。
UI は [H5GG](https://github.com/H5GG/H5GG)（MIT, Copyright (c) 2023 RootHide）の HTML5 UI と
`h5gg.*` JS API 契約をそのまま活かし、ネイティブ層だけを WKWebView シェル + Terminus バックエンドに
差し替えている。

- Bundle ID: `com.shafuneko.krwengine`
- アプリ名: `KRW Engine`（product: `KRWEngine`）
- Deployment target: iOS 16.0 / `ARCHS = arm64e`
- 対応想定: iOS 27.0–27.2.1 の ANE primitive（上流 Terminus と同じ）。iPhone 18,3 / 24B156 は上流の
  ハードウェア検証済みリストには無いが、上流は実行時導出方式なので動く想定（**実機未検証**、後述）。

## v0.3 での修正（実機ログ起点）

- 実機ログで Terminus exploit 自体は成功（KASLR slide/base 復旧、socket carrier、Duo layout、
  allproc 369–371 件）していたが、v0.1 の pm 読み出しが
  `pmap root is invalid raw=0xfffffdf137133800 pa=0x0000010145243800` で失敗していた。
  42-bit wide-VA + MTE では root VA に top-byte tag / aperture 表現と下位オフセットが入り、
  root PA も 16 KiB アラインでない生値になるため、v0.1 の「root VA/PA は 16 KiB アライン」検証が
  誤って弾いていた。
- v0.3 で pmap walk を lara-f2 相当に修正: root VA の 42-bit タグ保持正規化、raw root PA の
  PTOV/aperture 変換（下位オフセット保持）と page-align 版の複数候補、L1 インデックス mask
  `0x3f` / `0x07` の両方の試行、成功ペアのキャッシュ。次段テーブルも PA→aperture VA 変換経由で読む。
- kernel_task (pid 0) は対象外として、H5GG のプロセス一覧から除外し、MCP attach / pm_read /
  regions は「kernel_task はユーザ pmap を持たない」と明確に返すようにした。
- オフラインのモック page table による単体テスト（`_tools/pm_walk_test.c`）を追加し、
  GitHub Actions で Xcode ビルド前に実行する。

## v0.4 での追加（HUD オーバーレイ + バックグラウンド keep-alive + MCP hud_*）

- **`h5gg.hud.*` をネイティブ実装**（`hud_stage.c` / `hud_engine.m` / `duo_milestone.m`）。
  - `enable(bool)` / `ready()` / `clear()` / `box(x,y,w,h,color,thickness?)` /
    `text(x,y,text,color,size?)` / `line(x1,y1,x2,y2,color,thickness?)` / `commit()` /
    `startLoop(fn,ms)` / `stopLoop(id)` を契約どおり提供（`#RRGGBB` / `#RRGGBBAA`、既定 thickness 1.5、
    既定 size 12、NaN/Infinity/不正色/非正 w,h は例外を投げずドロップ、text は UTF-8 で 256 bytes に
    コードポイント境界で切り詰め、ボックス 192・テキスト 128・ライン 128・合計 512 上限）。
  - `clear/box/text/line` は **ホスト側ステージングのみ**（RemoteCall なし）。`commit` で初めて
    SpringBoard に 1 回の Duo RemoteCall セッションを実行し、プール済み UIView / UILabel の
    変更プロパティだけを送る（同一内容の再送・未変更スロットは送らない。前フレームの余剰スロットは
    hide）。
  - 描画先は専用の **AXUIPassiveWindow**（accessibilityIdentifier `KRWEngineHud`、windowLevel 1000000、
    userInteractionEnabled=NO、複数タッチ/排他タッチ OFF、背景クリア）。EXIT ボタンは別の
    interactive UIWindow（`KRWEngineHudExit`、windowLevel 1000001、frame {0,80,80,80}、80×80 の
    UIButton、タップで `[UIApplication sharedApplication] terminateWithSuccess`）。既存の
    v0.1 オーバーレイ（`KRWEngineOverlay` / `KRWEngineExit`）とはタグを分けて独立。
  - ボックスの枠線は UIView.layer の borderColor/borderWidth、テキストは UILabel（左上を frame origin、
    numberOfLines 1、systemFontOfSize）、ラインは UIView 背景（水平/垂直は frame、斜線は
    bounds+center+transform を KVC+NSValue で設定）。任意色は US 側で RGBA 成分を spill し
    `CGColorSpaceCreateDeviceRGB` + `CGColorCreate` + `[UIColor colorWithCGColor:]` で生成して
    SpringBoard 内にキャッシュ。
  - `startLoop(fn, ms)` は WKWebView の `setInterval` ではなく **GCD タイマー**が約 ms ごとに
    `window.__krwHudLoopFns[id]()` を `evaluateJavaScript` で呼ぶ（前回コールバック完了まで次 tick を
    skip するバックプレッシャ付き、ms は 8–10000 にクランプ、既定 33ms）。`stopLoop(id)` はタイマーを
    cancel（未登録 ID も no-op で例外なし）。JS 側で ID（`native-N`）を発行し、ネイティブが
    登録/停止を管理。
  - `h5gg.hud.getSize()` も追加（`{width,height}` 画面 pt。契約外の補助）。
  - 注意: commit ごとに worker I/O 接続 + Duo RemoteCall セッションを 1 回張るため、実機での
    フレームレート・レイテンシは未検証。ステージング/差分更新で RemoteCall 回数は最小化しているが、
    高 fps が必要な場合は persistent session 化などの追加最適化が必要になる可能性がある。
  - タッチ貫通は AXUIPassiveWindow（実機で `_ignoresHitTest=1` 確認済み）に依存し、v0.1 で
    使っていない私有 setter の `respondsToSelector:` 呼び出しはセレクタ翻訳リスクを避けるため
    行っていない（`hud_status` の `ignoresHitTest:true` はこの前提）。
- **バックグラウンド keep-alive**（Settings → Background keep-alive）:
  - ON: `UIBackgroundModes = [audio]`、`AVAudioSession` category `.playback` + `.mixWithOthers`、
    無音 WAV を `AVAudioPlayer`（numberOfLoops=-1, volume 0）でループ再生し、背景（ゲーム前面）でも
    KRW・WKWebView JS ループ・HUD 更新・MCP サーバを維持する。設定シートと Log に状態を表示。
  - OFF（既定）: 従来どおり背景遷移で MCP 停止 → HUD ループ停止 → KRW deinit（安全側）。
  - 注意: 背景時の WKWebView（WebContent プロセス）の `evaluateJavaScript` 実行継続・音声セッションの
    挙動・watchdog/省電力影響は実機未検証。バックグラウンドでアプリを強制終了した場合の KRW 状態も
    未検証（`applicationWillTerminate` で cleanup を試みる）。
- **MCP hud_* ツール**（`hud_enable` / `hud_disable` / `hud_ready` / `hud_clear` / `hud_box` /
  `hud_text` / `hud_line` / `hud_commit` / `hud_status` / `hud_start_loop` / `hud_stop_loop`）。
  `hud_start_loop` はネイティブタイマーでテストパターン（中央十字・移動ボックス・HP バー・テキスト・
  斜線）を commit する（`ms` 既定 500）。`hud_stop_loop` は `id` 省略で全ループ停止。
- ホスト単体テスト `_tools/hud_stage_test.c`（色パース、引数検証/ドロップ、既定値、UTF-8 境界、
  水平/垂直/斜線 geometry、キャップ）を追加し、GitHub Actions で Xcode ビルド前に実行。

## v0.5 での変更（GlobalView 相当: SpringBoard オーバーレイの H5GG アイコン + HTML モッドメニュー）

オーナー指摘（v0.4 実機: in-app の H5GG UI が拡大表示される / 小さなアイコンをオーバーレイで
期待）と方針修正（アイコンでアプリを前面化するのではなく、元 H5GG GlobalView と同じく
**アイコンと HTML モッドメニューを両方 SpringBoard オーバーレイに出してゲーム上で開閉**）に
対応したもの。アイコン→アプリ前面化は実装していない。

- **SpringBoard 上の 3 種の窓**（すべて RemoteCall、タッチ貫通は HUD のみ）:
  - HUD: `AXUIPassiveWindow`（既存、`KRWEngineHud`、level 1000000、userInteractionEnabled=NO、
    タッチ貫通、commit でプール UIView を差分更新）。
  - **メニュー窓**: 通常 `UIWindow`（`KRWEngineMenu`、level 1000001、370×420pt 中央（v0.6 既定）、
    初期 hidden）。中身は SpringBoard 内で生成した `WKWebView`
    （無ければ `WebKit.framework` を dlopen、それでも失敗時は `UIWebView` フォールバック）で
    `http://127.0.0.1:<port>/ui/index.html` を表示。H5GG `Index.html` + jQuery を配信し、
    overlay 用 `h5gg` shim を注入。
  - **アイコン窓**: 通常 `UIWindow`（`KRWEngineIcon`、level 1000002、56×56pt、右端中央（v0.6 既定）、
    初期表示 ON）。中身は別 `WKWebView`/`UIWebView` で `/ui/icon.html`（丸角 H5 ボタン）。
    タップすると sync XHR で `POST /h5gg {"cmd":"h5gg.overlay.toggleMenu"}` →
    アプリが RemoteCall でメニュー窓の `setHidden:` を反転（**アイコンのタップで respring しない**。
    EXIT は従来どおり左上 `KRWEngineHudExit` 80×80、`terminateWithSuccess`）。
  - WebView が SpringBoard で作れない場合はログに probe 結果（WKWebView / dlopen /
    WKWebViewConfiguration / UIWebView）を残し、アイコンはプレーンな H5 ボタン（タップ不動作）に
    フォールバック。メニュー窓は作成失敗をログして HUD/アイコンのみ継続。
  - 窓は `accessibilityIdentifier` でスキャンして再利用（再 enable / 再起動後の同一ブートでも
    idempotent）。メニューは初期 hidden、HUD disable で HUD+EXIT+メニューを hide（アイコンは残す）、
    アイコン hide でアイコン+メニューを hide。
- **ローカル HTTP サーバ（KREMCPServer を共用、既定 8765）**:
  - overlay 有効化時にサーバが停止していれば自動起動（8765、既に MCP が別ポートで動作中ならその
    ポート）。`/ui/*` と `/h5gg*` は **ループバック（127.0.0.1 / ::1）からのみ**受け付け、MCP の
    Bearer トークンは不要（外部 LAN からは 403）。`/mcp` は従来どおりトークン必須。
  - `GET /ui/index.html` … H5GG `Index.html`（jQuery をインライン化、overlay shim を head に注入）。
  - `GET /ui/icon.html` … 56×56 アイコン HTML（タップで `toggleMenu`）。
  - `GET /ui/assets/<name>` … www/バンドルのアセット。
  - `GET /ui/script?name=<file>` … `Documents/scripts` → `Documents/www` → `Documents` の
    `.js`/`.html`（ファイル名検証済み）を配信。overlay shim の `h5gg.getLocalScripts()` は
    `path` を `http://127.0.0.1:<port>/ui/script?name=...` に書き換えるため、H5GG Index の
    「加载脚本」から `Documents/scripts` の mod JS/HTML を SpringBoard WebView に読み込める
    （MCP `save_script` で保存したスクリプトもここに現れる）。
  - `POST /h5gg` … JSON `{cmd:"h5gg.<name>", args:[...]}` を `KREH5GGHandlePrompt` に渡し、
    既存の H5GG エンジン（検索・読み書き・範囲・プロセス・hud.*・overlay.*）の結果を JSON で返す。
  - `GET/POST /h5gg/toggleMenu` … メニュー開閉の直接エンドポイント。
  - ログ: `[overlay-http] GET /ui/index.html ...` / `[overlay-http] POST /h5gg cmd=... -> ...`
    （コマンド/URL ごとに最初の 2 回 + 100 回ごと）、ページ内 JS のログ・alert は
    `h5gg.overlayLog` → `[overlay-ui] ...` として Log と `get_logs` に出る。
- **overlay 用 `h5gg` shim**（`mcp_server.m` の `kKREOverlayShimScript`）:
  - sync XHR で `/h5gg` を叩き、`h5gg.require/setFloatTolerance/searchNumber/searchNearby/getValue/
    setValue/editAll/getResults/getResultsCount/clearResults/getRangesList/getProcList/setTargetProc/
    getLocalScripts/hud.*/overlay.*` を提供。read-only 既定・write オプトインの規則は in-app と同一
    （`setValue`/`editAll`/`hud` と書込みは `KREWriteAccessEnabled()` で拒否）。
  - レガシー H5GG UI 関数 `setWindowVisible(v)`（メニュー開閉）、`setWindowRect`（ログのみ）、
    `setWindowDrag`/`setWindowTouch`/`setButtonImage`/`setButtonAction`/`setLayoutAction`/
    `closeMenu`/`setFloatButton`/`setFloatWindow` を用意。`hud.startLoop` は overlay ページでは
    `null` を返し、既存オーバーレイ JS は `setInterval` にフォールバック（SpringBoard は常に前面
    プロセスなので WebView タイマーが動く想定。実機未検証）。`window.alert/confirm/prompt` は
    ブロックしないようログ化。
- **設定と自動表示**: Settings に「Floating H5 icon + H5GG menu」トグル（既定 ON）。
  Run Exploit 成功後に自動でアイコン+メニュー窓を作成・表示する（HUD/EXIT は `h5gg.hud.enable` /
  MCP `hud_enable` 時、または既存 Settings の overlay トグル ON 時にも作成）。OFF でアイコン+
  メニューを hide。
- **バックグラウンド keep-alive との関係**: ゲームを前面にしたまま overlay メニュー/検索/HUD を
  使うには Settings の Background keep-alive を ON にしておく必要がある（音声バックグラウンドで
  アプリが動き続け、127.0.0.1 HTTP サーバ・RemoteCall・WebView メニュー/アイコンが応答し続ける）。
  OFF の場合は背景遷移でサーバ・HUD ループ・KRW を停止するため、SpringBoard の窓は残っても
  メニュー/アイコンは inert になる。ログに
  `[keepalive] background: keeping KRW/overlay server/WebView menu+icon alive; ... server=1 ...`、
  `[keepalive] foreground: ...`、`[hud] JS loop <id> tick=N bg=1 result=...` を追加。
- **HUD が Home/他アプリ上で見えるかの解析ログ**: `AXUIPassiveWindow` 作成時に
  `RC DUO HUD create HUD window=0x... scene=0x... class=AXUIPassiveWindow level=1000000`、
  enable 時に実際の `isHidden` を読んで
  `RC DUO HUD action=enable hud=0x... hidden=0 exit=0x... hidden=0 icon=0x... hidden=0 menu=0x... hidden=1 ...`、
  初回 commit 時に `RC DUO HUD commit hud=0x... hidden=0 scene=0x... level=1000000 boxes=...`、
  menu toggle 時に `RC DUO HUD action=menu-toggle menu=0x... hidden=1->0 level=1000001 ...` を記録。
  HUD 窓は enable 時に画面全体 frame `{0,0,screenW,screenH}`、`userInteractionEnabled=NO`、
  `multipleTouchEnabled=NO`、`exclusiveTouch=NO`、背景クリアを明示設定する（v0.4 は
  initWithWindowScene 任せで frame 未設定だったため、明示 frame 設定を追加）。
  `RC DUO HUD webview kind=WKWebView|UIWebView ... url=...` と `[overlay-http]` ログで
  SpringBoard WebView の生成・読み込み・h5gg 疎通を追える。
- **in-app H5GG HTML の見た目修正**: `web_shell.m` で `html{zoom:1.2}` を 1 に戻し、
  HTML を中央寄せの 392×660 CSS px パネル（角丸 14、影、暗色背景 #0b0d12）に再スタイル、
  `webView.pageZoom=0.88`、scrollView の bounce/インセット調整を実施。カスタム
  `load_html`/`load_url` ページは pageZoom=1.0 の全画面表示に戻す。in-app WKWebView は設定/ログ
  およびフォールバック用で、メインのメニューはオーバーレイ側。


## v0.6 での変更（オーナー確定 UI 仕様）

v0.5 の SpringBoard オーバーレイ（アイコン + HTML モッドメニュー）を維持したうえで、
アプリ UI を簡素化し、アイコンの長押し確認メニュー・レイアウト設定・自動アタッチ等を追加。

- **アプリ内メイン画面（起動時）**:
  - 中央に大きめの **Run Exploit** ボタン 1 つ。状態は Idle / Running（KASLR → ANE → carrier の
    段階表示）/ Ready / Failed（段階 + エラー全文をコピー可）を明示。
  - Ready 後は kernel slide / kernel base / carrier / 対象プロセス（auto-attach 結果）/
    keep-alive ON/OFF / overlay ON/OFF / MCP URL を表示し、
    「Overlay 再起動（アイコン再表示）」「Stop / クリーンアップ」ボタンとヒント
    「ホームに戻ると画面上にアイコンが出ます」を表示。
  - 下部に折りたたみ可能なログ（直近 100 行、コピー / ShareLink / Clear、`Documents/krw-engine.log`）。
  - Exploit 開始時に keep-alive をデフォルト ON で自動起動（Settings で OFF 可）。
  - in-app の H5GG HTML はメイン画面から外し、MCP `eval_js` / `load_html` 互換のための
    1×1 非表示 WKWebView と、Settings → Debug の「In-app H5GG Web UI (debug fallback)」に移動。
- **設定画面（エンジン設定のみ、チート個別設定は H5GG HTML メニュー側）**:
  - Target process: auto-attach（既定 ON、前回選択を `KRWLastAttachPid/Name` で記憶、ゲーム名ヒント →
    非デーモン高 PID の順で自動選択）＋手動選択（`ProcessPickerView`、検索・更新・チェック表示）。
  - Memory: READ-ONLY 既定表示 + 「Allow memory writes (opt-in)」トグル（書込み時 readback セルフテスト）。
  - Background keep-alive（既定 ON、無音 AVAudioSession playback + mixWithOthers）。
  - Overlay: アイコン表示 ON/OFF、アイコン初期位置（右端中央 既定 / 左端中央 / 右上 / 左上）、
    メニュー初期サイズ（370×420 既定 / 370×600 / 340×460）、メニュー初期位置（中央 既定 / 上寄せ /
    下寄せ / 左上 / 右上）、「Overlay 再起動（アイコン再表示）」。変更は既存アイコン/メニュー窓の
    frame にも即時反映。
  - MCP サーバ: ON/OFF、ポート、トークン/URL 表示・コピー、URL の **QR コード**（CoreImage
    CIQRCodeGenerator）。
  - Scripts: `Documents/scripts` の一覧・削除、`.js`/`.html` の **インポート**（fileImporter）、
    **起動時スクリプト**選択（`KRWStartupScript`。overlay の `/ui/index.html` 読み込み時に
    `<script src="/ui/script?name=...">` を注入）。
  - Log: ファイル保存 ON/OFF（`KRWLogSaveEnabled`）、ログレベル（All/Info/Warnings+/Errors only、
    `KRWLogLevel`、`engine_log.m` でキーワードフィルタ + ファイル書込み制御）、コピー/クリア。
  - Danger zone: Stop / クリーンアップ、再 Exploit（停止 → 実行）。
- **オーバーレイ（Run Exploit 成功後）**:
  - HUD `AXUIPassiveWindow` は最初はアイコンのみ表示、メニューは隠し。
  - アイコン 56×56 を **右端中央** に初期表示（設定で変更可）。タップでメニュー開閉。
  - **長押し（0.8 秒）** でリング進捗フィードバック → 確認ダイアログ窓（`KRWEngineConfirm`、
    UIWindow level 1000003、WebView で `/ui/confirm.html`）を表示:
    - 「Respring」… RemoteCall で `[UIApplication sharedApplication] terminateWithSuccess`
    - 「オーバーレイ終了」… HUD / EXIT / アイコン / メニュー / 確認窓をすべて hide（KRW はアプリの
      Stop まで維持）
    - 「キャンセル」… 確認窓のみ hide
    - 長押し中に指を離す/12pt 以上動かすとキャンセル（tap 扱いにならない）。即 respring しない。
  - メニュー窓は 370×420 中央（既定）。`setWindowVisible` 等 H5GG UI API 互換は維持。
  - アプリを閉じてもアイコン/メニューは残る。解除は長押しメニューから。
  - RemoteCall action を拡張: 6=confirm 表示、7=confirm hide、8=respring、9=overlay exit。
- **ログ**: confirm / respring / overlay-exit / icon layout の各操作と、`[auto-attach]`、
  `[keepalive]`、`[hud] menu opened/closed`、`RC DUO HUD action=confirm-show/respring/overlay-exit`
  を記録。

## 安全方針（必ず守る制約）

- **ターゲットのゲーム / プロセスには絶対に注入しない。** スレッド作成・例外ポート・dylib/コードの
  ロード・フック・ゲーム内への RemoteCall は一切行わない。ターゲットへのアクセスはすべて
  「カーネル R/W による外部メモリの参照 / 書換」のみ。
  - RemoteCall（例外ポート等）を使うのは **SpringBoard のオーバーレイ表示だけ**。
- **read-only モード（参照のみ）が既定。** 起動直後 / Run Exploit 後は書き込みゲートが閉じており、
  H5GG の `setValue` / `editAll`、MCP の `write_memory` / `set_value`、`pm_write` はすべて拒否される。
  この状態ではメモリ参照・スキャン・オーバーレイ表示のみ可能。
- **書き込みは明示的オプトイン。** ネイティブ Settings の「Memory writes (opt-in)」を ON にした時だけ
  書き込みゲートが開く（自身のアプリ内マーカーで write/readback セルフテストを実行し、失敗したら
  閉じたまま）。バックグラウンド遷移 / KRW 停止 / 再 Run Exploit でゲートは再び閉じる。
- **MCP サーバは認証必須。** 起動ごとにランダム 128-bit トークンを生成し、`Authorization: Bearer`
  または `X-API-Key` を必須にする。デフォルト OFF。バックグラウンド遷移で停止する。書き込み系ツールは
  上記オプトインが OFF の間エラーを返す。

## v0.2 の構成

### ネイティブシェル（最小）

- 画面上部のネイティブバー: KRW 状態 / READ-ONLY or WRITE / **Run Exploit** ボタン / 設定（歯車）。
  設定シートに、書き込みオプトイン、LAN MCP サーバ（ON/OFF・ポート・URL・トークン）、
  SpringBoard オーバーレイ、Web UI リロード、ログ表示を集約。
- メイン UI は **WKWebView**。バンドルした H5GG `Index.html` を表示する。
  - `Documents/www/` に H5GG アセット（`Index.html`, `Index-en.html`, `jquery.min.js`, `initial.js`,
    `h5gg-js-doc*.js`）をコピーし、`Index.html` の `var h5gg_jquery_stub;` を `jquery.min.js` に
    置換して `Documents/www/_index_run.html` として読み込む（H5GG 本家 Tweak.mm と同じ手法で
    CDN 不要）。`Documents` 全体を読み取り許可にして `loadFileURL` するため、`Documents/scripts` の
    ローカル JS/HTML も読み込める。
  - WKWebView には `WKUserScript`（documentStart）で `window.h5gg` と `window.krw` を注入。
    H5GG API は同期呼び出しのため、`window.prompt('__h5gg__', JSON)` → `WKUIDelegate` の
    `runJavaScriptTextInputPanelWithPrompt` でネイティブ処理 → `completionHandler` で同期応答する。
    `alert` / `confirm` は `UIAlertController` で表示。`initial.js` も注入し `window.onerror` を設定。
  - **UIWebView + JSExport を採用しなかった理由**: H5GG 本家の `FloatMenu` / `Tweak.mm` は UIWebView の
    私有 KVC フック（`documentView.webView.mainFrame.javaScriptContext`, `_setDrawInWebThread:`）と
    JB 向けコンストラクタ・`task_for_pid` に依存しており、非 JB / 最新 SDK ではそのまま使えないため。
    H5GG の HTML/JS UI と API 契約はそのまま維持し、ネイティブ層のみ WKWebView + prompt 同期ブリッジに
    置き換えた。H5GG 本家ソースは `third_party/H5GG/` にライセンスごと vendor（参照用・未コンパイル）。

### h5gg JS API（H5GG 互換）

`window.h5gg` に以下を実装（H5GG 7.9 相当、`h5gg.require()` は 7.9 を返す）:

- `h5gg.require(minver)`
- `h5gg.setFloatTolerance(value)` — F32/F64 の検索許容誤差（既定 0）
- `h5gg.searchNumber(value, type, memoryFrom, memoryTo)` — 1 回目は writable リージョンを
  `[memoryFrom, memoryTo)` で走査、2 回目以降は現在の候補を読み直して絞り込み（H5GG と同じ）。
  `value` は単一値または範囲 `a~b`（`～` も可）。
- `h5gg.searchNearby(value, type, range)` — 既存候補の近傍（±range、2–4096）に一致値がある候補だけ残す
- `h5gg.getValue(address, type)` / `h5gg.setValue(address, value, type)`（set はオプトイン時のみ）
- `h5gg.editAll(value, type)`（オプトイン時のみ、成功件数を返す）
- `h5gg.getResultsCount()` / `h5gg.getResults(maxCount, skipCount)` —
  `{address:"0x...", value:"...", type:"I32"}` の配列
- `h5gg.clearResults()` — 候補クリア（次の searchNumber は新規検索）
- `h5gg.getRangesList(filter)` — モジュール範囲 `{name, start:"0x...", end:"0x202..."}`。
  `filter` 省略で全モジュール、`'0'` でメイン実行ファイル、ファイル名で絞り込み。
- `h5gg.getProcList(filter)` — `{pid, name}` の配列（exploit 未実行時は null → H5GG Index は
  クロスプロセス UI を隠す）。`filter` で名前絞り込み。
- `h5gg.setTargetProc(pid)` — 既存プロセスから検証してアタッチ（失敗で false）。候補クリア。
- `h5gg.getLocalScripts()` — `Documents/scripts`, `Documents/www`, `Documents` の .js/.html 一覧
  `{name, path}`
- `h5gg.loadPlugin` / `h5gg.makeTweak` / `h5gg.pickScriptFile` — 非 JB 外部エンジンでは非対応
  （ログに案内を出し、makeTweak は説明文字列を返す。スクリプト読み込みは
  `getLocalScripts` / H5GG Index の「加载脚本」/ MCP `load_js` を使用）
- 画面系グローバル `setWindowRect` / `setWindowDrag` / `setWindowTouch` / `setWindowVisible` /
  `setLayoutAction` / `setButtonImage` / `setButtonAction` は WKWebView 全画面シェル向けの互換スタブ。
- **型**: `I8/U8/I16/U16/I32/U32/I64/U64/F32/F64`（H5GG と同じ並び・文字列表現）。
- **制限**:
  - スキャンは H5GG 同様に値サイズへアラインしたオフセットのみ（unaligned 値は対象外）。
  - スキャン予算は **実際に読めたバイト数** 上限（既定 16 MiB、最大 256 MiB、1 回 90 秒、
    候補 200,000 件上限）。socket carrier は 8 bytes/recv のため、広い範囲の初回スキャンは
    予算に達すると `truncated` になる（MCP `scan_number` の結果やログで確認可能）。
    JS から `krw.setScanBudget(bytes)`、MCP から `scan_number {maxBytes}` で変更可能。
  - 範囲は H5GG Index の入力欄どおり `0x...` の hex で指定。`getRangesList` の範囲を使えば
    特定モジュールだけをスキャンできる。
  - `getRangesList` は task port の `TASK_DYLD_INFO` ではなく、vm_map リージョン先頭の Mach-O
    ヘッダ走査（`LC_SEGMENT_64` から vm_end を算出、`LC_ID_DYLIB` から名前取得）でモジュールを
    検出する。メイン実行ファイルと非キャッシュ dylib は取れるが、dyld shared cache 内の個別
    イメージは別リージョンとして現れないため一覧に出ないことがある（v0.3 で dyld_info 対応可）。
  - 次スキャン（searchNumber 2 回目以降）は候補を `KREPMReadBatch` でまとめ読みする。
- `h5gg.hud.*`（`enable/ready/clear/box/text/line/commit/startLoop/stopLoop`）は v0.4 で実装済み
  （詳細は「v0.4 での追加」参照）。描画はゲームメモリを書き換えず、read-only のまま利用できる。

### ネイティブコア（Terminus kernel R/W）

1. **Run Exploit** — `krw_init` で KASLR slide 復旧（`libgrabkernel2` が exact kernelcache を
   ダウンロード＆キャッシュ。初回はネット必要）→ ANE exploit → kernel R/W 有効化 →
   `RCDemoResolveTarget` で live layout 解決 → kernel Mach-O ヘッダ確認 → `pm` セルフテスト。
   失敗時は理由をログへ、`krw_deinit` で fail closed。バックグラウンド遷移時は background task 内で
   `krw_deinit`。
2. **プロセス一覧** — kernel R/W で `allproc` リスト（`p_list.le_prev` から先頭を探索し `le_next` で
   全走査）を列挙。失敗時は PID hash テーブル走査のフォールバック。
3. **外部メモリ読み書き** — `pm_read` / `pm_write`: `proc -> proc_ro -> task -> task->map (+0x28) ->
   vm_map->pmap (+0x58) -> pmap root (+0/+8)` を読み、16 KiB ページの 3 レベルページテーブルを
   walking（42-bit: L1 6bit / L2 11bit / L3 11bit、shift 36/25/14。L2 32 MiB ブロック対応。
   4-bit MTE tag 保持）。物理ページは 42-bit physical aperture で kernel VA に変換し
   `krw_kreadbuf` / `krw_kwritebuf` でアクセス。`pm_write` は readback 検証。
4. **vm_map リージョン** — `vm_map_entry`（xnu-12377 レイアウト: links.next 0x0, start 0x10,
   end 0x18, object 0x28, flags 0x38, protection bits 7–9 on arm64e）を列挙。
5. **ログ** — `Documents/krw-engine.log` とネイティブ設定シートの Log、MCP `get_logs`。
6. **オーバーレイ（v0.1 から継続）** — Settings の Toggle で SpringBoard に
   `AXUIPassiveWindow`（タッチ貫通）オーバーレイ + 80×80 EXIT ボタン（`terminateWithSuccess` →
   respring）を RemoteCall で設置/非表示。read-only でも使用可能。v0.4 の `h5gg.hud.*` / MCP `hud_*`
   はこれとは別タグの `KRWEngineHud` / `KRWEngineHudExit` ウィンドウを使う。

### LAN MCP サーバ（JSON-RPC 2.0 / Streamable HTTP 互換）

- 設定シートの「LAN MCP server」で ON/OFF、ポートは既定 **8765**（1024–65535 で変更可、起動中は固定）。
- エンドポイント: `POST /mcp`。`Accept: application/json` でも `text/event-stream` でも **JSON 応答**
  （`Content-Type: application/json; charset=utf-8`）を返す。`GET /` は簡単な案内テキスト。
- 認証: `Authorization: Bearer <token>` または `X-API-Key: <token>`。無効/欠落は 401。
  トークンはアプリ起動ごとにランダム生成（32 hex）。URL・トークンは設定シートと上部バーに表示。
- JSON-RPC メソッド: `initialize`（protocolVersion をクライアントに合わせる、capabilities
  `{tools:{}}`、serverInfo）、`notifications/initialized`（204）、`ping`、`tools/list`、
  `tools/call`。未知メソッドは `-32601`、パース失敗 `-32700`、不正リクエスト `-32600`。
- `Info.plist` に `NSLocalNetworkUsageDescription` と ATS `NSAllowsArbitraryLoads`（http URL 読み込み用）を追加。
- サーバは POSIX ソケットで自己完結実装（外部依存なし）。接続は逐次処理（同時 1 リクエスト）。
- バックグラウンド遷移で停止する（KRW も deinit されるため）。

#### MCP ツール

| ツール | 引数 | 内容 |
| --- | --- | --- |
| `engine_status` | — | exploit/KRW 状態、kernel base/slide、attached pid/name、write モード、scan 状態、MCP 情報 |
| `list_processes` | — | `[{pid, name}]`（kernel allproc） |
| `attach` | `{pid? , name?}` | プロセスをアタッチ（共有状態。H5GG UI / ネイティブも参照） |
| `list_regions` | `{pid?}` | `{pid, regions:[{start,end,size,prot,protString,isSubMap}], modules:[{name,start,end}]}` |
| `read_memory` | `{addr, length, pid?}` | hex 文字列 + ASCII ダンプ（length ≤ 65536） |
| `write_memory` | `{addr, hexdata, pid?}` | hex bytes 書き込み（**オプトイン時のみ**） |
| `get_value` | `{addr, type, pid?}` | 型付き値読み出し（I8..F64） |
| `set_value` | `{addr, type, value, pid?}` | 型付き値書き込み（**オプトイン時のみ**） |
| `scan_number` | `{value, type, start?, end?, maxBytes?}` | H5GG `searchNumber` 相当。1 回目は新規スキャン、2 回目以降は絞り込み。`{count,truncated,firstScan,...}` |
| `get_results` | `{count?, offset?}` | 候補一覧 JSON `[{address,value,type}]` |
| `clear_results` | — | 候補クリア |
| `eval_js` | `{code}` | WebView ページの JS コンテキストで実行（`h5gg.*` / `krw.*` 利用可）。結果を文字列/JSON で返す |
| `load_html` | `{html? , url?, name?}` | アプリの WebView に HTML をロード（`h5gg` 注入は維持） |
| `load_js` | `{code? , url?, name?}` | JS を取得・実行。`name` 指定で `Documents/scripts` に保存 |
| `save_script` | `{name, code}` | `Documents/scripts` に保存（.js/.html、再起動後も残る） |
| `list_scripts` | — | `[{name, size, modified}]` |
| `read_script` | `{name}` | 内容を返す |
| `delete_script` | `{name}` | 削除 |
| `get_ui_html` | — | 現在 WebView に読み込まれている HTML（デバッグ用） |
| `get_logs` | `{tail?}` | 直近ログ（既定 200 行、最大 2000 行） |
| `hud_enable` / `hud_disable` | — | HUD オーバーレイ（`KRWEngineHud` + `KRWEngineHudExit`）の表示/非表示。`h5gg.hud.enable` 相当 |
| `hud_ready` | — | ローカル状態のみで ready/enabled を返す |
| `hud_clear` | — | ステージングプリミティブをクリア（コミット済みフレームは次 commit まで維持） |
| `hud_box` | `{x,y,w,h,color?,thickness?}` | 矩形枠をステージ（color 既定 `#FFFFFF`、thickness 既定 1.5） |
| `hud_text` | `{x,y,text,color?,size?}` | テキストをステージ（左上基準、size 既定 12） |
| `hud_line` | `{x1,y1,x2,y2,color?,thickness?}` | 線分をステージ |
| `hud_commit` | — | ステージ内容を 1 フレームとして SpringBoard へ適用 |
| `hud_status` | — | ready/enabled、windowClass/level、staged 数、commit 統計、ループ一覧、lastError |
| `hud_start_loop` | `{ms?}` | ネイティブタイマーでテストパターンを commit（要 `hud_enable`、ms 既定 500） |
| `hud_stop_loop` | `{id?}` | 指定ループ停止（`id` 省略で全 HUD ループ停止） |

`hud_*` は既存の read-only/オプトイン規則には影響しない（描画のみでゲームメモリを書き換えない）。
また `engine_status` の `hud` フィールドに `hud_status` と同等の情報を含む。

#### curl 例（同じ LAN の PC から）

```sh
# 設定シートに表示される URL / token を使う
URL="http://<iphone-ip>:8765/mcp"
TOKEN="<token>"

# initialize
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"1"}}}' \
  "$URL"

# notifications/initialized (204)
curl -sS -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' "$URL"

# tools/list
curl -sS -H "X-API-Key: $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' "$URL"

# list_processes → attach → scan_number(100, I32, maxBytes 1MiB) → get_results
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_processes","arguments":{}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"attach","arguments":{"name":"SpringBoard"}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"scan_number","arguments":{"value":"100","type":"I32","maxBytes":1048576}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"get_results","arguments":{"count":10}}}' "$URL"

# eval_js / load_html / load_js / save_script
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"eval_js","arguments":{"code":"h5gg.getProcList().slice(0,3)"}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"load_html","arguments":{"name":"demo","html":"<html><body><h1>Hello</h1><script>document.body.append('pid='+h5gg.getResultsCount())</script></body></html>"}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"load_js","arguments":{"name":"probe","code":"log('pid', pid, 'regions', h5gg.getRangesList().length); h5gg.getRangesList()"}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"read_script","arguments":{"name":"probe.js"}}}' "$URL"

# 書き込みは Settings の Memory writes (opt-in) を ON にしてから
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"write_memory","arguments":{"addr":"0x100000000","hexdata":"00000000"}}}' "$URL"

# HUD: enable → clear → box/text/line → commit → status → test loop → stop loop → disable
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"hud_enable","arguments":{}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"hud_clear","arguments":{}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"hud_box","arguments":{"x":40,"y":120,"w":120,"h":80,"color":"#FF3B30","thickness":2}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"hud_text","arguments":{"x":40,"y":96,"text":"ENEMY 42m","color":"#FFFFFF","size":12}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"hud_line","arguments":{"x1":20,"y1":300,"x2":160,"y2":300,"color":"#FFD60A","thickness":1.5}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":25,"method":"tools/call","params":{"name":"hud_commit","arguments":{}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":26,"method":"tools/call","params":{"name":"hud_status","arguments":{}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":27,"method":"tools/call","params":{"name":"hud_start_loop","arguments":{"ms":1000}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":28,"method":"tools/call","params":{"name":"hud_stop_loop","arguments":{}}}' "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":29,"method":"tools/call","params":{"name":"hud_disable","arguments":{}}}' "$URL"

# JS からの HUD + ネイティブループ（eval_js 経由）
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"eval_js","arguments":{"code":"h5gg.hud.enable(true); h5gg.hud.clear(); h5gg.hud.box(50,50,100,60,\"#00FF00\"); h5gg.hud.text(50,30,\"HUD JS\",\"#FFFFFF\"); var id=h5gg.hud.startLoop(function(){ h5gg.hud.clear(); h5gg.hud.box(50,50,100,60,\"#00FF00\"); h5gg.hud.text(50,30,\"HUD JS\",\"#FFFFFF\"); h5gg.hud.commit(); }, 33); JSON.stringify({id:id, ready:h5gg.hud.ready(), commit:h5gg.hud.commit()})"}}}' "$URL"
```

デバイスが起動していれば `_tools/mcp_client.py` で上記フローの疎通確認ができる
（`python _tools/mcp_client.py http://<iphone-ip>:8765/mcp <token>`）。ホスト単体テストは
macOS/ObjC ランタイムが必要なため CI では実行しておらず、JSON-RPC ハンドラは
`KREHandleMCPJSONRPC` に分離してある。

## ビルド

GitHub Actions（`.github/workflows/build.yml`）:

- `push`（main）/ `pull_request` / `workflow_dispatch` で `macos-latest`（Xcode 26.6 / iOS 26.5 SDK）
  が Release ビルド（`CODE_SIGNING_ALLOWED=NO`）→ `Payload/KRWEngine.app` を zip → `KRWEngine.ipa`。
  ビルド前にホスト単体テスト（`pm_walk_test` と `hud_stage_test`）を clang で実行する。
- artifact: `KRWEngine-ipa`（`KRWEngine.ipa` と `KRWEngine.ipa.sha256`）。
- main push 時は GitHub Release `main-latest` を作成/更新し、`KRWEngine.ipa` と SHA256 を asset 添付
  （旧アプリ名の古い asset が残っていれば削除する）。

ローカル:

```sh
xcodebuild -project KRWEngine.xcodeproj -scheme KRWEngine -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO clean build
```

unsigned IPA を実機に入れるには、オーナー側のインストール手段（TrollStore 等）で署名/インストールする。

### Xcode 26.5 SDK との差分（ビルド用の調整）

上流 Terminus は Xcode 27.2（iOS 27 SDK）前提で、`HOST_VM_INFO64_COUNT == 0x68` /
`sizeof(vm_statistics64_data_t) == 0x1a0` を static assert している。GitHub の `macos-latest` は
Xcode 26.6 / iOS 26.5 SDK で、この SDK の `vm_statistics64_data_t` は iOS 27 カーネルの
copyout サイズ（104 words = 0x1a0 bytes）と異なる。そのため `sources/krw/krw_internal.h` に
カーネル固定値 `KRWHostVMInfo64Count = 0x68` / `KRWHostVMInfo64Bytes = 0x1a0` を定義し、
`krw_ane_read.m` / `krw_bulk.m` は SDK の `HOST_VM_INFO64_COUNT` や構造体サイズではなく
その明示バッファ（0x1a0 bytes、count 0x68）で `host_statistics64` を呼ぶよう変更している。
対象カーネルは iOS 27.2.1 (24B156) なので、実行時の copyout レイアウトは上流と同じ。

## 使い方

1. アプリ起動 → 上部バーの **Run Exploit**。初回は kernelcache ダウンロードのためネット接続が必要。
   成功すると H5GG `Index.html` がリロードされ、プロセス選択 UI（跨进程）が表示される。
2. H5GG UI のタイトルバーのプロセス名をタップして対象プロセスを選択（`h5gg.getProcList` →
   `setTargetProc`）。ネイティブ上部バーは KRW 状態 / READ-ONLY or WRITE を表示。
3. H5GG Index の検索 UI（搜索数值 / 邻近搜索 / 清除 / 全改 / 刷新）で
   `searchNumber` / `searchNearby` / `getResults` / `getValue` / `setValue` / `editAll` を利用。
   初回検索が予算超過で `incomplete` になる場合は、検索下限・上限を狭めるか
   `krw.setScanBudget(bytes)` を調整する。
4. スクリプトは H5GG Index の「加载脚本」から `Documents/scripts` / `Documents/www` の
   `.js` / `.html` を選択。または MCP の `load_js` / `load_html` / `save_script` を使う。
5. 設定（歯車）→ Write policy を ON にすると書き込みが許可される（自己マーカーで write/readback
   セルフテスト）。MCP を使う場合は設定 → LAN MCP server を ON にし、表示される URL とトークンを使う。
6. バックグラウンドへ送ると MCP サーバ停止 → KRW deinit（オーバーレイ window は残る）。

## 実機検証状況（重要）

オーナー実機（iPhone 18,3 / iOS 27.2.1 24B156、KRW Engine 0.1）のログで以下を確認済み:

- Terminus exploit 成功: KASLR slide=`0x31bd8000`、base=`0xfffffe0038be4000`、
  `carrier=socket`、`layout resolved: target=duo kernel_va_bits=42`、allproc で 369–371
  プロセス列挙 OK。
- v0.1 の pm 読み出しは `pm self-test FAIL: pm_read self-test failed: pmap root is invalid
  raw=0xfffffdf137133800 pa=0x0000010145243800` で Regions / Read Memory が失敗していた。
  v0.3 で上記の通り pmap walk を修正し、ホスト単体テストは CI で実行している。
  **v0.3 の実機での `pm self-test PASS` / H5GG 動作はまだ未確認**。
- kernel_task (pid=0) を選択すると `RemoteCall layout is not ready` と出ていたのは
  `RCDemoResolveProcByPID` が pid<=0 を弾いていたため。v0.3 で明確なメッセージに変更し、
  H5GG のプロセス一覧からも除外した。

このリポジトリの作業環境は Windows で実機・Xcode が無いため、**GitHub Actions でのコンパイル・
単体テスト・IPA 生成以外は未検証**。以下はオーナーが実機で確認する項目:

- v0.3 での `pm self-test PASS`（`pm_read` own process）、vm_map リージョン列挙、任意プロセスの
  ユーザー VA 読み書き。
- `pm_read` / `pm_write` セルフテストと、ゲーム/SpringBoard のユーザー VA 読み書き。特に
  physical aperture 経由の **書き込み** は上流が read のみ検証していた経路なので readback 検証が
  通るか要確認。失敗時は Log の `pm self-test FAIL: ...` を参照。
- vm_map リージョン列挙 / H5GG 検索のオフセット（下記調査メモ参照）。検証失敗時は `regions` エラーが
  Log に出る（fail closed）。
- WKWebView シェル: バンドル Index.html の表示、jQuery インライン化、`window.prompt` 同期ブリッジで
  `h5gg.getProcList` / `setTargetProc` / `searchNumber` / `getResults` / `getValue` / `setValue` /
  `getRangesList` が動くか。`alert` / `confirm` の表示。`Document` 内のローカル JS/HTML の読み込み。
- H5GG API の実機挙動: 初回スキャン速度・予算（16 MiB 既定）・候補上限、範囲 `a~b`、F32/F64 許容誤差、
  次スキャン、近傍検索、editAll、getRangesList のモジュール検出（shared cache イメージは出ないことが
  ある）、getProcList とアタッチ。
- MCP サーバ: 実機 Wi-Fi IP の表示、iOS のローカルネットワーク権限プロンプト、curl 例の疎通、
  `Authorization: Bearer` / `X-API-Key` 認証（401）、`tools/list` / `tools/call` 全ツール、
  `eval_js` / `load_html` / `load_js` / `save_script` 等、read-only 時の書き込み拒否。
  ホスト側 JSON-RPC 単体テストは未実行（実機 or macOS で `_tools/mcp_client.py` を使う）。
- オーバーレイ（v0.1 から継続）: AXUIPassiveWindow のタッチ貫通、tint/ラベル/バー表示、EXIT ボタンで
  respring、ゲーム上表示、アプリ終了後も残るか、OFF、watchdog 余裕。
- v0.4 HUD: `h5gg.hud.*` の実機動作（`KRWEngineHud` ウィンドウ生成・透明/タッチ貫通・
  `KRWEngineHudExit` の位置 {0,80,80,80} と EXIT タップ respring）、ボックス枠線/テキスト左上基準/
  水平垂直斜線の見え方、日本語・中国語テキスト、色・alpha、座標スケーリング（カメラ座標 vs 画面 pt）、
  `commit` 1 回あたりの遅延・fps（worker 接続 + Duo RemoteCall セッションを毎 commit 張るため）、
  プール再利用・差分更新・余剰スロット hide、`startLoop/stopLoop` のネイティブ GCD タイマー駆動、
  WKWebView `evaluateJavaScript` の継続（前面/背景）、`hud.ready()` の状態遷移、`hud.enable(false)` 後の
  再 enable、`getSize()`。
- v0.4 バックグラウンド keep-alive: Settings トグル ON/OFF、無音 AVAudioPlayer ループの継続、
  `UIBackgroundModes audio` の実機挙動、背景（ゲーム前面）での KRW 維持・H5GG JS ループ/HUD 更新・
  MCP サーバ継続、前面復帰、OFF 時の従来クリーンアップ、バッテリー/watchdog 影響、OS による
  バックグラウンド終了時の KRW 残留。
- v0.4 MCP hud ツール: `tools/list` 追加、`hud_enable/disable/ready/clear/box/text/line/commit/status/
  start_loop/stop_loop` の疎通、`hud_start_loop` テストパターンの表示、`hud_stop_loop`、eval_js 経由の
  HUD。`_tools/mcp_client.py` は hud ツール名の存在確認まで含む（実行は実機 or macOS）。
- v0.5 オーバーレイ H5GG アイコン + メニュー: Run Exploit 後の自動表示（または Settings トグル）、
  `KRWEngineIcon` アイコン窓（level 1000002、56×56、右端 y=130）と `KRWEngineMenu` メニュー窓
  （level 1000001、約 370×600、初期 hidden）の画面表示・位置・タッチ操作性（ゲーム/Home 上）、
  アイコンタップでのメニュー開閉（`/h5gg` → `toggleMenu` → RemoteCall setHidden）、メニュー側
  の H5GG Index 表示・jQuery・overlay shim、`h5gg.*`（検索/値読み/プロセス選択/レンジ/書込み拒否）、
  `setWindowVisible`/`setWindowRect`/`setButtonAction` 等のレガシー UI 関数、`Documents/scripts` の
  「加载脚本」HTTP 読み込み、EXIT ボタンとの共存（EXIT は左上 {0,80,80,80} のまま）、HUD commit と
  メニュー/アイコンの同時表示。
- v0.5 SpringBoard WebView probe: `objc_getClass(WKWebView)` / dlopen WebKit.framework /
  `WKWebViewConfiguration` / `UIWebView` の実機結果、`initWithFrame:configuration:`（CGRect の
  FP レジスタ seeding + KVC frame）で WKWebView が生成・表示されるか、WKWebView の読み込み
  （http://127.0.0.1:<port>/ui/index.html への ATS/ループバックアクセス）、`loadRequest:` の成否、
  失敗時の UIWebView フォールバック、アイコンのプレーン UIButton フォールバック、タッチイベントが
  SpringBoard WebView に届くか、sync XHR の動作・タイムアウト感、ページ内 alert 抑止。
- v0.5 背景 keep-alive: keep-alive ON でゲーム前面でも 127.0.0.1 サーバ・メニュー/アイコン WebView・
  アイコンタップ開閉・HUD 更新が継続するか（ログ `[keepalive] background`、`[overlay-http]`、
  `RC DUO HUD`、`[hud] JS loop ... bg=1`）、OFF 時の inert 化、バッテリー/watchdog、OS による
  バックグラウンド終了時の挙動。
- v0.5 HUD が Home/他アプリ上で見えるか: `RC DUO HUD create HUD window=...` /
  `action=enable ... hidden=0` / `commit ... hidden=0 scene=... level=1000000` ログと実際の見え方
  （AXUIPassiveWindow の scene/frame/windowLevel、SpringBoard windowScene の選択、keep-alive OFF
  で背景移行した場合の静的表示と inert 化）。in-app の H5GG パネル表示（392×660、pageZoom 0.88）
  の見え方も確認。
- v0.6 UI: 新メイン画面の各状態（Idle/Running/Ready/Failed）表示と段階/エラーコピー、
  keep-alive 自動 ON、auto-attach の実機選択結果（ゲームがヒューリスティックで当たるか、手動選択・
  記憶）、メモリ書込みトグル/セルフテスト、MCP QR 表示、スクリプトのインポート/削除/起動時注入、
  ログ保存 OFF/ログレベルフィルタ、Overlay 設定（アイコン位置・メニューサイズ/位置）の即時反映、
  「Overlay 再起動」ボタン、再 Exploit（停止→実行）。
- v0.6 オーバーレイ操作: アイコン右端中央表示、タップでメニュー開閉、0.8 秒長押しのリング表示と
  confirm 窓（`KRWEngineConfirm` 300×310 中央、level 1000003）表示、指離し/移動キャンセル、
  「Respring」で respring、「オーバーレイ終了」で全窓 hide、「キャンセル」で confirm のみ hide、
  長押し中に誤って respring しないこと、confirm 窓 WebView のタッチ操作、アプリ終了後も
  アイコン/メニューが残ること。
- スクリプト実行・`Documents/scripts` 永続化・設定シートの各トグル・バックグラウンド遷移時の
  クリーンアップと MCP 停止。

### 24B156 / iPhone 18,3 向け調査メモ

- 上流 Terminus は device_profiles を実行時には読み込まない。`libgrabkernel2` が
  `hw.machine` / `kern.osversion` から appledb.dev 経由で exact kernelcache を取得し、
  `kernel_layout.c` が Mach-O ownership・chained pointer・ARM64 命令パターンから kernel globals と
  RemoteCall オフセットを導出する。
- proc フィールド（`demo_target.m`）: pid `0x60`, pid_hash_link `0xa0`, proc_ro `0x18`,
  proc_ro_task `0x8`, list_next `0x0` / le_prev `0x8`。task map `0x28`, vm_map pmap `0x58`,
  pmap root `+0/+8`（`krw_socket.m` で実機検証済み）。
- **vm_map / vm_map_entry オフセット（実機未検証）**: 公開 XNU `xnu-12377.121.6` の構造定義から算出。
  - `_vm_map`: `ilock` 0x0–0xF、`unlink_timestamp` 0x10、`vm_map_header` 0x18、
    `links.next` 0x18、`links.prev` 0x20、`links.start` 0x28、`links.end` 0x30、
    `nentries` 0x40、`vm_map_store_root` 0x48、`pmap` 0x58。
    この計算結果が Terminus の socket carrier が実機検証済みの `map+0x58 = pmap` と一致する。
  - `vm_map_entry`: `links.next` 0x0、`links.prev` 0x8、`start` 0x10、`end` 0x18、
    `links.lock` 0x20、`links.chunk` 0x24、object union 0x28（bit1 = is_sub_map）、
    vme_alias/offset 0x30、flags 0x38（`protection` は arm64e で bits 7–9、
    `VM_PROT_READ=1`, `WRITE=2`, `EXECUTE=4`）、wired_count 0x3C。
  - リストは `&map->hdr.links`（map+0x18）を sentinel とする循環リスト。`KREReadRegions` は
    nentries 上限・start<end・範囲上限を検証し、不正なら fail closed。
- **42-bit pmap root / page-table walk（v0.3 修正、実機ログ起点）**: 実機ログの pmap root は
  raw VA `0xfffffdf137133800`（aperture prefix `0xfffffd` + 下位 `0x3800`）、raw PA
  `0x0000010145243800`（16 KiB アラインでない）だった。v0.1 のコードは root VA/PA に低ビット 0 を
  要求していたため fail closed していた。v0.3 の `app/pm_walk.c` + `engine_mem.m` は:
  - root VA を 42-bit タグ保持で正規化（aperture pointer はそのまま、通常 kernel pointer は
    bits 59:56 の MTE tag を保持して canonical 化）。
  - root 候補を最大 4 つ: 正規化 root VA、PTOV/aperture alias of raw root PA（下位オフセット保持）、
    PTOV alias of `(raw root PA & 0x0000ffffffffc000)`。各候補で L1 mask `0x3f` → `0x07` の順に試す。
  - 次段 (L2/L3) は TTE の PA を 16 KiB マスクし、aperture テーブル
    （`krw_physical_aperture_globals` の count/table、entry stride 0x18）で PA→VA 変換してから読む。
    L2 の 32 MiB block descriptor にも対応。成功した `(root, mask)` はコンテキスト内にキャッシュ。
  - `_tools/pm_walk_test.c` がモック page table で、aperture root VA + 下位 0x3800、unaligned root PA の
    ptov、L1 mask `0x3f→0x7` フォールバック、複数 root フォールバック、block descriptor、不正 entry、
    39-bit mask、キャッシュ経路を検証する（GitHub Actions で Xcode ビルド前に実行）。
  - それでも失敗する場合は Log の `page-table walk failed for 0x...: <reason>` を確認。root 候補が
    全て不正なら `pmap root is invalid raw=... pa=...`、次段の PA が aperture range に無ければ
    `page-table page could not be mapped` になる。
- H5GG の検索は H5GG 本家 `MemScan.h` と同じく **VM_PROT_WRITE を持つリージョン**を対象にし、
  値サイズへアラインしたオフセットのみ走査する。予算・タイムアウト・候補上限で打ち切った場合は
  `truncated`（MCP）またはログの `(incomplete: budget/time/cap)` で分かる。
- モジュール検出は task port の `TASK_DYLD_INFO` が使えないため、各リージョン先頭の Mach-O ヘッダ
  （`MH_MAGIC_64`）を `pm_read` で読む方式。`LC_SEGMENT_64` の最大 `vmaddr+vmsize` と
  `fileoff==0` セグメントの `vmaddr` の差をサイズとする（H5GG `getMachoVMSize` と同じ計算）。
  `LC_ID_DYLIB` の名前をモジュール名に使い、メイン実行ファイルは `MH_EXECUTE` として先頭に並べる。
- もし実機で layout 導出や pm / regions が失敗する場合は Log の最初の失敗箇所を確認:
  1. kernelcache ダウンロード失敗（ネットワーク / ATS / appledb 応答）。
  2. KASLR 解決失敗（上流は 12 distinct return addresses 等の票条件で fail closed）。
  3. `layout resolution failed: ...` / `layout resolved: ...` の内容。
  4. `pm self-test FAIL: ...`、`regions ... failed: ...`、`[h5gg] ...` のエラー行。
- ビルドは上流の Xcode 27.2 ではなく GitHub の `macos-latest`（Xcode 26.6 / iOS 26.5 SDK）で
  行う。`ARCHS = arm64e` は上流同様に必須（Duo RemoteCall は `krw_duo_pac_self_test` で
  arm64 スライスを拒否する）。

## 構成

```
KRWEngine.xcodeproj/            Xcode プロジェクト（scheme: KRWEngine）
app/
  KRWEngineApp.swift            SwiftUI App / AppDelegate
  EngineModel.swift             状態管理（exploit / write opt-in / MCP / overlay / log）
  ContentView.swift             ネイティブ上部バー + WKWebView シェル + 設定シート
  bridging_header.h             Swift bridging header
  engine_bridge.[hm]            exploit 実行・attached pid 状態・オーバーレイのブリッジ
  engine_log.[hm]               ログ + Documents/krw-engine.log
  engine_process.[hm]           allproc / pid hash プロセス列挙
  engine_mem.[hm]               pm_read/pm_write・vm_map リージョン・aperture・batch read
  pm_walk.[ch]                  42-bit pmap root 候補 / L1 mask 0x3f・0x7 / 3 レベル walk（ホスト単体テスト可能）
  hud_stage.[ch]                HUD プリミティブの検証/ステージング/ライン geometry（ホスト単体テスト可能）
  hud_engine.[hm]               h5gg.hud エンジン・ネイティブ GCD ループ・MCP テストループ・スレッド間ロック
  engine_script.[hm]            （v0.1 の JSC スクリプトブリッジ。本ビルドでは未使用）
  h5gg_engine.[hm]              H5GG 互換 h5gg.* エンジン（Terminus バックエンド）
  web_shell.[hm]                in-app WKWebView シェル（H5GG パネル表示: 392×660 / pageZoom 0.88）+ prompt 同期ブリッジ
  mcp_server.[hm]               LAN MCP（JSON-RPC 2.0）+ overlay ローカル HTTP（/ui/*, /h5gg, /h5gg/toggleMenu, loopback 限定）
  demo_target.[hm]              Terminus demo 由来の live layout 解決
  remotecall/                   Terminus demo 由来の Duo RemoteCall + AXUIPassiveWindow overlay
  info.plist / Assets.xcassets
sources/krw/                    Terminus KRW API（krw_private に aperture accessor 追加）
sources/kaslr/                  Terminus KASLR slide + kernel layout 導出
third_party/H5GG/               H5GG (MIT) の HTML/JS UI と参照用ソース（Index.html 等はバンドル）
third_party/libgrabkernel2/     MIT
third_party/partial/            MIT
resources/                      HWX テンプレート 12 個
_tools/gen_xcodeproj.py         pbxproj 生成スクリプト（開発用）
_tools/mcp_client.py            実機向け MCP 疎通クライアント（開発用）
_tools/pm_walk_test.c           pmap walk のホスト単体テスト（CI で実行）
_tools/hud_stage_test.c         HUD staging/geometry のホスト単体テスト（CI で実行）
.github/workflows/build.yml     ビルド + IPA + Release
```

## Credits / License

KRW Engine は [Revealer-team/Terminus](https://github.com/Revealer-team/Terminus)（GPL-3.0）を
土台にした派生物。`LICENSE.txt`（GPL-3.0）と上流の credits を保持する。

- **H5GG** — [H5GG/H5GG](https://github.com/H5GG/H5GG), MIT License,
  Copyright (c) 2023 RootHide（`third_party/H5GG/LICENSE`）。HTML5 UI / JS API 契約 /
  参照ソースを vendor。
- 0xjohnny — ANE kernel exploit
- ecc521 — freed-page KASLR slide resolver
- forcequit — RemoteCall work
- htrowii — ANE research
- weezerOSINT — team facilitation / Zword
- Alfie CG — [libgrabkernel2](https://github.com/alfiecg24/libgrabkernel2)（MIT,
  `third_party/libgrabkernel2/LICENSE`）
- dhinakg — [partial](https://github.com/dhinakg/partial)（MIT,
  `third_party/partial/LICENSE`）
- opa334 — XPF, Dopamine; wh1te4ever — darksword-kexploit-fun; Siguza — libkrw

上流 Terminus の GPL-3.0 例外条項（Dopamine および Dopamine 由来の **open-source, MIT licensed**
fork に対する例外）は `LICENSE.txt` のとおり。
