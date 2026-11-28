# Inkling

2人のホーム画面に、手書きの一枚を置き合う iPhone のアプリ（仮称）。チャットのように速さを競わず、手紙のようにそっと届く。

- 要件（デザイン・機能・技術）: [docs/requirements.md](docs/requirements.md)
- 今の段階: 試作 M0（自分の端末だけで動かす）と M1（ウィジェットのプッシュの試し打ち）

## ブランチ

- `develop`：開発のブランチ（GitHub の既定のブランチ）。作業はここから `feat/…`・`fix/…` を切り、PR で `develop` に入れる
- `main`：正式に出すときだけのブランチ。App Store に出す版を `develop` から PR で入れる。ふだんの作業では触らない

## 作り方

XcodeGen で Xcode のプロジェクトを作る。`Inkling.xcodeproj` は生成物なのでコミットしない。

```sh
xcodegen generate
open Inkling.xcodeproj
```

- iOS 26 から。Xcode 27 で作っている
- 署名のチームは `Config/Base.xcconfig` の `DEVELOPMENT_TEAM`。手元だけで変えるときは `Config/Secrets.xcconfig` に書く（コミットしない）

## 試作でできること（M0）

1. 紙に描く（紙の形は左上のメニューで、相手のウィジェットの小・中・大を選ぶ）
2. 「投函」で App Group に置き、ウィジェットを描き直させる
3. 投函した一枚が、描いた順に再生される
4. ウィジェット（小・中・大・ロック画面の長方形）に最新の一枚が出る。暗い表示、ロック画面の白一色、着色したホーム画面に合わせて描き分ける

## ウィジェットのプッシュの試し打ち（M1）

実機で行う（シミュレータに届くかは未確認）。

1. Apple Developer の「Keys」で APNs の鍵（.p8）を作り、リポジトリの外に置く
2. 実機にアプリを入れ、ホーム画面にウィジェットを置く
3. アプリの右上の「試作の道具」でトークンを写す
4. Mac で送る

```sh
swift scripts/send-widget-push.swift --token <トークン> --key-id <鍵の ID> --team-id NL9ZXK2SGR --key ~/keys/AuthKey_XXXX.p8
```

送った時刻と、ウィジェットが描き直された時刻を記録して、届くまでの時間と1日に届く回数を測る。
WidgetKit の開発者モード（設定 → デベロッパ）では更新の上限が外れるので、本番に近い届き方は開発者モードを切って別に測る。
