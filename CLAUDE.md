# Inkling（Apple-Inkling）

2人（やグループ）のホーム画面に、手書きの一枚を置き合う iPhone のアプリ。要件は docs/requirements.md。

## ブランチ（2026-11-29 に決めた）

- 作業のブランチは `develop` から切る（`feat/…`・`fix/…`）。PR の向け先は `develop`
- `main` は正式に出すときだけ。`develop` から PR で入れる。ふだんの作業で `main` に PR を向けたり、直に入れたりしない
- マージは PR ごとに1つのコミットにまとめる（squash）

## 作り方

- XcodeGen：`xcodegen generate`。`Inkling.xcodeproj` は生成物なのでコミットしない
- テスト：`xcodebuild -project Inkling.xcodeproj -scheme Inkling -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test`
- コードのコメント・コミットの文・PR の文は日本語。どの要件（D-・F-・G-・T- など）に当たるかを書く
