# KnivesHUD

Terminus ベースの新規・最小 iOS アプリ（v0.1）。iPhone 18,3 / iOS 27.2.1 (24B156) の
Cyanide Terminus beta-7 相当の kernel R/W + SpringBoard RemoteCall を、不要な tweak 群なしの
単体アプリとして提供する。GPL-3.0（上流 Terminus の license/credits を保持）。

- Bundle ID: `com.shafuneko.kniveshud`
- Deployment target: iOS 16.0 / `ARCHS = arm64e`
- 対応想定: iOS 27.0–27.2.1 の ANE primitive（上流 Terminus と同じ）。iPhone 18,3 / 24B156 は上流の
  ハードウェア検証済みリストには無いが、上流は実行時導出方式なので動く想定（**実機未検証**、後述）。

## 機能

1. **Run Exploit** — `krw_init` で KASLR slide 復旧（`libgrabkernel2` が exact kernelcache を
   ダウンロード＆キャッシュ。初回はネット必要）→ ANE exploit → kernel R/W 有効化 →
   `RCDemoResolveTarget` で live layout 解決 → kernel Mach-O ヘッダ確認 → `pm` セルフテスト。
   失敗時は理由を画面とログに表示し、`krw_deinit` で fail closed。進行ログは Log タブと
   `Documents/knives-hud.log` に保存。
2. **プロセス一覧** — kernel R/W で `allproc` リスト（`p_list` の `le_prev` から先頭を探し
   `le_next` で全走査）を列挙。失敗時は PID hash テーブル（`krw_pid_hash_descriptor`）を
   バケット走査するフォールバック。pid とプロセス名（proc の name フィールドを live 導出）を表示。
   更新ボタン、名前/pid フィルタ、行タップで Memory タブの pid に反映。
3. **プロセスメモリ読み書き** — `pm_read(pid, addr, len)` / `pm_write(pid, addr, bytes)`。
   画面から pid / hex アドレス / 長さを入れて hex dump 表示、hex bytes 入力で書き込み。
   - 実装: `proc -> proc_ro -> task -> task->map (+0x28) -> vm_map->pmap (+0x58) ->
     pmap root VA/PA (+0/+8)` を読み、16 KiB ページの 3 レベルページテーブルを walking
     （42-bit: L1 6bit / L2 11bit / L3 11bit、shift 36/25/14。L2 の 32 MiB ブロック記述子にも対応）。
     4-bit MTE allocation tag（bits 59:56）は保持。物理ページは 42-bit physical aperture
     （kernel_layout が導出した count/table グローバルと live range table）で kernel VA に変換し、
     `krw_kreadbuf` / `krw_kwritebuf` でアクセス。`pm_write` は書き込み後に readback 検証。
     `pm_read` は canonical kernel アドレスなら直接 `krw_kreadbuf` にフォールバック。
   - 上流再利用: Terminus の demo に `pm_read/pm_write` そのものは無かった。`krw_socket.m` の
     socket carrier 設置コードが持つ task/pmap オフセットと 42-bit ページテーブル walking /
     physical aperture 解決を汎用化して再利用している（`krw_physical_aperture_globals` を
     `krw_private.[hm]` に追加）。demo の RemoteCall 用 VM コード（mach_vm_*）は RemoteCall
     の作業用メモリ確保用で、プロセスメモリ読み書きには使えなかった。
   - 制限: 39-bit (legacy) ターゲットには physical aperture が無いため `pm_*` は fail closed
     （v0.1 は 42-bit Duo ターゲットのみ対応）。転送長上限 1 MiB、UI 表示は先頭 4 KiB。
     user VA は 39-bit 範囲（`0x7fffffffff` 以下）のみ。
4. **SpringBoard オーバーレイ** — Overlay タブの SWITCH（ON/OFF）。Terminus demo の Duo
   RemoteCall 基盤（`duo_milestone.m` / `duo_worker_io.m`）をそのまま流用し、overlay 生成部分だけ
   KnivesHUD 用に追加（`RCDuoRunHUDOverlay`）。
   - 見た目: windowLevel `1000000` の UIWindow に、全画面の半透明赤 tint（`redColor`, alpha 0.28）、
     中央ラベル「KnivesHUD」（白・bold 30pt）、下端バー（黒 alpha 0.55・高さ 64pt）＋ラベル
     「KnivesHUD v0.1 - overlay ON」（白・14pt）。`userInteractionEnabled = NO` で下のアプリへ
     タッチは透過。Auto Layout anchor で配置（RemoteCall は GPR 引数＋`atof()` で d0 に 1 個の
     double を渡せるため、CGRect を直接渡さず制約ベースにしている）。
   - window に `accessibilityIdentifier = "KnivesHUDOverlay"` を付与。ON/OFF は SpringBoard の
     `UIApplication.windows` を走査して既存 window を探すため、アプリを再起動しても二重生成せず、
     既存 window の `setHidden:` で ON/OFF する。
   - ON 後は上流 demo と同様、RemoteCall の後処理で SpringBoard の状態を復元するため
     オーバーレイは KnivesHUD 終了後も残る。ON 中にアプリがバックグラウンドへ行くと KRW は
     自動で deinit されるが、オーバーレイ window は SpringBoard 内に残る。OFF は KRW が
     アクティブな前景時のみ可能（再起動後は再度 Run Exploit が必要）。
   - 上流 demo のロゴアニメーション（`revealer_squircle.png`）は使わない。`krw_duo_remote_call`
     自体は上流互換のため残しているが、KnivesHUD からは `krw_duo_hud_overlay` を呼ぶ。
5. **ログ** — 画面内 Log タブ（直近 800 行、コピー/クリア）＋ `Documents/knives-hud.log`
   （Files アプリから取得可: `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace`）。

## ビルド

GitHub Actions（`.github/workflows/build.yml`）:

- `push`（main）/ `pull_request` / `workflow_dispatch` で `macos-latest`（Xcode 26.6 / iOS 26.5 SDK）
  が Release ビルド（`CODE_SIGNING_ALLOWED=NO`）→ `Payload/KnivesHUD.app` を zip → `KnivesHUD.ipa`。
- artifact: `KnivesHUD-ipa`（`KnivesHUD.ipa` と `KnivesHUD.ipa.sha256`）。
- main push 時は GitHub Release `main-latest` を作成/更新し、IPA と SHA256 を asset 添付。

ローカル:

```sh
xcodebuild -project KnivesHUD.xcodeproj -scheme KnivesHUD -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO clean build
```

unsigned IPA を実機に入れるには、オーナー側のインストール手段（TrollStore 等、Cyanide と同じ
運用）で署名/インストールする。KS 対象の iPhone 18,3 (24B156) は iOS 27.2.1。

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

1. アプリ起動 → **Exploit** タブ → **Run Exploit**。初回は kernelcache ダウンロードのため
   ネット接続が必要（アプリは前景のまま待つ）。成功すると `KRW ready`、layout、`pm self-test PASS`
   が表示され、Processes が自動更新される。
2. **Processes** タブで pid / 名前を確認（例: SpringBoard、ZContainer で起動したゲーム）。
3. **Memory** タブで pid を入力（Processes の行タップで反映）し、アドレス（hex）と長さを入れて
   **Read Memory**。例: Mach-O ヘッダは `0x100000000` 付近や、Processes の proc アドレスではなく
   ユーザー空間 VA。ゲームの Mach-O 先頭は `0x100000000` 近辺（`mh_magic` = `0xfeedfacf`）。
   書き込みは hex bytes を入れて **Write Memory**（readback 検証付き）。
4. **Overlay** タブでスイッチ ON。RemoteCall が SpringBoard を借りて window を作る（15–30 秒程度）。
   完了後、ホームや荒野行動など別アプリを前面にしても赤 tint + 中央/下部ラベルが全画面で出るか確認。
   スイッチ OFF で window を隠す。
5. アプリをバックグラウンドへ送ると KRW は自動 deinit され、kernel 状態を復元する
   （`scenePhase == .background` で background task 内に実行）。オーバーレイは残る。

## 実機検証状況（重要）

このリポジトリの作業環境は Windows で実機・Xcode が無いため、**GitHub Actions でコンパイルと
IPA 生成が成功すること以外はすべて未検証**。以下はオーナーが実機で確認する項目:

- iPhone 18,3 / iOS 27.2.1 (24B156) での KASLR 復旧・ANE exploit・socket carrier 確立
  （上流 Terminus の検証済み機種リストに無いため最初の確認点。上流は実行時導出方式で、
  24B156 は他機種で検証済み）。
- `pm_read` / `pm_write` セルフテスト（own process の読み書き）と、ゲーム/SpringBoard の
  ユーザー VA 読み書き。特に physical aperture 経由の **書き込み** は上流が read のみ検証して
  いた経路なので、readback 検証が通るか要確認。失敗時は Log の `pm self-test FAIL: ...` を参照。
- プロセス一覧（allproc / pidhash）でゲームや SpringBoard が見えるか。
- SpringBoard オーバーレイの見た目（全画面 tint・中央ラベル・下端バー）、他アプリの上に出るか、
  アプリ終了/バックグラウンド後も残るか、OFF で消えるか、RemoteCall の watchdog 余裕。
- バックグラウンド遷移時の `krw_deinit` と、同一ブート内での再 Run Exploit。

### 24B156 / iPhone 18,3 向け調査メモ

- 上流 Terminus は device_profiles を実行時には読み込まない。`libgrabkernel2` が
  `hw.machine`/`kern.osversion` から appledb.dev 経由で exact kernelcache を取得し、
  `kernel_layout.c` が Mach-O ownership・chained pointer・ARM64 命令パターンから
  kernel globals と RemoteCall オフセットを導出する。したがって iPhone 18,3 用の追加
  プロファイル値は不要という設計。`24B156` は検証済み機種と同じ build なので、同じ
  offset 群（`demo_target.m` の proc フィールド: pid `0x60`, pid_hash_link `0xa0`,
  proc_ro `0x18`, proc_ro_task `0x8`, list_next `0x0` / prev `0x8`、`krw_socket.m` の
  task map `0x28`, vm_map pmap `0x58`, pmap root `+0/+8`）が使われる。
- もし実機で失敗する場合は Log タブ/`Documents/knives-hud.log` の最初の失敗箇所を確認:
  1. kernelcache ダウンロード失敗（ネットワーク/ATS/appledb の応答）→ 既知の
     `kernelcache.<machine>-<build>` または `kernelcache` をアプリ Documents 等に置く手段は
     上流 `kaslr_slide.c` が対応（必要なら追加調査）。
  2. KASLR 解決失敗（上流は 12 distinct return addresses 等の票条件で fail closed）。
  3. layout 導出失敗（`layout resolution failed: ...` の理由文字列）。
  4. `krw_duo_remote_call` の `RC DUO ...` ログで最初の FAIL 行。
- ビルドは上流の Xcode 27.2 ではなく GitHub の `macos-latest`（Xcode 26.6 / iOS 26.5 SDK）で
  行っている。deployment target は 16.0 に下げたが、`ARCHS = arm64e` は上流同様に必須
  （Duo RemoteCall は `krw_duo_pac_self_test` で arm64 スライスを拒否する）。

## 構成

```
KnivesHUD.xcodeproj/            Xcode プロジェクト（scheme: KnivesHUD）
app/
  KnivesHUDApp.swift            SwiftUI App / AppDelegate
  AppModel.swift                状態管理・シリアル実行キュー
  ContentView.swift             Exploit / Processes / Memory / Overlay / Log の各タブ
  bridging_header.h             Swift bridging header
  hud_bridge.[hm]               exploit 実行・各機能のブリッジ
  hud_log.[hm]                  画面ログ + Documents/knives-hud.log
  hud_process.[hm]              allproc / pid hash プロセス列挙
  hud_pm.[hm]                   pm_read / pm_write（ページテーブル + aperture）
  demo_target.[hm]              Terminus demo 由来の live layout 解決
  remotecall/                   Terminus demo 由来の Duo RemoteCall + HUD overlay 追加
  info.plist / Assets.xcassets
sources/krw/                    Terminus KRW API（krw_private に aperture accessor 追加）
sources/kaslr/                  Terminus KASLR slide + kernel layout 導出
third_party/                    libgrabkernel2 (MIT), partial (MIT)
resources/                      HWX テンプレート 12 個
.github/workflows/build.yml     ビルド + IPA + Release
_tools/gen_xcodeproj.py         pbxproj 生成スクリプト（開発用）
```

## Credits / License

KnivesHUD は [Revealer-team/Terminus](https://github.com/Revealer-team/Terminus)（GPL-3.0）を
土台にした派生物。`LICENSE.txt`（GPL-3.0）と上流の credits を保持する。Cyanide / lara-f2 の
コードは含まない。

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
