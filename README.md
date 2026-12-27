<img src="docs/images/icon.png" width="96" alt="">

# Inkling

**2人のホーム画面に、手書きの一枚を置き合う iPhone アプリ。**

![platform: iOS 26+](https://img.shields.io/badge/platform-iOS%2026%2B-222226?style=flat-square&logo=apple&logoColor=white)
![language: Swift](https://img.shields.io/badge/language-Swift-F05138?style=flat-square&logo=swift&logoColor=white)
![license: All Rights Reserved](https://img.shields.io/badge/license-All%20Rights%20Reserved-555555?style=flat-square)

![Inkling の描く画面。紙に赤いハートが描いてあり、下に色とペン、送るボタンが並ぶ](docs/images/screen.png)

開発中（仮称）。App Store では公開していない。

## 機能

- 紙に描いて送ると、ウィジェット（小・中・大・ロック画面の長方形）に最新の一枚が出る
- 送った一枚は、描いた順に再生される
- 相手を招待すると、iCloud の共有でふたりで送り合う
- 暗い表示、ロック画面の白一色、着色したホーム画面に合わせて描き分ける

どれも試作の段階。試し方は [docs/prototype.md](docs/prototype.md)。

## 動作要件

- iOS 26 以降の iPhone
- ふたりで送り合うには、それぞれの iCloud へのサインイン

## インストール

未公開。[ソースからビルド](#開発)する。

## 開発

Xcode 27 と [XcodeGen](https://github.com/yonaskolb/XcodeGen) が必要。`Inkling.xcodeproj` は生成物なのでコミットしない。

```bash
make open    # xcodegen generate して Xcode で開く
make test    # アプリのテストをシミュレータで動かす
make ci      # CI（build）と同じ確認（ビルド・テスト・版・提出用のアーカイブ）
```

- 署名のチームは `Config/Base.xcconfig` の `DEVELOPMENT_TEAM`。手元だけで変えるときは `Config/Secrets.xcconfig` に書く（コミットしない）
- 作業は `develop` から `feat/…`・`fix/…` を切り、PR で `develop` に入れる。`main` は App Store に出す版だけ。流れは [docs/release-flow.md](docs/release-flow.md)

## ドキュメント

| 文書 | 中身 |
|---|---|
| [docs/requirements.md](docs/requirements.md) | 要件（デザイン・機能・技術） |
| [docs/prototype.md](docs/prototype.md) | 試作の動かし方、CloudKit を本番に移す前の設定、プッシュの試し打ち |
| [docs/device-test.md](docs/device-test.md) | 実機で確かめること |
| [docs/relay.md](docs/relay.md) | 中継 |
| [docs/release-flow.md](docs/release-flow.md) | TestFlight と App Store への出し方 |
| [CHANGELOG.md](CHANGELOG.md) | 変更の記録 |

## ライセンス

Copyright © 2026 iam74k4. All Rights Reserved.
