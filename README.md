# KRW Engine

非脱獄 iOS 27 向けの汎用チートエンジン（H5GG ライクなメモリエディタ / モッドエンジン）v0.1。
H5GG の JB 版が dylib インジェクションで行っていることを、[Terminus](https://github.com/Revealer-team/Terminus)
の kernel R/W で非 JB のまま実現する位置づけの最小構成。GPL-3.0（上流 Terminus の license / credits を保持）。

- Bundle ID: `com.shafuneko.krwengine`
- アプリ名: `KRW Engine`（product: `KRWEngine`）
- Deployment target: iOS 16.0 / `ARCHS = arm64e`
- 対応想定: iOS 27.0–27.2.1 の ANE primitive（上流 Terminus と同じ）。iPhone 18,3 / 24B156 は上流の
  ハードウェア検証済みリストには無いが、上流は実行時導出方式なので動く想定（**実機未検証**、後述）。

## 安全方針（必ず守る制約）

- **ターゲットのゲーム / プロセスには絶対に注入しない。** スレッド作成・例外ポート・dylib/コードの
  ロード・フック・ゲーム内への RemoteCall は一切行わない。ターゲットへのアクセスはすべて
  「カーネル R/W による外部メモリの参照 / 書換」のみ。
  - RemoteCall（例外ポート等）を使うのは **SpringBoard のオーバーレイ表示だけ**。
- **read-only モード（参照のみ）が既定。** 起動直後 / Run Exploit 後は書き込みゲートが閉じており、
  `pm_write`・スキャナの値編集・フリーズの定期再書き込み・JS の `mem.write` はすべて拒否される。
  この状態ではメモリ参照・スキャン・ESP/オーバーレイ表示のみ可能。
- **書き込みは明示的オプトイン。** Exploit タブの「Memory writes (opt-in)」を ON にした時だけ書き込み
  ゲートが開く（自身のアプリ内マーカーで write/readback セルフテストを実行し、失敗したら閉じたまま）。
  アプリをバックグラウンドへ送る / KRW 停止 / 再 Run Exploit でゲートは再び閉じる。

## 機能（v0.1）

1. **Run Exploit** — `krw_init` で KASLR slide 復旧（`libgrabkernel2` が exact kernelcache を
   ダウンロード＆キャッシュ。初回はネット必要）→ ANE exploit → kernel R/W 有効化 →
   `RCDemoResolveTarget` で live layout 解決 → kernel Mach-O ヘッダ確認 → `pm` セルフテスト。
   失敗時は理由を画面とログに表示し `krw_deinit` で fail closed。進行ログは Log 画面と
   `Documents/krw-engine.log` に保存。バックグラウンド遷移時は background task 内で `krw_deinit`。
2. **プロセス一覧 / アタッチ** — kernel R/W で `allproc` リスト（`p_list.le_prev` から先頭を探索し
   `le_next` で全走査）を列挙。失敗時は PID hash テーブルを走査するフォールバック。pid と
   プロセス名（live 導出）を表示。行タップでアタッチし、Memory / Scanner / Script の対象にする。
3. **メモリ読み書き + リージョン** —
   - **リージョン列挙**: アタッチ先 task の `vm_map` を歩き、各 `vm_map_entry` の
     start / end / prot（`rw-`, `r-x` など）を一覧表示。タップでそのリージョンをスキャン範囲に選択。
   - **`pm_read(pid, addr, len)` / `pm_write(pid, addr, bytes)`**: `proc -> proc_ro -> task ->
     task->map (+0x28) -> vm_map->pmap (+0x58) -> pmap root VA/PA (+0/+8)` を読み、16 KiB ページの
     3 レベルページテーブルを walking（42-bit: L1 6bit / L2 11bit / L3 11bit、shift 36/25/14。
     L2 の 32 MiB ブロック記述子にも対応。4-bit MTE allocation tag は保持）。物理ページは
     42-bit physical aperture（`kernel_layout` 導出の count/table グローバル + live range table）で
     kernel VA に変換し `krw_kreadbuf` / `krw_kwritebuf` でアクセス。`pm_write` は書き込み後に
     readback 検証。`pm_read` は canonical kernel アドレスなら直接 `krw_kreadbuf` にフォールバック。
   - 画面から hex アドレス / 長さ / hex bytes を入れて hex dump 表示・書き込み（書き込みはオプトイン時のみ）。
   - 上流再利用: Terminus demo に `pm_read/pm_write` そのものは無かった。`krw_socket.m` の
     socket carrier 設置コードが持つ task/pmap オフセットと 42-bit ページテーブル walking /
     physical aperture 解決を汎用化して再利用している（`krw_physical_aperture_globals` を
     `krw_private.[hm]` に追加）。demo の RemoteCall 用 VM コード（`mach_vm_*`）は RemoteCall の
     作業用メモリ確保用で、プロセスメモリ読み書きには使えなかった。
   - 制限: 39-bit (legacy) ターゲットには physical aperture が無いため `pm_*` は fail closed
     （v0.1 は 42-bit Duo ターゲットのみ対応）。転送長上限 1 MiB、UI 表示は先頭 4 KiB。
     user VA は 39-bit 範囲（`0x7fffffffff` 以下）のみ。
4. **スキャナ v0** —
   - 値タイプ: `i32` / `i64` / `f32` / `f64` / `u8`。
   - 新規 exact scan: 範囲は「rw- リージョン」「全 readable リージョン」「Memory タブで選択した
     リージョン」から選択。予算（MiB、1–256、既定 32）は **実際に読めたバイト数** の上限で、
     90 秒の時間上限・候補 100,000 件上限もある。上限到達時は incomplete（truncated）として表示。
   - 走査は値サイズにアラインしたオフセットのみ（unaligned 値は対象外）。1 MiB チャンクで読み、
     チャンク内に未マップページがあれば 16 KiB ページ単位にフォールバックして読めるページだけ走査。
     16 KiB ページ境界を跨ぐ値は 1 MiB チャンク境界が 8 の倍数なので取りこぼさない（予算で
     途中終了する場合を除く）。
   - Next Scan: 現在の候補を 1 件ずつ読み直し、入力した新しい値と exact 一致するものだけ残す
     （ゲーム内で値が変わった後の絞り込み）。候補は 5000 件まで UI 表示。
   - 候補を選択 → 値編集（Write Value、オプトイン時のみ）→ フリーズ（0.5 秒ごとに再書き込み、
     オプトイン時のみ。read-only に戻す / KRW 停止で自動的に一時停止）。
   - 走査はすべてカーネル R/W による外部読み取り。対象プロセスへの注入は無し。
5. **スクリプト（JavaScriptCore）** — アプリ内に `JavaScriptCore.framework` を埋め込み、ホスト側
   ワークキュー上で JS を実行。結果と `log()` は Log 画面へ。
   - API: `log(...)`, `mem.read(addr,size)`（バイト配列）, `mem.readHex(addr,size)`,
     `mem.write(addr, bytes|hex)`（オプトイン時のみ、read-only では例外）,
     `mem.scan(value, type, {maxBytes})`（rw- リージョンの新規 exact scan。UI のスキャナ状態は
     変更しない。最大 5000 件返却・既定 8 MiB・上限 64 MiB）, `mem.regions()`,
     グローバル `pid` / `name` / `readOnly`。
   - HTML5 モッドメニュー UI は未実装（v0.2 以降）。v0.1 はスクリプト実行とログのみ。
6. **オーバーレイ** —
   - **実機確認済みの SpringBoard RemoteCall 方式**（v0.1 で実装）:
     フルスクリーン window は SpringBoard 内で `objc_getClass("AXUIPassiveWindow")` して
     alloc → `initWithWindowScene:`。iPhone 18,3 / iOS 27.2.1 では `AXUIPassiveWindow` だけが
     `_ignoresHitTest=0x1` を返し、下のアプリへタッチが貫通する（通常の UIWindow +
     `userInteractionEnabled=NO` 等では貫通しない）。
     - `windowLevel` は KVC `setValue:forKey:@"windowLevel"` + `NSNumber numberWithInt:1000000`。
     - 左上 80×80 の小さな interactive な UIWindow（`windowLevel` 1000001、`frame` は
       `NSValue valueWithBytes:objCType:"{CGRect={CGPoint=dd}{CGSize=dd}}"` + KVC `frame`）に
       EXIT ボタンを置き、タップで `[UIApplication sharedApplication] terminateWithSuccess`
       を呼んで respring する（target/action は `addTarget:action:forControlEvents:` に
       SpringBoard の UIApplication と `terminateWithSuccess` セレクタを渡す）。
     - 見た目: 半透明赤 tint（`redColor`, alpha 0.28）、中央ラベル「KRW Engine」（白・bold 30pt）、
       下端バー（黒 alpha 0.55・高さ 64pt）＋ラベル「KRW Engine v0.1 - overlay ON」（白・14pt）。
       Auto Layout anchor で配置（RemoteCall は GPR 引数＋`atof()` で d0 に 1 個の double を渡せる
       ため、CGRect を直接渡さず制約ベースにしている）。
     - window には `accessibilityIdentifier`（`KRWEngineOverlay` / `KRWEngineExit`）を付与し、
       ON/OFF は SpringBoard の `UIApplication.windows` を走査して既存 window を再利用 / `setHidden:`。
       アプリ再起動後も二重生成せず、ON/OFF 可能。
     - ON 後は上流 demo と同様に RemoteCall の後処理で SpringBoard の状態を復元するため、
       オーバーレイはアプリ終了 / バックグラウンド後も残る。OFF は KRW がアクティブな前景時のみ
       可能（再起動後は再度 Run Exploit が必要）。read-only モードでもオーバーレイは使用可能
       （SpringBoard の window を操作するだけで、ゲームメモリには触れない）。
   - **アプリ内プレビュー**: Overlay 画面に同じ見た目（tint・中央ラベル・下端バー・EXIT・
     ESP サンプル枠）の簡易プレビューを表示。v0.1 ではゲーム上 ESP 描画は未実装で、v0.2 で
     同じ AXUIPassiveWindow + RemoteCall パイプラインに ESP ボックス描画を追加する想定。
     現在の native オーバーレイは tint + ラベル + バー + EXIT のみ。
7. **ログ** — Log 画面（直近 800 行、コピー / クリア）＋ `Documents/krw-engine.log`
   （Files アプリから取得可: `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace`）。

## ビルド

GitHub Actions（`.github/workflows/build.yml`）:

- `push`（main）/ `pull_request` / `workflow_dispatch` で `macos-latest`（Xcode 26.6 / iOS 26.5 SDK）
  が Release ビルド（`CODE_SIGNING_ALLOWED=NO`）→ `Payload/KRWEngine.app` を zip → `KRWEngine.ipa`。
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

1. アプリ起動 → **Exploit** タブ → **Run Exploit**。初回は kernelcache ダウンロードのため
   ネット接続が必要（アプリは前景のまま待つ）。成功すると `KRW ready`、layout、`pm self-test PASS`
   が表示され、Processes が自動更新される（この時点では read-only）。
2. **Process** タブで pid / 名前を確認し、対象行をタップしてアタッチ（例: SpringBoard、ゲーム）。
3. **Memory** タブ: アタッチ直後に vm_map リージョンが表示される。リージョンをタップすると
   Scanner の「selected region」範囲に設定される。hex アドレスと長さで Read Memory（例:
   Mach-O ヘッダは `0x100000000` 付近、`mh_magic` = `0xfeedfacf`）。書き込みたい場合は
   Exploit タブで Memory writes を ON にしてから Write Memory。
4. **Scanner** タブ: タイプ・値・範囲・予算を入れて **New Scan**。ゲーム内で値を変えたら新しい値を
   入れて **Next Scan**。候補をタップして **Write Value** / **Freeze**（どちらもオプトイン時のみ）。
5. **Tools → Script**: JavaScriptCore で `mem.*` API を使ったスクリプトを実行（出力は Log 画面）。
6. **Tools → Overlay**: プレビュー確認後、Toggle ON で SpringBoard に AXUIPassiveWindow オーバーレイ
   ＋ EXIT ボタンを設置（15–30 秒程度）。ホームやゲームを前面にしても赤 tint + ラベル + 下端バーが
   出て、タップが下のアプリに貫通するか確認。EXIT（左上 80×80）で respring。Toggle OFF で非表示。
7. アプリをバックグラウンドへ送ると KRW は自動 deinit され、kernel 状態を復元する
   （オーバーレイ window は残る）。書き込みゲートも閉じる。

## 実機検証状況（重要）

このリポジトリの作業環境は Windows で実機・Xcode が無いため、**GitHub Actions でコンパイルと
IPA 生成が成功すること以外はすべて未検証**。以下はオーナーが実機で確認する項目:

- iPhone 18,3 / iOS 27.2.1 (24B156) での KASLR 復旧・ANE exploit・socket carrier 確立
  （上流 Terminus の検証済み機種リストに無いため最初の確認点。上流は実行時導出方式で、
  24B156 は他機種で検証済み）。
- `pm_read` / `pm_write` セルフテスト（own process の読み書き）と、ゲーム/SpringBoard の
  ユーザー VA 読み書き。特に physical aperture 経由の **書き込み** は上流が read のみ検証して
  いた経路なので、readback 検証が通るか要確認。失敗時は Log の `pm self-test FAIL: ...` を参照。
- vm_map リージョン列挙のオフセット（下記調査メモ参照）。検証失敗時は `regions` エラーが
  Log に出る（fail closed）。
- プロセス一覧（allproc / pidhash）でゲームや SpringBoard が見えるか、アタッチして操作できるか。
- スキャナ: 速度（socket carrier は 8 bytes/recv のため遅い）、ヒット精度、Next Scan、編集、
  フリーズの再書き込み、予算 / タイムアウト / incomplete 表示。
- JavaScriptCore スクリプト（`mem.read/write/scan/regions`、read-only 時の write 拒否）。
- オーバーレイ: AXUIPassiveWindow が実際にタッチ貫通するか、tint / 中央ラベル / 下端バーの表示、
  EXIT ボタンで respring するか（frame の KVC/NSValue と target/action が実機で動くか）、
  ゲームの上に出るか、アプリ終了 / バックグラウンド後も残るか、OFF で消えるか、RemoteCall の
  watchdog 余裕（6 秒 pause × 2 + 1 秒 checkin）。動作しない場合は Log の `RC DUO ...` 最初の
  FAIL 行と `AXUIPassiveWindow` の有無を確認。
- バックグラウンド遷移時の `krw_deinit`、同一ブート内での再 Run Exploit、書き込みオプトインの
  セルフテスト。

### 24B156 / iPhone 18,3 向け調査メモ

- 上流 Terminus は device_profiles を実行時には読み込まない。`libgrabkernel2` が
  `hw.machine` / `kern.osversion` から appledb.dev 経由で exact kernelcache を取得し、
  `kernel_layout.c` が Mach-O ownership・chained pointer・ARM64 命令パターンから kernel globals と
  RemoteCall オフセットを導出する。iPhone 18,3 用の追加プロファイル値は不要という設計。
  `24B156` は検証済み機種と同じ build。
- proc フィールド（`demo_target.m`）: pid `0x60`, pid_hash_link `0xa0`, proc_ro `0x18`,
  proc_ro_task `0x8`, list_next `0x0` / le_prev `0x8`。task map `0x28`, vm_map pmap `0x58`,
  pmap root `+0/+8`（`krw_socket.m` で実機検証済み）。
- **vm_map / vm_map_entry オフセット（v0.1 で追加、実機未検証）**: 公開 XNU `xnu-12377.121.6` の
  `osfmk/vm/vm_map_xnu.h` / `vm_map_store_internal.h` の構造定義から算出。
  - `_vm_map`: `ilock` 0x0–0xF、`unlink_timestamp` 0x10、`vm_map_header` 0x18、
    `links.next` 0x18、`links.prev` 0x20、`links.start` 0x28、`links.end` 0x30、
    `nentries` 0x40、`vm_map_store_root` 0x48、`pmap` 0x58。
    この計算結果が Terminus の socket carrier が実機検証済みの `map+0x58 = pmap` と一致するため、
    24B156 もこの XNU レイアウト系と判断している。
  - `vm_map_entry`: `links.next` 0x0、`links.prev` 0x8、`start` 0x10、`end` 0x18、
    `links.lock` 0x20、`links.chunk` 0x24、object union 0x28（bit1 = is_sub_map）、
    vme_alias/offset 0x30、flags 0x38（`protection` は arm64e で bits 7–9、`VM_PROT_READ=1`,
    `WRITE=2`, `EXECUTE=4`）、wired_count 0x3C。
  - リストは `&map->hdr.links`（map+0x18）を sentinel とする循環リスト。`KREReadRegions` は
    nentries 上限・start<end・範囲上限を検証し、不正なら fail closed。
- もし実機で layout 導出や pm / regions が失敗する場合は Log の最初の失敗箇所を確認:
  1. kernelcache ダウンロード失敗（ネットワーク / ATS / appledb 応答）。
  2. KASLR 解決失敗（上流は 12 distinct return addresses 等の票条件で fail closed）。
  3. `layout resolution failed: ...` / `layout resolved: ...` の内容。
  4. `pm self-test FAIL: ...`、`regions ... failed: ...`、`RC DUO ...` の最初の FAIL 行。
- ビルドは上流の Xcode 27.2 ではなく GitHub の `macos-latest`（Xcode 26.6 / iOS 26.5 SDK）で
  行う。deployment target は 16.0。`ARCHS = arm64e` は上流同様に必須（Duo RemoteCall は
  `krw_duo_pac_self_test` で arm64 スライスを拒否する）。

## 構成

```
KRWEngine.xcodeproj/            Xcode プロジェクト（scheme: KRWEngine）
app/
  KRWEngineApp.swift            SwiftUI App / AppDelegate
  EngineModel.swift             状態管理・シリアル実行キュー・スキャナ/フリーズ/スクリプト
  ContentView.swift             Exploit / Process / Memory / Scanner / Tools(Script,Overlay,Log)
  bridging_header.h             Swift bridging header
  engine_bridge.[hm]            exploit 実行・プロセス/メモリ/リージョン/オーバーレイのブリッジ
  engine_log.[hm]               画面ログ + Documents/krw-engine.log
  engine_process.[hm]           allproc / pid hash プロセス列挙
  engine_mem.[hm]               pm_read/pm_write・vm_map リージョン・値変換・スキャナ
  engine_script.[hm]            JavaScriptCore ホスト + mem API ブリッジ
  demo_target.[hm]              Terminus demo 由来の live layout 解決
  remotecall/                   Terminus demo 由来の Duo RemoteCall + AXUIPassiveWindow overlay
  info.plist / Assets.xcassets
sources/krw/                    Terminus KRW API（krw_private に aperture accessor 追加）
sources/kaslr/                  Terminus KASLR slide + kernel layout 導出
third_party/                    libgrabkernel2 (MIT), partial (MIT)
resources/                      HWX テンプレート 12 個
.github/workflows/build.yml     ビルド + IPA + Release
_tools/gen_xcodeproj.py         pbxproj 生成スクリプト（開発用）
```

## Credits / License

KRW Engine は [Revealer-team/Terminus](https://github.com/Revealer-team/Terminus)（GPL-3.0）を
土台にした派生物。`LICENSE.txt`（GPL-3.0）と上流の credits を保持する。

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
