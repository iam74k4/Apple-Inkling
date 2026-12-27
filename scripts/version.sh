#!/bin/sh
# 版（vX.Y.Z）とビルド番号の決まりを、どのリポジトリでも同じにするスクリプト。
#
#   ./scripts/version.sh show                   いまの版を表示する
#   ./scripts/version.sh files                  版を書いたファイルと CHANGELOG が、同じ版か確かめる
#   ./scripts/version.sh build-number           ビルド番号を出す（1970 年からの分。必ず増える）
#   ./scripts/version.sh check                  リリースのタグを打てるか確かめる。何も打たない
#   ./scripts/version.sh tag [--yes]            リリースするブランチの先頭に vX.Y.Z を打って push する
#   ./scripts/version.sh verify <タグ> [コミット] そのタグでリリースしてよいか確かめる（CI。既定は HEAD）
#   ./scripts/version.sh at-tag                 いまのコミットが、その版のタグか確かめる（手元で公開する前）
#   ./scripts/version.sh next                   リリースのプルリクエストで、マージすると出る版を確かめる（CI）
#   ./scripts/version.sh auto                   いまのコミットの版にタグが無ければ打つ（CI。auto-release.yml が呼ぶ）
#
# 決まり:
#   - 版は X.Y.Z。公開（審査に出す・配る・本番に出す）のときだけ上げる。テスト配布ではビルド番号だけが変わる
#   - タグは版と同じ番号の vX.Y.Z。打ち直さず、動かさない
#   - 番号は連番。v1.2.3 の次は v1.2.4・v1.3.0・v2.0.0 のどれか
#
# リポジトリごとの違いは scripts/version.conf に書く。このファイルはどのリポジトリでも同じ中身で、
# 原本は Tool-AgentConfig の templates/version.sh。直すときは原本を直して、写しを配り直す。
#
# 手元の macOS・Windows の Git Bash・CI の ubuntu のどれでも動くよう、POSIX sh と git / sed / awk / grep / sort だけで書く。

set -eu

cd "$(dirname "$0")/.."

# version.conf に書けるもの（VERSION_FILES のほかは省ける）
NAME=$(basename "$PWD")   # タグの説明に使う名前
BRANCH=main               # リリースのタグを打つブランチ
VERSION_FILES=            # 版を書いているファイル（空白区切り。全部が同じ版でなければ止める）
CHANGELOGS=               # 先頭の版の見出しが、版と同じか確かめる CHANGELOG（空白区切り）
BASELINE=                 # タグを打たずに進んだ最後の版。連番はここから数える
NOTE=                     # タグを push すると何が起きるか（打つ前に見せる）
RELEASE_WORKFLOWS=        # タグのあとに auto-release.yml が始める公開のワークフロー（空白区切り。tag の入力を持つもの）
GITHUB_RELEASE=           # yes なら、auto-release.yml が GitHub Release も作る（公開のワークフローが無いリポジトリ）
AUTO_RELEASE=yes          # no の間は、マージしてもタグを打たない（初回のリリースの準備が済むまで）
# extra_check <フォルダ>   そのリポジトリだけの確認。フォルダには、タグを打つコミットの VERSION_FILES と CHANGELOGS がある
# shellcheck source=/dev/null
. scripts/version.conf

usage() {
  echo "usage: version.sh show | files | build-number | check | tag [--yes] | verify <vX.Y.Z> [<commit>] | at-tag | next | auto" >&2
  exit 2
}

fail() {
  # GitHub Actions では注釈（::error::）にすると、ログを開かなくても実行の画面に理由が出る。
  if [ "${GITHUB_ACTIONS:-}" = true ]; then
    echo "::error title=version::$1"
  else
    echo "error: $1" >&2
  fi
  exit 1
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# ファイル $1 に書かれている版を、1 行に 1 つずつ出す。
read_version() {
  case "$1" in
    *.xcconfig)
      sed -n 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*\([^[:space:]/;]*\).*/\1/p' "$1" ;;
    *.yml | *.yaml)
      sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"\{0,1\}\([^"[:space:]]*\).*/\1/p' "$1" ;;
    *.plist)
      tr -d '\n\r' < "$1" \
        | sed -n 's#.*<key>CFBundleShortVersionString</key>[[:space:]]*<string>\([^<]*\)</string>.*#\1#p' ;;
    *package-lock.json)
      # 自分自身の版は先頭の 2 つ（全体と packages[""]）。その後ろは依存の版。
      sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$1" | sed -n '1,2p' ;;
    *.json)
      sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$1" | sed -n '1p' ;;
    *.toml)
      awk '/^\[/ { section = $1 } section == "[project]" && /^version[ \t]*=/ { print }' "$1" \
        | sed -n 's/^version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' ;;
    *.py)
      sed -n -e 's/^__version__[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
        -e 's/^_FALLBACK_VERSION[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$1" ;;
    *.iss)
      sed -n 's/^#define[[:space:]]*AppVersion[[:space:]]*"\([^"]*\)".*/\1/p' "$1" ;;
    *)
      tr -d '\r' < "$1" ;;
  esac
}

# フォルダ $1 の中の版を読み、全部同じか確かめる。版は version に入れる。
# 標準出力で返さないのは、$( ) の中で fail すると、CI の注釈がそこに吸われて見えなくなるため。
check_files() {
  version=
  first=
  [ -n "$VERSION_FILES" ] || fail "scripts/version.conf に VERSION_FILES がありません。"
  for path in $VERSION_FILES; do
    [ -f "$1/$path" ] || fail "${path} がありません。"
    read_version "$1/$path" | sort -u > "$work/found"
    case $(grep -c . "$work/found" || true) in
      1) ;;
      0) fail "${path} に版が見つかりません。" ;;
      *) fail "${path} に違う版が書かれています（$(tr '\n' ' ' < "$work/found")）。" ;;
    esac
    found=$(cat "$work/found")
    if [ -z "$first" ]; then
      first=$path
      version=$found
    fi
    [ "$found" = "$version" ] || fail "版が食い違っています（${first} は ${version}、${path} は ${found}）。"
  done
  printf '%s\n' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' \
    || fail "版「${version}」（${first}）は X.Y.Z の形（先頭に 0 を付けない 3 つの整数）ではありません。"
  for path in $CHANGELOGS; do
    [ -f "$1/$path" ] || fail "${path} がありません。"
    # 「## [1.2.3] - 日付」と「## 1.2.3」の両方を読む。「## [未リリース]」は版ではないので飛ばす。
    found=$(sed -n 's/^## \[\{0,1\}\([0-9][0-9.]*\).*/\1/p' "$1/$path" | sed -n '1p')
    [ "$found" = "$version" ] \
      || fail "版が食い違っています（${first} は ${version}、${path} の先頭の見出しは ${found:-なし}）。"
  done
  if command -v extra_check > /dev/null; then
    extra_check "$1" || fail "このリポジトリの確認（scripts/version.conf の extra_check）で止まりました。"
  fi
}

# コミット $1 の版のファイルを $work/tree に取り出す。チェックアウトしているブランチではなく、
# タグを打つコミットの中身を見るため。
extract() {
  rm -rf "$work/tree"
  for path in $VERSION_FILES $CHANGELOGS; do
    mkdir -p "$work/tree/$(dirname "$path")"
    git show "$1:$path" > "$work/tree/$path" 2> /dev/null \
      || fail "コミット $1 に ${path} がありません（${BRANCH} にまだリリースの中身が無い）。"
  done
}

# origin にある vX.Y.Z のタグと BASELINE の版を、小さい順に $work/versions に書く。手元のタグは見ない
# （手元だけに残ったタグや、取ってきていないタグに左右されないようにするため）。ほかの形のタグは数えない。
load_versions() {
  git ls-remote --tags --refs origin 'v*' > "$work/refs" || fail "origin のタグを読めませんでした。"
  sed -n 's#^.*refs/tags/v\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$#\1#p' "$work/refs" > "$work/tagged"
  { cat "$work/tagged"; [ -z "$BASELINE" ] || echo "$BASELINE"; } \
    | sort -t. -k1,1n -k2,2n -k3,3n > "$work/versions"
}

# 直前の版 $1 の次に来てよい版を、空白区切りで出す。
next_versions() {
  echo "$1" | awk -F. '{ printf "%d.%d.%d %d.%d.0 %d.0.0\n", $1, $2, $3 + 1, $1, $2 + 1, $1 + 1 }'
}

# 版 version（タグ tag）が、直前の版の次の番号か。先に load_versions を呼ぶ。
check_sequence() {
  # 自分自身（CI では、push されたこのタグがもう origin にある）は除いて比べる。
  latest=$(grep -Fxv "$version" "$work/versions" | tail -n 1 || true)
  if [ -z "$latest" ]; then
    echo "OK: 最初のリリースです（${tag}）。"
    return
  fi
  for next in $(next_versions "$latest"); do
    if [ "$next" = "$version" ]; then
      echo "OK: ${latest} の次の番号です（${tag}）。"
      return
    fi
  done
  fail "${tag} は連番になっていません。直前の版は ${latest} なので、次は $(next_versions "$latest" | sed 's/^/v/; s/ /・v/g') のどれかです。"
}

# タグ $1 でコミット $2（SHA）をリリースしてよいか。
verify() {
  tag=$1
  sha=$2

  printf '%s\n' "$tag" | grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' \
    || fail "タグ「${tag}」は vX.Y.Z の形（先頭に 0 を付けない 3 つの整数）ではありません。"

  git rev-parse --verify --quiet "refs/remotes/origin/$BRANCH^{commit}" > /dev/null \
    || fail "origin/${BRANCH} がありません（CI では、checkout の fetch-depth を 0 にする）。"
  git merge-base --is-ancestor "$sha" "refs/remotes/origin/$BRANCH" \
    || fail "コミット ${sha} は ${BRANCH} の履歴にありません。タグは ${BRANCH} へマージしてから打ってください。"

  extract "$sha"
  check_files "$work/tree"
  [ "v$version" = "$tag" ] || fail "タグ ${tag} と、書かれている版（${version}）が食い違っています。"

  load_versions
  check_sequence
}

# タグ $1 をコミット $2 に打って push する。
push_tag() {
  git tag -a "$1" "$2" -m "$NAME $1"
  if ! git push origin "refs/tags/$1"; then
    # 手元にだけ残すと、次に打つときの邪魔になる。
    git tag -d "$1" > /dev/null
    fail "$1 を push できませんでした（手元のタグは消しました）。"
  fi
}

# リリースするブランチの先頭に打つタグを決めて確かめる。tag・version・sha を残す。
plan() {
  git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" \
    || fail "origin の ${BRANCH} を取ってこられませんでした。"
  sha=$(git rev-parse --verify --quiet "refs/remotes/origin/$BRANCH^{commit}") || fail "origin/${BRANCH} がありません。"
  extract "$sha"
  check_files "$work/tree"
  load_versions
  if grep -Fxq "$version" "$work/tagged"; then
    fail "v${version} はリリース済み（タグあり）です。タグは打ち直しません。次を出すなら、版を上げて ${BRANCH} へ入れてください（$(echo "$VERSION_FILES $CHANGELOGS" | sed 's/ *$//; s/  */・/g')）。"
  fi
  verify "v$version" "$sha"
  if git rev-parse --verify --quiet "refs/tags/$tag" > /dev/null; then
    fail "手元にだけ ${tag} があります（origin には無い）。中身を確かめて git tag -d ${tag} で消してから、やり直してください。"
  fi
  echo
  echo "タグ:     $tag"
  echo "コミット: $(git log -1 --format='%h %s（%cd）' --date=short "$sha")"
  [ -z "$NOTE" ] || echo "打つと:   $NOTE"
}

[ $# -ge 1 ] || usage
command=$1
shift

case "$command" in
  show)
    [ $# -eq 0 ] || usage
    # 版だけを標準出力に出す。ほかは、$( ) で受けても見えるように標準エラーへ。
    check_files . >&2
    echo "$version"
    ;;
  files)
    [ $# -eq 0 ] || usage
    check_files .
    echo "OK: 版は ${version} でそろっています。"
    ;;
  build-number)
    [ $# -eq 0 ] || usage
    echo $(($(date +%s) / 60))
    ;;
  check)
    [ $# -eq 0 ] || usage
    plan
    echo "確認だけで終わります（タグは打っていません）。"
    ;;
  verify)
    { [ $# -ge 1 ] && [ $# -le 2 ]; } || usage
    sha=$(git rev-parse --verify --quiet "${2:-HEAD}^{commit}") || fail "コミット ${2:-HEAD} が見つかりません。"
    verify "$1" "$sha"
    ;;
  at-tag)
    [ $# -eq 0 ] || usage
    check_files .
    [ -z "$(git status --porcelain --untracked-files=no)" ] || fail "コミットしていない変更があります。"
    # 注釈付きのタグは、^{} の行が指すコミット。
    git ls-remote --tags origin "v$version" "v$version^{}" > "$work/refs" || fail "origin のタグを読めませんでした。"
    [ "$(tail -n 1 "$work/refs" | cut -f 1)" = "$(git rev-parse HEAD)" ] \
      || fail "いまのコミットは v${version} ではありません。先に ./scripts/version.sh tag で打ち、git switch --detach v${version} してから作ってください。"
    echo "OK: いまのコミットは v${version} です。"
    ;;
  tag)
    yes=false
    if [ $# -eq 1 ] && [ "$1" = --yes ]; then yes=true; elif [ $# -ne 0 ]; then usage; fi
    plan
    if [ "$yes" != true ]; then
      # タグは打ち直さない。押し間違いで出さないように聞く。
      [ -t 0 ] || fail "端末でないところから打つときは --yes（make なら YES=1）を付けてください。"
      printf '%s を push します。よければ版（%s）を入力: ' "$tag" "$version"
      read -r answer
      [ "$answer" = "$version" ] || fail "取りやめました（タグは打っていません）。"
    fi
    push_tag "$tag" "$sha"
    echo "${tag} を打ちました。次の変更を入れる前に、版を次の番号へ上げてください。"
    ;;
  next)
    [ $# -eq 0 ] || usage
    check_files .
    tag=v$version
    if [ "$AUTO_RELEASE" = no ]; then
      echo "version.conf が AUTO_RELEASE=no なので、${BRANCH} へマージしても ${tag} は打ちません。"
      exit 0
    fi
    load_versions
    if grep -Fxq "$version" "$work/tagged"; then
      fail "${tag} はリリース済み（タグあり）です。版を次の番号に上げてください（$(echo "$VERSION_FILES $CHANGELOGS" | sed 's/ *$//; s/  */・/g')）。"
    fi
    check_sequence
    echo "${BRANCH} へマージすると ${tag} を打ちます。${NOTE}"
    ;;
  auto)
    [ $# -eq 0 ] || usage
    sha=$(git rev-parse HEAD)
    extract "$sha"
    check_files "$work/tree"
    load_versions
    tag=v$version
    if grep -Fxq "$version" "$work/tagged"; then
      # 注釈付きのタグは、^{} の行が指すコミット。
      git ls-remote --tags origin "$tag" "$tag^{}" > "$work/refs" || fail "origin のタグを読めませんでした。"
      if [ "$(tail -n 1 "$work/refs" | cut -f 1)" != "$sha" ]; then
        echo "${GITHUB_ACTIONS:+::warning title=version::}${tag} はリリース済み（タグあり）です。版が上がっていないので、何も出しません。"
        exit 0
      fi
      # 手で打ったタグと、公開を始める前に落ちた実行のやり直し。
      verify "$tag" "$sha"
      echo "${tag} はこのコミットにあります。公開を始めます。"
    elif [ "$AUTO_RELEASE" = no ]; then
      echo "version.conf が AUTO_RELEASE=no なので、${tag} は打ちません。"
      exit 0
    else
      verify "$tag" "$sha"
      push_tag "$tag" "$sha"
      echo "${tag} を打ちました。${NOTE}"
    fi
    [ -z "${GITHUB_OUTPUT:-}" ] || {
      echo "tag=$tag"
      echo "workflows=$RELEASE_WORKFLOWS"
      echo "github_release=$GITHUB_RELEASE"
    } >> "$GITHUB_OUTPUT"
    ;;
  *) usage ;;
esac
