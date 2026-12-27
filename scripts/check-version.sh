#!/bin/sh
# アプリのバージョン（Config/Base.xcconfig の MARKETING_VERSION）を扱う。
#
#   ./scripts/check-version.sh            CHANGELOG.md の先頭の ## [X.Y.Z] と一致するか確かめる
#   ./scripts/check-version.sh --print    MARKETING_VERSION だけを標準出力に書く
#
#   --xcconfig <path>   読む xcconfig（既定: Config/Base.xcconfig）
#   --changelog <path>  読む CHANGELOG（既定: CHANGELOG.md）
#
# バージョンの正は xcconfig の 1 か所だけにしている。CI（build.yml）、提出（release.yml）、
# タグ打ちは scripts/version.sh が担い、ここは version.sh から呼ばれて、リリースノートの字まで見る（scripts/version.conf の extra_check）。
# 各所で別々に grep すると、書式を少し変えたときに片方だけ読めなくなる。
#
# 一致を確かめるのは、CHANGELOG の節がそのまま App Store のリリースノートと
# GitHub Release の本文になるため。ずれたまま提出すると、別の版のノートが載る。
# 同じ理由で、その節に App Store Connect が受け付けない記号の字が無いことも確かめる。
#
# ubuntu のランナー（tag-release.yml）でも動くよう、POSIX sh と sed / grep だけで書く。

set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
xcconfig="$root/Config/Base.xcconfig"
changelog="$root/CHANGELOG.md"
mode=check

usage() {
  echo "usage: check-version.sh [--print] [--xcconfig <path>] [--changelog <path>]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --print) mode=print ;;
    --xcconfig) [ $# -ge 2 ] || usage; xcconfig=$2; shift ;;
    --changelog) [ $# -ge 2 ] || usage; changelog=$2; shift ;;
    -h | --help) usage ;;
    *) usage ;;
  esac
  shift
done

# メッセージの中のパスはリポジトリからの相対にする。CI のランナーでは絶対パスが
# 長く、肝心のファイル名が読みにくい。
rel() {
  case "$1" in
    "$root"/*) printf '%s' "${1#"$root"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# GitHub Actions では注釈（::error::）にすると、ログを開かなくても
# PR の画面に理由が出る。手元ではふつうのエラー表示にする。
err() {
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    echo "::error title=check-version::$1"
  else
    echo "error: $1" >&2
  fi
}

if [ ! -f "$xcconfig" ]; then
  err "$(rel "$xcconfig") がありません。"
  exit 1
fi

# 「MARKETING_VERSION = 0.1.0 // コメント」の形から値だけを取り出す。
# 条件付きの MARKETING_VERSION[sdk=...] は対象外（使わない前提）。
defs=$(sed -n 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*\([^[:space:]/;]*\).*/\1/p' "$xcconfig")
count=$(printf '%s\n' "$defs" | grep -c . || true)

if [ "$count" -eq 0 ]; then
  err "$(rel "$xcconfig") に MARKETING_VERSION がありません。"
  exit 1
fi
# xcconfig は後の行が前の行を上書きする。2 つあると、人が読む値と
# Xcode が使う値が食い違いやすいので、1 つにさせる。
if [ "$count" -gt 1 ]; then
  err "$(rel "$xcconfig") に MARKETING_VERSION が $count 個あります。1 つにしてください。"
  exit 1
fi

version=$defs

# App Store は「ピリオドで区切った 3 つまでの整数」しか受け付けない。
# $(VAR) の参照などが入っていると、ここで読めてもアップロードで弾かれる。
if ! printf '%s\n' "$version" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$'; then
  err "MARKETING_VERSION の値「${version}」は X.Y.Z の形ではありません。"
  exit 1
fi

if [ "$mode" = print ]; then
  printf '%s\n' "$version"
  exit 0
fi

if [ ! -f "$changelog" ]; then
  err "$(rel "$changelog") がありません。"
  exit 1
fi

# 数字で始まる最初の見出しを拾う。先頭の「## [未リリース]」は版ではないので飛ばす。
latest=$(grep -m1 -o '^## \[[0-9][^]]*\]' "$changelog" | sed 's/^## \[//; s/\]$//' || true)

echo "MARKETING_VERSION: $version"
echo "CHANGELOG:         ${latest:-（見出しなし）}"

if [ -z "$latest" ]; then
  err "$(rel "$changelog") にバージョンの見出し（## [X.Y.Z]）がありません。"
  exit 1
fi
if [ "$version" != "$latest" ]; then
  err "バージョンが食い違っています（MARKETING_VERSION=$version / CHANGELOG=${latest}）。Config/Base.xcconfig か CHANGELOG.md の先頭の見出しを合わせてください。"
  exit 1
fi

# 版の節は、Markdown の記号を外して App Store の「このバージョンでの変更点」と TestFlight の
# 「テスト内容」になる（release.yml）。App Store Connect は ♡（U+2661）を受け付けず（409
# INVALID_TEXT）、テスト内容を入れられないとベータ版 App Review に出せない。弾く字の一覧は
# Apple が出していないので、♡ と同じ並びの記号と飾りの字（U+2600〜U+27BF）をまとめて弾き、
# 言葉で書いてもらう。ここで見るのは、アーカイブを送ったあとの提出で落ちる前に、PR の build で
# 分かるようにするため。
# UTF-8 では E2 98 80〜E2 9E BF なので、ロケールに頼らずバイトで比べる（macOS と ubuntu の grep で同じに読む）。
symbols=$(printf '\342[\230-\236]')
bad=$("$root/scripts/changelog-section.sh" --plain "$version" "$changelog" | LC_ALL=C grep "$symbols" || true)
if [ -n "$bad" ]; then
  err "$(rel "$changelog") の [$version] の節に、App Store Connect が受け付けない記号の字があります。言葉で書いてください（♡ なら「ハート」）: $(printf '%s\n' "$bad" | head -n 1)"
  exit 1
fi

echo "OK: バージョンは一致しています。リリースノートに使えない記号の字はありません。"
