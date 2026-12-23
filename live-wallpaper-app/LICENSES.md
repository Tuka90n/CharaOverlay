# ライセンス表記

## TrollSpeed（土台）

本アプリは Lessica 氏の TrollSpeed を土台として改変したものです。
TrollSpeed は MIT License で配布されています。全文は同梱の `LICENSE`
ファイル（Copyright (c) 2023 Lessica）を参照してください。
流用した主な部分: HUDプロセスの起動方式（rootでのposix_spawn、
assistivetouchd型初期化）、全画面システムウィンドウと
SBSAccessibilityWindowHostingControllerへの登録、BackBoard HID
イベント注入、jetsam優先度ヘルパー、回転追従、entitlements、
ldid疑似署名による.tipa化手順。

## KIF（sources/KIF/）

タッチ合成に使う KIF の一部ファイル（UITouch-KIFAdditions,
IOHIDEvent+KIF）を TrollSpeed 経由で同梱しています。
各ファイル冒頭のとおり Square, Inc. のコントリビューターライセンス
契約に基づきます（KIF本体は Apache License 2.0 で公開されています）。

## プライベートAPIヘッダ（headers/）

Apple のプライベートフレームワーク用ヘッダ宣言を含みます。
一部には Apple Inc. や Watanabe Toshinori 氏の著作権表示が
そのまま残っています。

## 新規コード

以下は LiveWallpaperLoop のために新規に書いたコードです。
`sources/COStore.h/.mm`, `sources/LWPoster.h/.mm`, `sources/HUDRootViewController.mm`（ループ常駐）,
`sources/RootViewController.h/.mm`, `supports/hudapp-bridging-header.h`
（設定キー定義）, `.github/workflows/build.yml`, `README.md`。

OverlayKit および IOSFullScreenOverlayWindow-TrollStore のコードは
ライセンスが明示されていないため一切コピーしていません。

## 壁紙データ形式について（クリーンルーム）

Blossom（AGPL-3.0）や Nugget（AGPL-3.0）等の既存の動画壁紙ツールの
コードは一切コピーしていません。本アプリが使うのは、PosterBoard の
データコンテナ内にある Live Photo 壁紙データの配置
（PRBPosterExtensionDataStore 配下の output.layerStack と
portrait-layer_settling-video.MOV 等のファイル名）という、
相互運用に必要な事実のみで、列挙・差し替え・ループの実装は
すべて新規に書いたものです（sources/LWPoster.h/.mm）。
