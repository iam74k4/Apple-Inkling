# Inkling

ふたりのホーム画面に、手書きの一枚を置き合う iPhone のアプリ（仮称）。親友とも、恋人とも、家族とも。相手は何人でも持てて、どの相手とも2人ずつ送り合う。

- 要件（デザイン・機能・技術）: [docs/requirements.md](docs/requirements.md)
- 実機で確かめること（テストの観点）: [docs/device-test.md](docs/device-test.md)
- TestFlight と App Store への出し方（CI/CD）: [docs/release-flow.md](docs/release-flow.md)
- 今の段階: 試作 M0（自分の端末だけで動かす）・M1（ウィジェットのプッシュの試し打ち）・M2 の一歩目（iCloud の共有で、ふたりで送り合う）

## ブランチ

- `develop`：開発のブランチ（GitHub の既定のブランチ）。作業はここから `feat/…`・`fix/…` を切り、PR で `develop` に入れる（squash）。**マージすると TestFlight に届く**
- `main`：正式に出すときだけのブランチ。App Store に出す版を `develop` から PR で入れる（merge commit）。**マージすると App Store の審査に出る**。ふだんの作業では触らない

流れと一度だけの準備は [docs/release-flow.md](docs/release-flow.md)。

## 作り方

XcodeGen で Xcode のプロジェクトを作る。`Inkling.xcodeproj` は生成物なのでコミットしない。

```sh
make open      # xcodegen generate して Xcode で開く
make test      # アプリのテストをシミュレータで動かす
make ci        # CI（build）と同じ確認（ビルド・テスト・版・提出用のアーカイブ）
```

- iOS 26 から。Xcode 27 で作っている
- 署名のチームは `Config/Base.xcconfig` の `DEVELOPMENT_TEAM`。手元だけで変えるときは `Config/Secrets.xcconfig` に書く（コミットしない）

## 試作でできること（M0）

1. 紙に描く（紙の形は左上のメニューで、相手のウィジェットの小・中・大を選ぶ）
2. 「投函」で App Group に置き、ウィジェットを描き直させる
3. 投函した一枚が、描いた順に再生される
4. ウィジェット（小・中・大・ロック画面の長方形）に最新の一枚が出る。暗い表示、ロック画面の白一色、着色したホーム画面に合わせて描き分ける

## ふたりで送り合う（M2 の一歩目。シミュレータ2台）

一枚は、招待した人の iCloud の共有ゾーンに置き、CKSyncEngine で同期する（要件 T-2）。中継（知らせ・描いています）はまだ無いので、
アプリを開いている間に届く速さと、ウィジェットに入るところまでを試す。本番と同じ iCloud（開発用の環境）を使う。

用意（一度だけ）:

1. iCloud のコンテナ `iCloud.com.iam74k4.Inkling` を、Apple Developer のチームに作る（Xcode の自動署名で作るか、Developer のサイトの Identifiers → iCloud Containers で作る）。コンテナは一度作ると消せない
2. 別々の Apple ID を2つ用意し、シミュレータ2台（例：iPhone 18 Pro と iPhone 17 Pro）の設定アプリで、それぞれ iCloud にサインインする

試し方:

1. 2台にアプリを入れ、上の宛先のメニュー →「相手を招待…」で名前を入れる
2. 1台目で「招待する」→「リンクをコピー」
3. 2台目の「もらったリンク」に貼り付けて「参加する」（Mac とシミュレータのクリップボードはつながっている。`xcrun simctl openurl <2台目> <リンク>` で開くと、iOS の参加の画面からも試せる）
4. 宛先が相手の名前に変わったら、片方で描いて投函する。もう片方のアプリの綴りとウィジェットに届く
5. 届かないときは、設定 → 試作の道具 →「いますぐ iCloud から取る」（シミュレータでは iCloud の知らせが届かないことがある）

招待のリンクは一度だけ使える（iOS 18 の one-time URL）。相手は何人でも足せる（宛先のメニュー →「相手を足す…」。3つ目の Apple ID があれば、3台で試せる。要件 F-1）。
解除は相手ごとで、その相手との一枚が、ふたりの端末と iCloud から全部消える（要件 T-18）。

### 本番に移す前に（CloudKit Console）

通報（要件 F-9・T-19）は、公開のデータベースに `Report` を作る。公開のデータベースの記録の型は、はじめは誰でも読める（`_world` に Read が付く）。
このままスキーマを本番に移すと、通報された絵と、描いた人の ID を、ほかの利用者が読めてしまう。本番に移す前に、次の手順で「作れるが読めない」にする。

1. 開発用の環境で一度通報して、`Report` の型を作る（アプリから作ると、型が自動でできる）
2. CloudKit Console → Schema → Security Roles で、`Report` の権限を次のようにする

   | 役割 | Create | Read | Write |
   | --- | --- | --- | --- |
   | `_world`（サインインしていない人も含む全員） | | | |
   | `_icloud`（サインインしている人） | ✓ | | |
   | `_creator`（その通報を作った人） | | ✓ | ✓ |

3. 一覧で見られるように、Indexes で `Report` の `recordName` に Queryable の索引を足す
4. 別の Apple アカウントのシミュレータから `Report` を読めないことと、Console の Records では読めることを確かめてから、Deploy Schema Changes で本番に移す

運営は CloudKit Console の Records で、本番の環境の `Report` を見る。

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
