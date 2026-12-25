# 変更履歴

版ごとの変更を書く。いちばん上の版の見出し（`## [X.Y.Z]`）は、`Config/Base.xcconfig` の `MARKETING_VERSION` と同じにする
（`make check-version` と CI の build が確かめる）。

その版の節は、そのまま App Store の「このバージョンでの変更点」（Markdown の記号を外したもの）と、配信後の GitHub Release の
本文になる（`scripts/changelog-section.sh`。流れは `docs/release-flow.md`）。使う人が読む文にする（要件 ID やコードの名前は書かない）。
♡ のような記号の字は、App Store Connect が受け付けないので言葉で書く（「ハート」。`make check-version` と CI の build が確かめる）。

## [0.1.0]

- 手書きの絵を描いて、ふたりのホーム画面のウィジェットに送り合えます
- 相手は何人でも足せます。親友とも、恋人とも、家族とも、ふたりずつ送り合えます
- 描いた順に線が見える再生、スタンプの返事、ウィジェットから返せるハート
- 時刻を決めて送る（朝に届く手紙）
- ひとりでも使えます（自分のウィジェットに置く）
