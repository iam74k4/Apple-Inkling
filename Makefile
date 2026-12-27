# Inkling — XcodeGen で Xcode プロジェクトを生成し、ビルドとテストを行う。
#
# Xcode 27 以降と XcodeGen（brew install xcodegen）が必要:
#
#   開発
#     make generate             project.yml から Inkling.xcodeproj を生成する
#     make build                生成 → シミュレータ向けにその場の署名でビルド（CI と同じ経路）
#     make build-tests          アプリのテスト（InklingTests）をビルドする（動かさない。CI と同じ経路）
#     make test                 アプリのテストをシミュレータで動かす（TEST_DESTINATION で宛先を変えられる）
#     make ci                   CI（build.yml）と同じ 4 つ（build / test / check-version / 署名なしの archive）
#     make relay-test           中継（relay/）の型の確かめと単体のテスト（Node.js が要る。docs/relay.md）
#     make open                 生成して Xcode で開く
#     make clean                生成物とビルドの残りを消す
#
#   リリース（release.mk）
#     make version / check-version / check-tag / tag / archive / export-ipa / upload
#
# Inkling.xcodeproj は生成物で、コミットしない。設定は project.yml と Config/Base.xcconfig に書く。
# xcodeproj を直接いじっても、次の make generate で消える。
# 形は Apple-SaifuLog の Makefile に揃えている（ターゲットの名前と引数）。

PROJECT      := Inkling.xcodeproj
SCHEME       := Inkling

# 実機やシミュレータの機種を指定しない汎用の宛先。CI のランナーに入っているシミュレータの
# 機種や OS の版に左右されずにビルドできる。
DESTINATION  := generic/platform=iOS Simulator

# シミュレータ向けにビルドする CPU。汎用の宛先では ONLY_ACTIVE_ARCH が効かず、指定しないと
# 使わない x86_64 まで毎回コンパイルして時間が約 2 倍になる。CI のランナーも手元の Mac も
# Apple シリコンなので arm64 だけにする（Intel の Mac なら make build SIM_ARCHS=x86_64）。
# 提出用の archive（generic/platform=iOS）はもともと arm64 だけなので関係しない。
SIM_ARCHS    ?= arm64

# DerivedData をリポジトリの中（build/、.gitignore 済み）に置く。
# make clean で確実に消せるようにし、CI でも手元でも同じ場所を使うため。
DERIVED_DATA := build/DerivedData

# xcodebuild に足す引数（例: make build XCODEBUILD_FLAGS=-quiet）。
XCODEBUILD_FLAGS ?=

# シミュレータ向けのビルドの署名。証明書もアカウントも要らない、その場の署名（ad-hoc。CODE_SIGN_IDENTITY=-）にする。
# Apple-SaifuLog は署名なし（CODE_SIGNING_ALLOWED=NO）だが、Inkling は起動するとすぐ iCloud のコンテナを開く（CloudSync）。
# 署名なしだとエンタイトルメント（iCloud・App Group）が入らず、CKContainer(identifier:) で落ちて、テストが
# 「The test runner crashed before establishing connection」で止まる。その場の署名なら、シミュレータのアプリに
# エンタイトルメントが入り、CI のランナー（証明書も Apple のアカウントも無い）でも同じコマンドで通る。
# DEVELOPMENT_TEAM を空にするのは、Config/Base.xcconfig のチームの自動署名（アカウントが要る）に行かせないため。
# 提出用の archive（release.mk）はこれを使わない。
SIM_SIGNING := CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=

# アプリのテスト（InklingTests）を動かすシミュレータ。渡さなければ、入っているシミュレータから
# いちばん新しい iOS の iPhone を選ぶ（scripts/pick-simulator.sh）。機種の名前を決め打ちすると、
# CI のランナーのイメージや手元の Xcode でその機種が無くなった日に落ちるため。
# 例: make test TEST_DESTINATION='platform=iOS Simulator,name=iPhone 18 Pro'
TEST_DESTINATION ?= $(shell ./scripts/pick-simulator.sh)

.PHONY: all generate build build-tests test ci relay-test open clean check-xcodegen

all: build

# xcodegen が無いと「command not found」だけで止まり、何を入れればよいか分からない。
check-xcodegen:
	@command -v xcodegen >/dev/null 2>&1 || { \
		echo "error: xcodegen が見つかりません。brew install xcodegen で入れてください。"; \
		echo "       Inkling.xcodeproj は project.yml から生成するため、ビルドの前に必要です。"; \
		exit 1; \
	}

generate: check-xcodegen
	xcodegen generate --spec project.yml

# その場の署名（SIM_SIGNING）にするのは、証明書の無い CI のランナーでも手元と同じコマンドで通すため。
# 証明書で署名するのは提出用の archive（release.mk）だけ。
build: generate
	xcodebuild build \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA) \
		ARCHS=$(SIM_ARCHS) \
		$(SIM_SIGNING) \
		$(XCODEBUILD_FLAGS)

# アプリのテスト（InklingTests）と、スキームのテストに入っている全ターゲットをビルドする（動かさない）。
# make build はスキームの build アクション（Inkling とウィジェットだけ）なので、テストのターゲットが
# コンパイルできなくなっても通ってしまう。宛先と引数は make build と同じ（汎用のシミュレータ・その場の署名・SIM_ARCHS だけ）。
build-tests: generate
	xcodebuild build-for-testing \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA) \
		ARCHS=$(SIM_ARCHS) \
		$(SIM_SIGNING) \
		$(XCODEBUILD_FLAGS)

# アプリのテストをシミュレータで動かす。先に build-tests を通し（変わったところだけビルドし直す）、
# できたものを test-without-building でそのまま動かす。
# 宛先が id= で決まっているときは、先に起動して起動し終えるまで待つ（simctl bootstatus -b）。起動の途中で
# テストのアプリを開こうとすると「Busy (Application failed preflight checks)」で落ちることがあるため。
test: build-tests
	@test -n "$(TEST_DESTINATION)" || { echo "error: アプリのテストを動かすシミュレータがありません。TEST_DESTINATION で宛先を渡してください。"; exit 1; }
	@udid=$$(printf '%s\n' '$(TEST_DESTINATION)' | sed -n 's/.*id=\([0-9A-Fa-f-]*\).*/\1/p'); \
		if [ -n "$$udid" ]; then xcrun simctl bootstatus "$$udid" -b >/dev/null; fi
	xcodebuild test-without-building \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-destination '$(TEST_DESTINATION)' \
		-derivedDataPath $(DERIVED_DATA) \
		-only-testing:InklingTests \
		$(XCODEBUILD_FLAGS)

# 必須チェック build（.github/workflows/build.yml）と同じ確認を手元で通す。make build が
# 通っても、CI はテスト・版の検査・提出用のアーカイブまで見るので、それだけでは足りない。
# 引数は build.yml と同じにする（片方を変えたらもう片方も）。BUILD_NUMBER が xcconfig の
# 既定値（1）と重ならないのは、ビルド番号の上書きの検査を素通りさせないため。
# CI は失敗しても残りのステップを続けるが、こちらは最初の失敗で止まる。
ci:
	$(MAKE) build
	$(MAKE) test
	$(MAKE) check-version
	$(MAKE) archive ARCHIVE_SIGNING=NO BUILD_NUMBER=99999

# 中継（Cloudflare Workers。relay/）の型の確かめと単体のテスト（要件 T-14〜T-17・T-38）。
# CI（build.yml）はまだ動かさないので、ci には入れない（ワークフローを変えるときに足す）。
relay-test:
	@command -v npm >/dev/null 2>&1 || { echo "error: npm が見つかりません。Node.js を入れてください。"; exit 1; }
	cd relay && npm ci && npm run check

open: generate
	open $(PROJECT)

clean:
	rm -rf build $(PROJECT)
	@echo "Cleaned."

# リリース用のターゲット（version / check-version / check-tag / tag / archive / export-ipa / upload）。
# 無くても開発用のターゲットは動くように、- を付けて読み込む。
-include release.mk
