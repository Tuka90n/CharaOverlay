# キャラ常駐（CharaOverlay）

TrollStore環境（iOS 17.0 / iPadOS 17.0、完全脱獄不要）で、透過PNG/GIFの
キャラクターを他のアプリより前面に常駐表示するアプリの初期版です。

> **重要**: このソースはLinux環境で作成されており、コンパイル確認も
> 実機動作確認もまだ行われていません。ビルドが通ること、iOS 17.0の
> 実機で常駐表示できることは、どちらも未検証です。実機テスト手順と
> 未検証項目を必ず読んでください。

## 機能（v1.2.0）

- 他のアプリより前面にキャラクターを常駐表示
- 写真ライブラリ／ファイルから透過PNG/GIFを登録（PNGは長辺1024pxまで縮小保存、GIFは原寸保存しHUDでフレームを512px以下・約20fps以下に抑えて再生）
- 複数キャラクターの保存・切り替え・削除・同時表示（キャラごとに表示ON/OFF）
- キャラごとの表示位置（ドラッグ）、サイズ、透明度の変更
- タッチ透過モード（キャラへのタッチも下のアプリへ通す）
- 縦画面・横画面への対応（位置は画面比率で保存）
- 表示／非表示の切り替え
- 低メモリ設計（静止画はイベント駆動、画像はImageIOサムネイルで最大1024pxに抑えて読み込み。GIF再生中はフレームタイマーが動くためバッテリー消費が増えます。非表示・ロック中は停止）
- 異常時の安全停止（設定アプリの「常駐表示を安全に停止」）
- 日本語UI
- ネットワーク通信なし

将来拡張（Live2D、まばたき、口パク、表情変化、AI音声会話、
キャラクターごとの性格設定、音声合成連携）は**未実装**です。

## アーキテクチャ

Lessica氏の TrollSpeed（MIT License）を土台にしています。

- 単一バイナリの二重モード: 引数なし＝設定アプリ、`-hud`＝常駐表示
  プロセス。設定アプリが persona override で root としてHUDを
  `posix_spawn` します（rootでないとアンロック時にSpringBoardに
  殺されるため、TrollSpeedの方式を踏襲）。
- HUDプロセスは `GSInitialize` / `BKSDisplayServicesStart` /
  `UIApplicationInitialize` / `__completeAndRunAsPlugin` で起動し、
  全画面 `UIWindow`（windowLevel 10000010、`_isSystemWindow`,
  `_isSecure`）を `SBSAccessibilityWindowHostingController` に登録して
  他アプリより前面に出します。
- タッチは BackBoard HID コールバック＋AXEventRepresentation＋
  KIFのUITouch合成で注入され、キャラの矩形内だけが受け取ります。
  タッチ透過モードでは `HUDMainWindow._ignoresHitTest` が真になり、
  ウィンドウ全体がタッチを素通しします。
- jetsam優先度を上げるヘルパー（TrollSpeed同梱）をHUD起動時に
  ベストエフォートで呼びます。
- 回転は `FBSOrientationObserver` で追従し、ビューを回転させます。
- ロック中は非表示、アンロックで再表示。アプリが削除されたら
  HUDも自動終了します。SpringBoard再起動時は再有効化して終了します。
- entitlements は TrollSpeed のセットを維持しています
  （`supports/entitlements.plist`）。削ると前面表示・常駐が壊れる
  可能性があるため、初期版では削っていません。

### 設定と画像の保存場所

設定アプリ（mobile）とHUDプロセス（root）の両方から読める場所として、
次を使います。

- `/var/mobile/Library/CharaOverlay/settings.plist` … 設定全体
- `/var/mobile/Library/CharaOverlay/characters/<UUID>.png` … キャラ画像

設定変更は plist への書き込み＋Darwin通知
（`app.charaoverlay.notification.hud.reload`）でHUDへ即時反映され、
ドラッグ終了時の位置保存は逆向き通知で設定アプリへ伝わります。
rootが書いたファイルは所有者を mobile（501）へ戻し、モード0644
（ディレクトリ0755）にします。

## ビルド手順（GitHub Actions）

Apple Developerアカウントや証明書は不要です。

1. GitHubに新しいリポジトリを作成する（公開リポジトリなら
   macOSランナーは無料枠で使えるのが一般的です。非公開の場合は
   無料分の分数制限に注意してください）。
2. このソース一式をリポジトリのルートにpushする
   （`.github/workflows/build.yml` がルート直下にある状態）。
3. GitHubのリポジトリ画面で「Actions」タブを開き、
   「Build CharaOverlay (.tipa)」→「Run workflow」で実行する
   （mainブランチへのpushでも自動実行されます）。
4. 完了したら実行結果ページ下部の Artifacts から
   `CharaOverlay-tipa` をダウンロードし、中の
   `CharaOverlay_1.0.tipa` を取り出す。

ワークフローは macos-14 ランナー＋Xcode 15.4 で
署名なしビルド（`CODE_SIGNING_ALLOWED=NO` など）を行い、
ldidで疑似署名＋entitlements埋め込みをして `.tipa` 化します。
Macをお持ちの場合は `./build.sh` でも同じものが作れます
（要Xcodeとldid）。

## TrollStoreへのインストール

1. `.tipa` ファイルをiPhone／iPadへ送る（AirDrop、ファイルアプリ等）。
2. TrollStoreアプリを開き、右上の「+」から `.tipa` を選ぶ
   （ファイルアプリで `.tipa` を長押し→共有→TrollStoreでも可）。
3. インストール後、ホーム画面の「キャラ常駐」を起動する。
4. 「写真からPNGを登録」または「ファイルからPNGを登録」で
   透過PNGを登録し、「常駐表示を開始」を押す。

## 実機テストチェックリスト

未検証のため、以下を順に確認してください。問題があれば、どの項目で
何が起きたか（クラッシュ、表示されない、タッチが効かない等）を
記録してください。

- [ ] GitHub Actionsのビルドが成功し、`.tipa` が生成される
- [ ] TrollStoreでインストールでき、起動して設定画面が表示される
- [ ] 写真から透過PNGを登録でき、一覧にサムネイルが出る
- [ ] ファイルから透過PNGを登録できる
- [ ] 複数登録して切り替え・削除ができる
- [ ] 「常駐表示を開始」で他アプリ（Safari等）の前面にキャラが出る
- [ ] ドラッグでキャラを移動でき、離した位置に留まる
- [ ] キャラ以外の場所のタッチが下のアプリに届く
- [ ] タッチ透過ONでキャラの上でも下のアプリを操作できる
- [ ] サイズ・透明度スライダーが表示に反映される
- [ ] 表示OFF／ONが効く。表示位置リセットが効く
- [ ] 横画面に回転してもキャラが表示され、位置が大きくずれない
- [ ] ロック→アンロック後も表示が戻る
- [ ] ホームに戻る／アプリ切替でも表示が消えない
- [ ] 「安全に停止」で確実に消え、再開始できる
- [ ] 長時間（1時間以上）で消えたり、発熱・電池消費が異常でないか
- [ ] iPad（iPadOS 17.0）でも同様に動くか
- [ ] アプリを削除すると常駐表示も消えるか

## 既知の制限・未検証項目

- **コンパイル未確認**: 作成環境にXcode/iOS SDKがないため、
  ソースの静的チェックのみ実施。ビルドエラーが出た場合は
  エラーログを基に修正が必要です。
- **iOS 17.0実機未検証**: TrollSpeed自体も「TrollStore対応の全iOSで
  動くはず」という主張までで、17.0実機保証はありません。
- entitlementsはTrollSpeedのセットそのままです（必要最小限への
  絞り込みは実機検証後）。
- HUDプロセスはrootで常駐します。表示が暴走した場合は設定アプリの
  安全停止、それでも駄目なら再起動で止まります。
- 起動直後のスプラッシュ画面はありません（黒画面が一瞬出る場合あり）。
- アイコンは仮のものです。
- キャラ画像は登録時に長辺1024pxへ縮小されます。原寸保存はしません。
- スライダー操作は値を変えるたびに設定を保存・通知します。

## ライセンス

`LICENSE`（TrollSpeed、MIT）と `LICENSES.md` を参照してください。
OverlayKit / IOSFullScreenOverlayWindow-TrollStore のコードは
ライセンス不明のためコピーしていません。

<!-- CI retrigger: 2026-12-21 -->

v1.3.2: ロック解除後にキャラが消えたままになる問題への自己回復を追加。

LiveWallpaperLoop v1.0.0: Live Photo壁紙の動画差し替え＋ループ常駐。

ビルド再実行（ランナー確保失敗のため）。

ビルド再実行（ランナー確保失敗のため、3回目）。

ビルド再実行（ランナー確保失敗のため）。

ビルド再実行（ランナー確保失敗のため）。

ビルド再実行（ランナー確保失敗のため）。

ビルド再実行（ランナー確保失敗のため）。

ビルド再実行（ランナー確保失敗のため）。
