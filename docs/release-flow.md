# リリースフロー

`develop` を `main` へマージすると App Store の審査へ、release.yml を `develop` から手で走らせる
（`mode=testflight`）と TestFlight へ、あとは自動で進む（要件 S-7）。`develop` へのマージでは何も出ない（GitHub Actions の
macOS の実行を、出すときだけに使うため）。`main` へのマージのあとは、版のタグ（`v<MARKETING_VERSION>`）、アーカイブ、署名、App Store Connect へのアップロード、審査への提出、
配信後の GitHub Release まで、人が押すボタンは無い。

形は Apple-SaifuLog（`docs/release-flow.md`）に揃えている。ワークフロー・`make` のターゲット・Secrets の名前・
版とタグとビルド番号の決まりは同じ。違うのは次の 3 つ。

- develop のビルドを、TestFlight の**外部テストのグループに足してベータ版 App Review に出す**ところまで自動にした
  （`beta-distribute` ジョブ。ふたりで試す相手を、チームに入れずに招くため。下の「[外部テストで配る](#外部テストで配るふたりで試す)」）
- Inkling には診断画面・String Catalog の照合・UI テスト・コアのパッケージが無いので、その段を持たない
- シミュレータ向けのビルドとテストは、署名なしではなく**その場の署名（ad-hoc）**で作る（`Makefile` の `SIM_SIGNING`。
  署名なしだと iCloud のエンタイトルメントが入らず、起動して `CKContainer` を開いたところで落ちる）

> **現状（2026-12-27）:** TestFlight へ送る経路は通っている（develop へのマージで送っていたころのビルド 103・201。署名ありの
> アーカイブと、送る前のエンタイトルメントの照合も通った）。外部テストのグループ「ふたり」には、ビルド 201 を手で足して
> ベータ版 App Review に出し、通った。`asc.py beta-distribute` は、手元からビルド 201 に流して、出し済みの道
> （何も書き換えない）が通るのを確かめた。まだ一度も通していないのは、main へのマージ → App Store の審査
> （submit ジョブ）、配信後の tag-release、CI の beta-distribute ジョブ（次の `mode=testflight` で走る）。

---

## 全体像

```
作業ブランチ（feat/…・fix/…。develop から切る）
   │  PR（CI: build）── squash でマージ
   ▼
develop ─ 手動実行 ─▶ release.yml（mode=testflight）
   │                   upload（macOS: xcode-27）
   │                     承認済みの版でないかを App Store Connect で確かめ、
   │                     開発用の証明書を使い捨てのキーチェーンに取り込み、
   │                     make archive で署名ありの .xcarchive を作り、
   │                     make export-ipa で送らずに書き出してエンタイトルメントを照合し（いまは警告だけ）、
   │                     make upload で TestFlight へ送る（既定は社内テスト専用。
   │                     Variable TESTFLIGHT_EXTERNAL=true なら外部テストにも回せる形）
   │                   beta-distribute（Linux。TESTFLIGHT_EXTERNAL=true で、TESTFLIGHT_EXTERNAL_GROUP があるときだけ）
   │                     ビルドの処理を待ち、外部テストのグループ（「ふたり」）に足し、
   │                     CHANGELOG をテスト内容に入れ、ベータ版 App Review に出す
   │                   ▼
   │                 TestFlight（App Store の審査には出ない）
   │
   │  版を上げ、CHANGELOG を整える（作業ブランチで）
   ▼
PR: develop → main ─ auto-release.yml が、出る版を確かめる
   │  merge commit でマージ
   ▼
auto-release.yml ─ v<MARKETING_VERSION> を打つ ─▶ release.yml（main・tag=v<MARKETING_VERSION>）
                     upload（macOS）… 版・CHANGELOG・連番を確かめてから、上と同じ。ただし審査に出せる形で送る
                     submit（Linux）… ビルドの処理を待ち、版を用意し、
                                      CHANGELOG をリリースノートに入れ、審査に出す
                     ▼
                   Apple の審査 ─ 通れば自動で配信開始（AFTER_APPROVAL）
                     ▼
                   tag-release.yml（3 時間おき）
                     配信中の版を見つけたら、その版のタグに GitHub Release を作る
```

| 誰が | 何を |
|---|---|
| 自動（build.yml） | PR のたびに（マージの後の push では走らない） `make build`・`make build-tests`・`make test`（アプリのテストをシミュレータで）・`make check-version`・署名なしの `make archive`（提出物と同じ Release・実機向けの組み立てを、マージ前に一度通す。版・ビルド番号・アイコン・ウィジェットの拡張・iCloud の知らせと共有の設定がアプリに入っているかも見る） |
| 自動（release.yml、develop からの手動実行 `mode=testflight`） | アーカイブ（開発用の証明書で署名）、エンタイトルメントの照合（送らずに書き出す。いまは抜けていても警告だけ）、クラウド署名、**TestFlight** へアップロード（既定は社内テスト専用。`TESTFLIGHT_EXTERNAL=true` なら外部テストにも回せる形）。`TESTFLIGHT_EXTERNAL_GROUP` があれば、処理を待って**外部テストのグループに足し、ベータ版 App Review に出す** |
| 自動（auto-release.yml） | 出る版の確認（PR）、main へのマージで版のタグを打ち、release.yml を始める |
| 自動（release.yml、`tag`） | 版・CHANGELOG・連番の確認、上と同じアップロード（審査に出せる形）、処理待ち、バージョンの用意、リリースノート、**審査への提出** |
| 自動（tag-release.yml） | 配信を検知し、その版のタグに GitHub Release を作成 |
| 人 | 版を上げる、CHANGELOG を書く、**develop を main へマージする**、TestFlight へ送る（手動実行）、App Store Connect の Web でしかできない設定、CloudKit のスキーマを本番へ移す、リジェクトの対応 |

### ブランチ運用

- **`main`** はリリースする版だけ。**develop → main のマージがリリースになる。** リリースするつもりのない変更を main へ入れない。
- **`develop`** は統合ブランチ。直接コミットせず、作業ブランチからの PR でだけ変える。TestFlight へ送るときは release.yml を develop から手で走らせる。
- 作業ブランチは `develop` から切る（`feat/…`・`fix/…`）。作業ブランチ → develop は **squash** でマージする。
- **develop → main の PR は「Create a merge commit」でマージする。** squash すると、main にだけ存在するコミットができて
  develop と履歴が分かれ、次の develop → main から毎回 `Config/Base.xcconfig` と `CHANGELOG.md` で衝突する。
  main の Ruleset は merge しか許さないようにする（下の「[6. ブランチと保護ルール](#6-ブランチと保護ルール)」）。

### 二重に出さないための歯止め

- **版のタグ:** main へのマージで auto-release.yml が打つ。連番か（`v1.2.3` の次は `v1.2.4`・`v1.3.0`・`v2.0.0` のどれか）、`MARKETING_VERSION` と
  CHANGELOG の先頭の見出しがタグと同じかを確かめ、だめなら打たない（PR の `version` のチェックでも止まる）。release.yml も最初に同じ確認をするので、
  手で打ったタグもここで止まる。タグは打ち直さず、動かさない。その版が App Store Connect で承認済み以降なら、
  アップロードせずに notice を出して終わる（`asc.py state --require-open`）。
- **`mode=testflight`:** 審査に出した版（タグあり）や承認済みの版は、アーカイブの前に赤で止まり、版を上げるよう案内する
  （承認された版には、Apple が TestFlight 用のビルドも受け付けない）。古い実行の再実行（Re-run）は、古い中身を新しい番号で
  送らないように止まる。
- 審査に出す（submit ジョブ）のは main から `tag` を付けた実行だけ（job の `if` で明示）。`tag`・`mode=submit`・`mode=upload` を
  main 以外から走らせると、upload ジョブの最初で止まる。develop から送るのは、既定では社内テスト専用の
  ビルド（`testFlightInternalTestingOnly`）で、Apple が審査にも外部テストにも出させない。
  Variable `TESTFLIGHT_EXTERNAL=true` にしたリポジトリでは、develop のビルドも印を付けずに送る（外部テストに回すため）。
  そのビルドも submit ジョブは通らないので自動では審査に出ないが、App Store Connect の画面で版に手で紐づけると出せてしまう。
  **App Store の版には、`tag` を付けた実行が送ったビルドだけを紐づける**（submit ジョブが自動で行う。手では触らない）。
  develop のビルドを外部テストのグループに足して出す先は、TestFlight の**ベータ版 App Review**（`beta-distribute` ジョブ）で、
  App Store の審査ではない。
- 同じ版が審査待ち・審査中なら、submit ジョブはビルドを差し替えずに止まる。前の版が審査中・配信待ちのまま次の版を
  main へ入れると、前の版が片づいてから再実行するよう案内して止まる（App Store Connect は進行中の版を 1 つしか持てない）。
- release.yml は同時に 1 つしか走らない（`concurrency`）。前のアップロードを途中で打ち切らない。
  待っている実行が、後から来た実行に置き換えられて取り消されることもない（`queue: max`）。

---

## 一度だけの準備

### 1. Apple 側で用意するもの

配布用の証明書（Apple Distribution）やプロビジョニングプロファイルを手で作る必要は**無い**。App Store 向けの署名は
export の段階で Xcode が用意する（自動署名 + クラウド管理の配布証明書）。手で用意する証明書は、アーカイブの署名に使う
開発用の証明書（Apple Development）の .p12 だけ（下の「[署名ありのアーカイブ](#署名ありのアーカイブ)」）。

| もの | どこで | 補足 |
|---|---|---|
| **アプリの Bundle ID** | Certificates, Identifiers & Profiles → Identifiers | `com.iam74k4.Inkling`（Explicit）。**iCloud**（CloudKit。コンテナ `iCloud.com.iam74k4.Inkling`）・**Push Notifications**・**App Groups**（`group.com.iam74k4.Inkling`）をオンにする |
| **ウィジェットの Bundle ID** | 同じ | `com.iam74k4.Inkling.Widgets`（Explicit）。アプリと同じ **iCloud**（同じコンテナ。♡ のボタンが iCloud に直に書く）・**Push Notifications**（ウィジェットのプッシュ）・**App Groups**（同じグループ）をオンにする |
| **通知サービス拡張の Bundle ID** | 同じ | `com.iam74k4.Inkling.Notifications`（Explicit）。アプリと同じ **iCloud**（同じコンテナ。届いた一枚を iCloud から取る）・**App Groups**（同じグループ）をオンにする。Push Notifications は要らない。2026-12-06 に足した（docs/relay.md） |
| **アプリレコード** | App Store Connect → アプリ → **+** → 新規 App | プラットフォーム iOS、プライマリ言語は日本語、Bundle ID は上のもの、SKU は任意（例 `inkling-ios`）。名前は要件 S-1（商標）を調べてから |
| **端末の登録（1 台以上）** | Certificates, Identifiers & Profiles → Devices | アーカイブは開発用のプロファイルで署名するので、チームに登録した端末が 1 台も無いとプロファイルを作れない |
| **開発用の証明書（.p12）** | Xcode → 設定 → Accounts → Manage Certificates… | 書き出し方は「[署名ありのアーカイブ](#署名ありのアーカイブ)」 |

手元の Xcode で一度実機に入れていれば、Bundle ID と Capability と端末は自動で登録されている。CI の export は**自動署名でも
アプリ ID の登録や Capability の変更はしない**ので、登録されているかを Identifiers で確かめておく（足りないと、release.yml の
アーカイブか書き出しで、プロファイルを作れずに止まる）。

### 2. App Store Connect API キーを作る

App Store Connect → **ユーザとアクセス** → **統合** → **App Store Connect API** → チームキー → **+**。

- ロールは **Admin**。CI の export は、クラウド管理の配布証明書を API キーの権限で作る・使う。これには Admin が要り、
  App Manager や Developer だと「Cloud signing permission error」で止まる。Admin はアップロード、バージョンの作成、
  審査への提出の権限も含むので、キーは 1 本で足りる
- チームキーなので、Apple-SaifuLog と同じキーを使ってもよい（.p8 を手元に残しているなら）。漏れたときに片方だけ止められるよう、
  分けてもよい
- **.p8 ファイルは一度しかダウンロードできない**。リポジトリは公開なので、.p8 をリポジトリに置かない（`.gitignore` で除外済み）

### 3. Environment（`release`）の Secrets に入れる

リポジトリ Secrets ではなく **Environment Secrets** に置く。App Store へ提出できる鍵なので、読める範囲を保護ルールの
掛かったブランチ（main と develop）のコードだけに絞るため。

1. Settings → **Environments** → New environment → 名前は `release`
2. **Deployment branches and tags** を `Selected branches and tags` にし、ブランチの `main` と `develop` だけを許可する
   - タグは足さない。作業ブランチのコミットにも打てるため
   - develop は TestFlight のために要る。develop を足すと、審査に出すのを main に限っているのは Environment ではなく
     ワークフローの条件（submit ジョブの `if` と、upload ジョブの「出す版かどうかを判定」）になる。その条件を develop で外されないことは
     develop の Ruleset（直接 push できず、PR と `build` が必須。承認は 0 人）に頼っている。`.github/workflows/` を変える PR は、
     develop へマージする前に差分を自分で見る
   - 作業ブランチ（`feat/*` など）は足さない。保護ルールの無いブランチから Admin 権限の鍵を読めるようになるため
3. **Environment secrets** に下の表を登録する

**Required reviewers は付けないこと。** release.yml の実行のたびと、tag-release の 3 時間おきの cron が承認待ちで止まる。

| Secret 名 | 中身 |
|---|---|
| `ASC_API_KEY_ID` | API キーのキー ID（10 文字の英数字） |
| `ASC_API_ISSUER_ID` | Issuer ID（UUID 形式） |
| `ASC_API_KEY_P8` | .p8 ファイルの中身そのまま（`-----BEGIN PRIVATE KEY-----` から末尾まで） |
| `APPLE_DEV_CERT_P12_BASE64` | 開発用の証明書（Apple Development）の .p12 を base64 にしたもの（`base64 -i <ファイル>` の出力） |
| `APPLE_DEV_CERT_P12_PASSWORD` | その .p12 を書き出したときに付けたパスワード |

### 4. 振る舞いを変えたいとき（Variables、任意）

秘密ではないので、**リポジトリの** Variables に置く（Settings → Secrets and variables → Actions → Variables）。
`ASC_AUTO_SUBMIT` は submit ジョブの job-level `if` で読んでいて、そこは Environment が解決される前に評価されるため、
Environment 側に置くと効かない。`TESTFLIGHT_EXTERNAL_GROUP` は upload ジョブの中で読み、beta-distribute ジョブはその値を
受け取って動くので、どちらに置いても効く（ほかと揃えて、リポジトリの Variables に置く）。

| 変数名 | 既定 | 効果 |
|---|---|---|
| `ASC_AUTO_SUBMIT` | （未設定 = 提出する） | `false` にすると、main へマージしてもアップロードだけして審査に出さない。手動実行で `tag` を入れて `mode=submit` を選んだときは、この値に関係なく提出する |
| `ASC_RELEASE_TYPE` | `AFTER_APPROVAL` | `MANUAL` にすると、審査を通っても自分で配信開始を押すまで公開されない（押すまで GitHub Release もできない） |
| `TESTFLIGHT_EXTERNAL` | （未設定 = 社内テスト専用） | `true` にすると、`mode=testflight` のビルドを社内テスト専用の印を付けずに送り、TestFlight の外部テストに回せるようにする。Inkling は `true`（ふたりで試す相手を、チームに入れずに外部テストで招くため。下の「[外部テストで配る](#外部テストで配るふたりで試す)」）。`true`・`false` 以外の値は、upload ジョブの最初で止まる |
| `TESTFLIGHT_EXTERNAL_GROUP` | （未設定 = 外部テストのグループには足さない） | 外部テストのグループの名前（Inkling は `ふたり`）。`TESTFLIGHT_EXTERNAL=true` のとき、`mode=testflight` のビルドを、処理を待ってこのグループに足し、テスト内容（`CHANGELOG.md` の先頭の節）を入れて、ベータ版 App Review に出す（beta-distribute ジョブ）。`TESTFLIGHT_EXTERNAL` が `true` でないときは効かない（社内テスト専用のビルドは外部テストに足せない。upload ジョブが警告を出す）。名前が App Store Connect のグループと合わないと、beta-distribute ジョブが、いまある外部テストのグループの名前を出して止まる |

### 5. App Store Connect（Web）でしかできない初回設定

ここが済んでいないと、submit ジョブは提出の段階で止まる（アップロードまでは進む。TestFlight には関係しない）。

| 項目 | 内容 |
|---|---|
| アプリ情報 | 名前（要件 S-1）、サブタイトル、カテゴリ（ソーシャルネットワーキング。`project.yml` の `LSApplicationCategoryType` と揃える） |
| 年齢制限 | 質問に答えて決める（要件 S-2） |
| 価格と配信状況 | 価格、配信する国と地域 |
| App のプライバシー | プライバシーポリシーの URL と、集めるデータの回答（要件 S-6・T-28。集めるのは通報のときの絵と iCloud のユーザーの ID だけ） |
| スクリーンショット | 6.9 インチ（1320 × 2868）が必須。作り方の決まりは所有者の `app-promo-media` |
| 説明文・サポート URL・著作権 | バージョンの画面で入れる |
| App Review に関する情報 | 審査用のペア済みの Apple ID 2 つ、操作の動画、審査メモ（要件 S-5。ひとり使い（F-13）でも試せることを書く） |
| 輸出コンプライアンス | `project.yml` で `ITSAppUsesNonExemptEncryption = NO` を入れているので、ビルドごとの質問は出ない |

### 6. ブランチと保護ルール

既定のブランチは `develop`（済み）。GitHub は手動実行（workflow_dispatch）を、既定ブランチにワークフローのファイルがあるときにしか
受け付けないため、develop にしておく。

main と develop の保護は **Ruleset** で行う（Settings → Rules → Rulesets → New branch ruleset）。**main 用と develop 用の 2 つに分ける**
（許すマージの方法は Ruleset ごとの設定で、main だけを merge に絞るため）。Apple-SaifuLog と同じ設定。

| 設定 | `main` の Ruleset | `develop` の Ruleset |
|---|---|---|
| Enforcement status | Active | Active |
| Target branches | Include by pattern → `main` | Include by pattern → `develop` |
| Restrict deletions | オン | オン |
| Require a pull request before merging | オン（Required approvals は **0**） | オン（Required approvals は **0**） |
| └ Allowed merge methods | **Merge だけ** | Merge と Squash |
| Require status checks to pass | オン → **`build`** | オン → **`build`** |
| Block force pushes | オン | オン |
| Bypass list | 空 | 空 |

- **版のタグ（`v*`）も Ruleset で守る**（New tag ruleset。Target tags は `v*`、Enforcement status は Active）。**Restrict updates**・
  **Restrict deletions**・**Block force pushes** をオン、Bypass list は**空**にする。**Restrict creations** はオンにしない
  （auto-release.yml がタグを打てなくなる）
- `build` は、build.yml が一度でも走らないと候補に出てこない。build.yml が入った PR で build が走ってから Ruleset を作る
- 1 人で開発していると自分の PR は承認できないので、承認数は 0 にする
- Settings → General → Pull Requests で **Allow merge commits**（develop → main）と **Allow squash merging**（作業ブランチ → develop）を有効にしておく

### 7. リポジトリのセキュリティの設定

| 設定 | 場所 | 理由 |
|---|---|---|
| actions の SHA での固定を必須にする | Settings → Actions → General → **Require actions to be pinned to a full-length commit SHA** | ワークフローの `uses:` はすべてコミットの SHA で固定してある。タグの付け替えで中身が差し替わっても、鍵を持つジョブで知らないコードが動かないようにする |
| 使える actions を GitHub 製に限る | 同じ画面で **Allow iam74k4, and select non-iam74k4, actions and reusable workflows** → **Allow actions created by GitHub** だけ | 使っているのは `actions/checkout` と `actions/setup-python` だけ。ほかを足すときは、ここと一緒に見直す |
| Private vulnerability reporting | Settings → Code security | 公開リポジトリで Admin 権限の鍵を CI に持たせているので、脆弱性を Issues に書かれる前に受け取れるようにする |

### 8. CloudKit のスキーマを本番へ移す

TestFlight と App Store のビルドは、iCloud の**本番の環境（Production）**を使う（書き出しで `aps-environment` が `production` に替わり、
CloudKit も本番の環境につなぐ）。手元の Xcode から入れたビルドは開発用の環境（Development）なので、**本番へ移すまで、TestFlight では送り合えない**。

1. CloudKit Console（icloud.developer.apple.com）で `iCloud.com.iam74k4.Inkling` を開く
2. 「[本番に移す前に（CloudKit Console）](prototype.md#本番に移す前にcloudkit-console)」の手順で、`Report` を「作れるが読めない」にする（要件 T-19）
3. **Deploy Schema Changes** で本番へ移す。移したあとで開発用の環境に型や欄を足したら、もう一度移す（足した版を TestFlight に送る前に）

---

## TestFlight で実機に入れる

release.yml を develop から手で走らせる（`mode=testflight`）と、TestFlight にビルドが届く。審査には出ない。既定は**社内テスト専用**（`testFlightInternalTestingOnly`）で、
Inkling はリポジトリの Variable `TESTFLIGHT_EXTERNAL` を `true` にして、**外部テストにも回せる形**で送っている（下の「[外部テストで配る](#外部テストで配るふたりで試す)」）。

### 一度だけの準備（TestFlight）

1. 上の「一度だけの準備」の 1〜3・6〜8 を済ませる
2. App Store Connect → アプリ → **TestFlight** → 内部テストの **+** でグループを作り（例: 「自分」）、テスターを足す。
   **自動配信をオン**にすると、処理が済んだビルドが自動で届く
   - 内部テスターになれるのは、App Store Connect のチームのユーザ（最大 100 人）。ふたりで試す（要件 T-22）には、相手の
     Apple アカウントを **ユーザとアクセス** でチームに招き（役割は「カスタマーサポート」など、いちばん狭いもので足りる）、
     招待を受けてもらってからグループに足す
   - 社内テスト専用のビルドは外部テストに回せない。チームに入れたくない人に配るときは、下の「外部テストで配る」
3. それぞれの iPhone に App Store から **TestFlight** アプリを入れ、App Store Connect と同じ Apple アカウントでサインインする

### 外部テストで配る（ふたりで試す）

ふたりで試す相手（要件 T-22）を App Store Connect のチームに入れずに招くときは、外部テストを使う。個人開発のチームなので、
内部テストのテスターは自分だけになる。

1. リポジトリの Variable `TESTFLIGHT_EXTERNAL` を `true` にする（Settings → Secrets and variables → Actions → Variables）。
   `mode=testflight` で、外部テストにも回せる形のビルドが届くようになる。それまでに届いた社内テスト専用のビルドは、外部テストに足せない
2. App Store Connect → アプリ → **TestFlight** → **テスト情報** に、ベータ版の説明（必須）とフィードバック用のメールを入れる。
   プライバシーポリシーの URL は、決まっていれば入れる（要件 S-6。App Store に出すときは要る）
3. 同じ画面の **ベータ版 App Review 情報** に、連絡先（名前・電話番号・メール）と審査メモを入れる。サインインの要るアプリではない
   （iCloud を使う）ので、サインイン情報は要らない。審査メモには、ひとり使い（F-13）でも試せることと、ふたりで使うには
   iCloud にサインインした端末が 2 台要ることを書く。連絡先が空のままだと、審査メモも保存できない
4. 外部テストの **+** でグループを作り（例: 「ふたり」）、ビルドを足して、**ベータ版 App Review に提出** する。
   - 外部テストの **+** は、内部テストのグループが 1 つできるまで出ない。先に上の「一度だけの準備（TestFlight）」の 2 で
     内部のグループを作っておく（テスターは自分だけでも、0 人でもよい）
   - ビルドを足すと、続けて 2 つ聞かれる。**サインイン情報** は「サインインが必要です」のチェックを外す（iCloud を使うため）。
     **テスト内容** は必須で、そのビルドで試してほしいことを書く（テスターの TestFlight アプリに出る）
   - 審査はその版の最初のビルドだけで、同じ版の次のビルドは多くの場合すぐ通る。版を上げると、また最初のビルドが審査を待つ
5. テスターを招く。グループにメールアドレスで足す（招待のメールが届く）か、グループの **パブリックリンク** を作って渡す
   - パブリックリンクは、リンクを知っている人なら誰でも参加できる。**テスター数の上限** を小さくしておく（Inkling は 2 人）。
     リンクの URL は、公開しているこのリポジトリに書かない
   - リンクは審査を通る前にも作れるが、承認済みのビルドがグループに入るまでは、開いても参加できない
6. 外部テストのグループには **自動配信が無い**（内部テストのグループだけにある。外部のグループの「設定」にあるのは、
   フィードバックと Mac・Apple Vision Pro で試せるかどうかだけ）。そこで、リポジトリの Variable `TESTFLIGHT_EXTERNAL_GROUP` に
   グループの名前（`ふたり`）を入れておく。`mode=testflight` で送るたびに、release.yml の **beta-distribute** ジョブが次を行う
   （`scripts/asc.py beta-distribute`）
   - ビルドの処理が終わるのを待つ（submit ジョブと同じ `wait-build`。10 分〜1 時間）
   - **テスト内容**（ja）に、`CHANGELOG.md` の先頭の節（その版の節。Markdown の記号を外したもの）を入れる。
     ♡ のような記号の字は App Store Connect が受け付けない（409 `INVALID_TEXT`）ので、言葉で書く（「ハート」）。
     `make check-version`（CI の build）が、マージの前に確かめる
   - ビルドをグループに足し、**ベータ版 App Review に出す**。同じ版の 2 つめ以降のビルドは、多くの場合すぐ通る
   - 足し済み・出し済み・承認済みなら、その段は何もしない。落ちたら、run の **Re-run failed jobs** でこのジョブだけをやり直せる
     （アーカイブとアップロードはやり直さない）
   - 同じ版の前のビルドが、まだベータ版 App Review を待っているときは、グループに足すだけにして、審査には出さずに
     **緑で終える**（run の Annotations に notice が出る）。前の審査を待っているあいだに出すと、Apple が断るかもしれない
     （断るかは確かめていない）ため。前の審査が通れば、次に送るビルドは自動で出て、多くの場合すぐ通る。
     出さずに終えたビルドを出したいときは、その run の **beta-distribute** ジョブを Re-run するか、App Store Connect の
     TestFlight でそのビルドを開いて審査に出す
   - 出せなかったときは、Apple の返した理由をログに出して赤く止まる。よくあるのは、2・3 の **テスト情報**・
     **ベータ版 App Review 情報** が空のとき。直してから再実行するか、グループの **ビルド** の画面から手で審査に出す
   - Variable が空なら、このジョブは走らない。これまでどおり、グループの **ビルド** で手で足す（4 と同じく審査に出る）

### 毎回の流れ

1. 作業ブランチの PR を develop へマージする（`build` が緑になってから。ここでは TestFlight へ送られない）
2. 実機で確かめたいところで、Actions → **release** → **Run workflow** → Use workflow from: **develop**、mode: **testflight** を選ぶ。
   アップロードまで 15〜30 分。run の Summary に版とビルド番号が出る。そのあと App Store Connect の処理に 10 分〜1 時間。
   外部テストに配るとき（上の「外部テストで配る」の 6）は、beta-distribute ジョブがこの処理を待つので、run が終わるのはそのあと
   （そのあいだに走らせた次の実行は、前の run が終わるまで待つ）
3. TestFlight アプリに届いたビルドを入れる。実機で確かめる観点は [device-test.md](device-test.md)。
   内部テストのグループ（「自分」）には自動で届く。外部テストのグループ（「ふたり」）には、beta-distribute ジョブが足して
   ベータ版 App Review に出し、審査を通ると届く（上の「外部テストで配る」の 6）

### 知っておくこと

- 版もタグも変えない。変わるのはビルド番号だけで、いまの時刻から自動で付く（下の「[ビルド番号の決め方](#ビルド番号の決め方)」）
- 審査に出した版（タグあり）には送らない（承認されると、Apple が TestFlight 用のビルドも受け付けなくなるため）。審査に出したら、
  配信を待たずに、次の作業ブランチで `MARKETING_VERSION` と CHANGELOG の先頭の見出しを次の版に上げる（上げるまで、
  `mode=testflight` は赤く止まる）
- TestFlight のビルドは 90 日で期限が切れる
- iCloud は本番の環境を使う（上の 8）

---

## 毎回のリリース手順

1. 作業ブランチで `Config/Base.xcconfig` の `MARKETING_VERSION` を上げ、`CHANGELOG.md` の先頭に `## [X.Y.Z]` の節を書く
   （節はそのまま App Store の「このバージョンでの変更点」と GitHub Release の本文になる）。PR を develop へマージする
2. release.yml を develop から `mode=testflight` で走らせ、TestFlight で届いたビルドを、実機 2 台で確かめる（[device-test.md](device-test.md)）
3. develop → main の PR を作り、**Create a merge commit** でマージする。出る版は、PR の `version` のチェックに表示される
4. auto-release.yml が版のタグを打ち、release.yml が審査に出す。通れば配信が始まり（`AFTER_APPROVAL`）、tag-release が GitHub Release を作る
5. 配信を待たずに、作業ブランチで版と CHANGELOG の先頭の見出しを次へ上げて develop へ入れる

初めてのリリースでは、先に `ASC_AUTO_SUBMIT=false` にしてから main へマージし、TestFlight でそのビルドを確かめてから、
Actions → release → Run workflow（Use workflow from: **main**・`tag` にその版のタグ・`mode=submit`）で審査に出してもよい。

### うまくいかないとき

| 症状 | 見るところ |
|---|---|
| 「Secrets が足りません」 | 上の 3。Environment の名前が `release` か、配備ブランチに走らせたブランチが入っているか |
| `Cloud signing permission error` | API キーのロールが Admin か（上の 2） |
| `Your team has no devices…` | チームに端末が登録されているか（上の 1） |
| プロファイルを作れない（Capability が無い） | アプリとウィジェットの Bundle ID の Capability（上の 1） |
| 「もう審査に出した版（タグあり）」「承認済み」で止まる | 版を上げる（上の「知っておくこと」） |
| TestFlight のビルドで送り合えない | CloudKit のスキーマを本番へ移したか（上の 8） |
| エンタイトルメントの照合の警告 | 下の「[照合を止める扱いに戻す](#照合を止める扱いに戻す所有者が確かめてから)」 |
| beta-distribute が「外部テストのグループ … が見つかりません」 | Variable `TESTFLIGHT_EXTERNAL_GROUP` の名前（上の 4）。内部テストのグループの名前を入れても止まる |
| beta-distribute が「ベータ版 App Review に出せませんでした」 | TestFlight の **テスト情報** と **ベータ版 App Review 情報**（上の「[外部テストで配る](#外部テストで配るふたりで試す)」の 2・3）。ログのいちばん下に Apple の返した理由が出る |
| beta-distribute が「リジェクトされました」 | App Store Connect の TestFlight で理由を見て、直したビルドを develop へ入れる |
| beta-distribute が緑なのに、外部テスターに届かない | run の notice に「前のビルドがまだ審査を待っている」と出ていれば、審査に出していない（上の「外部テストで配る」の 6） |

---

## 中身

### `release.mk`

`Makefile` の末尾で読み込む、提出用のターゲット。手元でも CI でも同じものを使う。

| ターゲット | 何をするか |
|---|---|
| `make version` | `MARKETING_VERSION` を表示する（`scripts/version.sh show`） |
| `make check-version` | `MARKETING_VERSION` と `CHANGELOG.md` の先頭の見出しが一致するか、その版の節に App Store Connect が受け付けない記号の字（♡ など U+2600〜U+27BF）が無いかを確かめる |
| `make check-tag` | main の先頭にリリースのタグを打てるか（連番・版・CHANGELOG）を確かめるだけ。何も打たない |
| `make tag` | main の先頭に `v<MARKETING_VERSION>` を打って push する。**App Store の審査に出る**。develop を通さずに main へ入れた直しを出すときに使う |
| `make archive` | Release の `.xcarchive` を `build/` に作る。版・ビルド番号・アイコン・ウィジェットの拡張・`remote-notification`・`CKSharingSupported` が入っているかを、できあがったアプリで確かめる |
| `make export-ipa` | 送らずに `.ipa` を書き出し、アプリとウィジェットの署名とエンタイトルメント（キーと値）を照合する |
| `make upload` | App Store Connect へ送る。`INTERNAL_BUILD=YES` なら TestFlight の社内テスト専用 |

手元から送るのは、CI が使えないときの逃げ道。`make archive BUILD_NUMBER=$(./scripts/version.sh build-number)` でアーカイブを作り直してから
`make upload` する（手元では確認を聞く）。

### `Config/ExportOptions.plist`

`method=app-store-connect`・`destination=upload`・`signingStyle=automatic`・`manageAppVersionAndBuildNumber=false`（ビルド番号を
書き換えさせない）・`testFlightInternalTestingOnly=false`（`mode=testflight` は release.mk が true にした写しを使う）。

### 署名ありのアーカイブ

release.yml は、アーカイブを開発用の証明書（Apple Development）で署名して作る（`make archive ARCHIVE_SIGNING=YES`）。
署名なしのアーカイブにはエンタイトルメントが焼かれず、App Store 向けの掛け直し（export の段階のクラウド署名）も
アーカイブにあるエンタイトルメントしか引き継がないため。署名なしのままだと、iCloud・App Groups・`aps-environment` が抜け、
ふたりで送り合うこともウィジェットに出すこともできないビルドになる。

証明書を Secrets に置いて毎回取り込むのは、使い捨てのランナーで自動署名に任せきりにすると、実行のたびに Xcode が API キーの
権限で開発用の証明書を新しく作り、その秘密鍵がランナーと一緒に消えるため。

公開リポジトリの Actions のログは誰でも読める。release.yml は証明書の名前（`Apple Development: 氏名 (…)`）を自分では出さないが、
xcodebuild はアーカイブのログの署名の行にその名前を出す。

#### 証明書（.p12）を用意する

1. チームに端末が 1 台以上登録されているかを確かめる（Certificates, Identifiers & Profiles → Devices）
2. Mac の Xcode → 設定 → Accounts で、チーム（`NL9ZXK2SGR`）を選び、**Manage Certificates…** を開く。秘密鍵のある
   Apple Development の証明書が無ければ、左下の **+** → **Apple Development** で作る（Apple-SaifuLog と同じ証明書を使ってもよい）
3. その証明書を右クリック → **Export Certificate** で .p12 に書き出す。**パスワードを必ず付ける**（空のパスワードは Secret に登録できない）。
   openssl で作った .p12 は `security import` が読めないことがあるので、Xcode かキーチェーンアクセスで書き出す
4. base64 にしてクリップボードへ写す: `base64 -i AppleDevelopment.p12 | pbcopy`
5. Environment `release` の `APPLE_DEV_CERT_P12_BASE64` に 4 の中身、`APPLE_DEV_CERT_P12_PASSWORD` に 3 のパスワードを入れる
6. 手元の .p12 を消す（秘密鍵が入っている）。リポジトリの中には置かない（`.gitignore` で除外済み）
7. Actions → release → Run workflow → `mode=export` を走らせ、取り込みから書き出しまで通ることを確かめる

#### 年に一度の更新

Apple Development の証明書の期限は 1 年。30 日を切ると run の Annotations に警告が出て、切れるとアーカイブの前に止まる。
上の 2〜7 で新しい証明書に差し替える。開発用の証明書を失効させても、配信済みのアプリには影響しない。

#### 照合を止める扱いに戻す（所有者が確かめてから）

送る前の照合（release.yml の「送る前に書き出して確かめる」）は、まだ `RELEASE_ENTITLEMENTS_CHECK=warn`（抜けていても警告だけ）。
署名ありのアーカイブの経路を通す前に入れた歯止めで、そのまま残している。develop の実行（ビルド 103・201）では、アプリとウィジェットの
両方で照合が通った（`OK: …` の 4 行が出た）。止める扱いに戻すかは、所有者が下の 1・2 で確かめてから決める。

1. 証明書の Secrets を入れ、Actions → release → Run workflow → `mode=export` を走らせる
2. 「書き出すだけ（送信しない）」が緑で、アプリとウィジェットの両方に `OK: … のキーはすべて載っています` と
   `OK: … のエンタイトルメントの値はすべて期待どおりです` が出ることを確かめる
3. release.yml の「送る前に書き出して確かめる」から `RELEASE_ENTITLEMENTS_CHECK=warn` を外す PR を develop へ出す
   （release.mk と release.yml のコメント、この文書の「警告だけ」の記述も直す）

### ビルド番号の決め方

```
BUILD_NUMBER = 1970 年からの分（./scripts/version.sh build-number。例: 29972745）
```

人が上げる必要が無く、CI でも手元でも同じ式なので、後から作ったほうが必ず大きい。release.yml は 1 つずつしか
走らないので、同じ分に 2 つ送ることは無い。リジェクト後の出し直しや再実行、`mode=testflight` でも番号はぶつからない。
どのコミットのビルドかは、release.yml の実行の画面（Summary とログの「ビルド番号」）で分かる。版を上げても番号は戻さない。

### `tag-release.yml`

配信が始まった版の GitHub Release を作る（タグ = 審査に出した版、Release = 世に出た版）。3 時間おきの cron と手動実行で動く。

- 見るのは App Store Connect で配信中の版（`asc.py version-info --live`）。main のバージョンの Release が既にあれば、
  App Store Connect を見ずに終わる
- タグは打たない。配信中の版にタグが無ければ（App Store Connect の Web から出した版）、赤で止まって知らせる
- cron は既定ブランチ（develop）の定義で動くが、判定に読むのは常に main の中身。main にまだリリースの中身（`scripts/version.sh`）が
  無いうちは何もせずに終わる。Apple-SaifuLog と同じく、最初のリリースまでは Actions → tag-release → **Disable workflow** で
  止めておき、初めて main へマージするときに **Enable workflow** で戻してもよい

### `scripts/`

| ファイル | 役目 |
|---|---|
| `asc.py` | App Store Connect API の小さな道具（`wait-build`・`submit`・`beta-distribute`・`state`・`version-info`）。Apple-SaifuLog のものに、外部テストへ配る `beta-distribute` を足したもの |
| `requirements.in` / `requirements.txt` | `asc.py` の依存（PyJWT）。`requirements.txt` は版とハッシュで固定した生成物で、Dependabot が上げる |
| `version.sh` / `version.conf` | 版を読む・確かめる、タグを打つ、ビルド番号を出す道具（全リポジトリで同じ中身。原本は Tool-AgentConfig の `templates/version.sh`）と、このリポジトリの設定 |
| `check-version.sh` | `version.sh` から呼ばれて、CHANGELOG のその版の節に記号の字（♡ など）が無いかを見る（App Store Connect がリリースノートとテスト内容で弾くため） |
| `changelog-section.sh` | `CHANGELOG.md` から版の節を取り出す（`--plain` で App Store 向けに Markdown の記号を外す） |
| `pick-simulator.sh` | テストを動かすシミュレータ（いちばん新しい iOS の iPhone）を選ぶ |

### ランナーと道具の版

`runs-on: xcode-27`（iOS 27 SDK 入りの Xcode 27）。Xcode は `DEVELOPER_DIR` のパスで、XcodeGen は版と SHA-256 で固定している。
上げるときは build.yml と release.yml を同じ PR で直す（CI で通ったものと提出物を同じ道具で作るため）。Dependabot はこれらを追えない。

---

## 関連ファイル

- `.github/workflows/build.yml` / `release.yml` / `tag-release.yml` / `.github/dependabot.yml`
- `Makefile` / `release.mk` / `Config/ExportOptions.plist` / `Config/Base.xcconfig`（`MARKETING_VERSION`）/ `CHANGELOG.md`
- `scripts/asc.py` / `check-version.sh` / `changelog-section.sh` / `pick-simulator.sh`
