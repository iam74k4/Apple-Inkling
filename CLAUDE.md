# Inkling（Apple-Inkling）

2人（やグループ）のホーム画面に、手書きの一枚を置き合う iPhone のアプリ。要件は docs/requirements.md。

## ブランチ（2026-11-29 に決めた。2026-12-04 に CI/CD を Apple-SaifuLog に揃えた）

- 作業のブランチは `develop` から切る（`feat/…`・`fix/…`）。PR の向け先は `develop`
- `main` は正式に出すときだけ。`develop` から PR で入れる。ふだんの作業で `main` に PR を向けたり、直に入れたりしない
- 作業ブランチ → `develop` は squash（PR ごとに1つのコミット）。`develop` → `main` は merge commit（squash すると履歴が分かれ、次の develop → main から毎回衝突する）
- `develop` へのマージで TestFlight へ、`main` へのマージで App Store の審査へ、自動で出る（`.github/workflows/release.yml`。手順と一度だけの準備は docs/release-flow.md）
- develop のビルドは、リポジトリの Variable `TESTFLIGHT_EXTERNAL=true` で外部テストにも回せる形で送っている（ふたりで試す相手を外部テストで招くため。2026-12-04 に決めた）。App Store の版には、main の実行が送ったビルドだけを紐づける（手で develop のビルドを紐づけない）。
  外部テストのグループには自動配信が無いので、Variable `TESTFLIGHT_EXTERNAL_GROUP`（Inkling は「ふたり」）があれば、release.yml の beta-distribute ジョブが、そのビルドをグループに足してベータ版 App Review に出す（2026-12-06 に決めた）
- リリースした版には TestFlight 用のビルドも送れない。リリースしたら、次の作業ブランチで `Config/Base.xcconfig` の `MARKETING_VERSION` と `CHANGELOG.md` の先頭の見出しを上げる
- `.github/workflows/` を変える PR は、マージする前に差分を見る（develop からも App Store Connect の鍵を読めるため）

## 作り方

- XcodeGen：`xcodegen generate`（`make generate`）。`Inkling.xcodeproj` は生成物なのでコミットしない
- テスト：`make test`（シミュレータを選び、その場の署名で作って動かす）。CI（`build`）と同じ確認は `make ci`
- シミュレータ向けのビルドは署名なし（`CODE_SIGNING_ALLOWED=NO`）にしない。iCloud のエンタイトルメントが抜け、起動して `CKContainer` を開いたところで落ちる（`Makefile` の `SIM_SIGNING`）
- コードのコメント・コミットの文・PR の文は日本語。どの要件（D-・F-・G-・T- など）に当たるかを書く
