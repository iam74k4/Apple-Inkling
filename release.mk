# release.mk — TestFlight と App Store へ出すための make ターゲット。Makefile の末尾で -include する。
#
#   make version                       いまの MARKETING_VERSION を表示する
#   make check-version                 MARKETING_VERSION と CHANGELOG.md の先頭の見出しが一致するか確かめる
#   make check-tag                     main の先頭にリリースのタグを打てるか確かめるだけ（何も打たない）
#   make tag                           main の先頭に v<MARKETING_VERSION> を打って push する（App Store の審査に出る。ふだんは auto-release.yml が打つ）
#                                      連番か・版と CHANGELOG が合っているかを確かめ、打つ前に聞く。YES=1 で聞かない
#   make archive [BUILD_NUMBER=123]    Release の .xcarchive を build/ に作る
#                                      既定は署名あり。ARCHIVE_SIGNING=NO で署名なし（build.yml と make ci）、
#                                      ARCHIVE_KEYCHAIN=… で署名に使うキーチェーンを指定する（release.yml）
#   make export-ipa                    アーカイブから .ipa を書き出すだけ（送信しない。疎通確認用）
#   make upload                        アーカイブを App Store Connect へ送る（本当に送信される）
#                                      ビルド番号は make archive の BUILD_NUMBER で決まる（upload では変えられない）
#                                      INTERNAL_BUILD=YES で送ると、TestFlight の社内テスト専用になる（release.yml の mode=testflight の既定）
#
# 認証: 環境変数 ASC_API_KEY_ID / ASC_API_ISSUER_ID / ASC_API_KEY_PATH（.p8 のパス）が
# 3 つとも揃っていれば App Store Connect API キーで認証する。1 つも無ければ、Xcode に
# サインインしているアカウントを使う（手元向け）。
#
# ふだんの TestFlight とリリースは CI（.github/workflows/release.yml）が行う。手元の archive / upload は
# CI が使えないときの逃げ道。流れの全体は docs/release-flow.md を参照。
# 形は Apple-SaifuLog の release.mk に揃えている（ターゲットの名前・引数・検査）。Inkling に無いもの
# （診断画面・撮影用のデモ）の検査は持たない。
#
# 開発用のターゲット（generate / build / test / clean / open）は Makefile にある。
# ここで同じ名前を定義すると後勝ちで黙って上書きされるので、ターゲットは上の 7 つ
# （と内部用の release-auth / release-args）だけにし、変数には RELEASE_ を付けて
# 名前の衝突を避ける。

RELEASE_PROJECT        := Inkling.xcodeproj
RELEASE_SCHEME         := Inkling
RELEASE_ARCHIVE        := build/Inkling.xcarchive
RELEASE_EXPORT_DIR     := build/export
RELEASE_EXPORT_OPTIONS := Config/ExportOptions.plist
# Makefile の make build と同じ場所。リポジトリの中（build/、.gitignore 済み）に置き、
# make clean でまとめて消えるようにする。
RELEASE_DERIVED_DATA   := build/DerivedData
# make export-ipa 用。ExportOptions.plist の destination を export に替えた写し。
RELEASE_EXPORT_OPTIONS_LOCAL := build/ExportOptions.export.plist
# make upload 用。ExportOptions.plist の testFlightInternalTestingOnly を INTERNAL_BUILD に合わせた写し。
RELEASE_EXPORT_OPTIONS_UPLOAD := build/ExportOptions.upload.plist

# ビルド番号（CFBundleVersion）の上書き。空なら Config/Base.xcconfig の
# CURRENT_PROJECT_VERSION のまま。App Store Connect は同じ版の中で番号の重複を
# 受け付けないので、CI は実行ごとに増える番号を渡す（release.yml）。
BUILD_NUMBER ?=

# アーカイブの段階で署名するか。既定の YES は、DEVELOPMENT_TEAM と CODE_SIGN_STYLE = Automatic
# （Config/Base.xcconfig）で、Apple Development の証明書と開発用のプロファイルを使って署名する。
# プロファイルは -allowProvisioningUpdates で Xcode が用意する（認証は RELEASE_AUTH か Xcode のアカウント）。
#
# 提出物は署名ありで作る。署名なしのアーカイブにはエンタイトルメントが焼かれず、App Store 向けの
# 署名し直し（export の段階で、クラウド管理の配布証明書で行う）もアーカイブにあるエンタイトルメントしか
# 引き継がない。署名なしのままだと、iCloud（CloudKit）・App Groups・aps-environment が提出物から抜け、
# ふたりで送り合うこともウィジェットに出すこともできないビルドになる。
#
# release.yml は YES で作るが、証明書は Secrets に置いた決まったもの（.p12）を使い捨てのキーチェーンに
# 取り込んで ARCHIVE_KEYCHAIN で渡す。使い捨てのランナーで自動署名に任せきりにすると、手元に使える証明書が
# 無いので、実行のたびに Apple Development の証明書が新しく作られ、秘密鍵はランナーと一緒に消える。
# 証明書が溜まるうえ、次の実行で「秘密鍵の無い証明書」を掴んで失敗することがあるため。
#
# build.yml と make ci は NO を渡す。PR ごとに走る CI は証明書（Environment release の Secrets）を
# 読めず、組み立ての経路とアーカイブの検査を通すだけなら署名は要らないため。
ARCHIVE_SIGNING ?= YES

# アーカイブの署名に使うキーチェーン（ARCHIVE_SIGNING=YES のときだけ渡せる）。渡すと、codesign に
# --keychain でこのキーチェーンを使わせる（OTHER_CODE_SIGN_FLAGS）。同じ証明書がほかのキーチェーンにも
# あると、codesign がどちらを使うか決められずに止まることがあるため。
# xcodebuild が署名の証明書を探すのはキーチェーンの検索リストなので、このキーチェーンは検索リストにも
# 入れておく（release.yml の「署名の証明書を一時キーチェーンに取り込む」はそうしている）。
# 手元でログインキーチェーンの証明書を使うなら渡さない。
ARCHIVE_KEYCHAIN ?=

# 書き出したものと、照らし合わせるエンタイトルメントのファイル（project.yml の entitlements.path）の組。
# 「.ipa の中の .app からの場所:ファイル」で書く（空の場所はアプリそのもの）。make export-ipa が、ここのキーが
# すべて載っているかを照合する。ウィジェットも見るのは、♡ のボタンが iCloud に直に書き、App Group から絵を読むため。
# 通知サービス拡張も見るのは、届いた一枚を iCloud から取り、App Group に置くため（要件 T-9）。
RELEASE_ENTITLEMENTS ?= \
	:Inkling/Inkling.entitlements \
	PlugIns/InklingWidgets.appex:InklingWidgets/InklingWidgets.entitlements \
	PlugIns/InklingNotifications.appex:InklingNotifications/InklingNotifications.entitlements

# 照合で抜けが見つかったときの扱い。error（既定）は止め、warn は警告を出して続ける。
#
# release.yml の送る前の照合は、いまは warn を渡している。署名ありのアーカイブ（証明書を取り込んで
# ARCHIVE_SIGNING=YES）の経路を通す前に入れた歯止め（develop の実行ではビルド 103・201 で照合が通った）。error にすると、
# 経路のどこかが食い違っていたときに、TestFlight へ送るたびに止まる。所有者が mode=export を走らせ、
# 照合が通ることを確かめたら、warn を外して error に戻す（docs/release-flow.md の「署名ありのアーカイブ」）。
RELEASE_ENTITLEMENTS_CHECK ?= error

# 書き出したもの（アプリとウィジェット）に載っているべきエンタイトルメントの値（キー=値）。make export-ipa が、
# 上のキーが載っているかに加えて、ここの値になっているかを照合する（食い違いの扱いは RELEASE_ENTITLEMENTS_CHECK と同じ）。
# 値が配列のキーは、その値を含んでいれば通る。照らし合わせるエンタイトルメントのファイルに無いキーは見ない
# （通知サービス拡張はプッシュを受けないので aps-environment を持たない）。@APP_ID@ は、書き出したアプリの CFBundleIdentifier に置き換える
# （ウィジェットもアプリの ID から作ったコンテナとグループを使う）。
#
# - aps-environment: ウィジェットのプッシュと、iCloud の変更の知らせ（CKSyncEngine）。エンタイトルメントのファイルは
#   development のままで、App Store Connect 向けの書き出しで production に替わる。development のまま出すと、
#   TestFlight と App Store のアプリに知らせが届かない
# - icloud-services / icloud-container-identifiers: 絵を置く共有ゾーン（要件 T-2）とそのコンテナ。コンテナは
#   Config/Base.xcconfig の CLOUDKIT_CONTAINER_ID（iCloud.$(APP_BUNDLE_ID)）と同じ決まり。決まりを変えるときはここも直す
# - application-groups: アプリとウィジェットが絵を受け渡す共有の領域。Config/Base.xcconfig の APP_GROUP_ID
#   （group.$(APP_BUNDLE_ID)）と同じ決まり
RELEASE_ENTITLEMENT_VALUES ?= \
	aps-environment=production \
	com.apple.developer.icloud-services=CloudKit \
	com.apple.developer.icloud-container-identifiers=iCloud.@APP_ID@ \
	com.apple.security.application-groups=group.@APP_ID@

# TestFlight の社内テスト専用で送るか（YES / NO）。YES なら、make export-ipa と make upload が
# testFlightInternalTestingOnly を true にした写しで書き出す。社内テスト専用のビルドは、審査にも外部テストにも
# 出せない（Apple が受け付けない）。
#
# YES を渡すのは release.yml の mode=testflight だけ。tag を付けた実行や
# mode=submit / upload / export は NO（既定）のままにする。develop のビルドが、取り違えて審査に出ないようにするため。
# リポジトリの Variable TESTFLIGHT_EXTERNAL が true のときは、develop のビルドも NO で送る（TestFlight の外部テストに
# 回すため。要件 S-7）。そのときも、自動で App Store の審査に出すのは main の実行が送ったビルドだけ。
# 外部テストのグループ（Variable TESTFLIGHT_EXTERNAL_GROUP）に足してベータ版 App Review に出すのは、
# release.yml の beta-distribute ジョブ（scripts/asc.py beta-distribute）。
# Apple-SaifuLog では診断画面を入れるかも兼ねるが、Inkling には診断画面が無いので、送り方だけを決める。
INTERNAL_BUILD ?= NO

# アーカイブのアプリの Info.plist に、iCloud の知らせと共有に要る設定があるかを確かめるシェルの文（archive・export-ipa・
# upload のレシピで使う）。ビルドの設定で書けず Inkling/Info.plist に置いているので、消えていないかをできあがったアプリで見る。
# - UIBackgroundModes の remote-notification: iCloud の変更の知らせ（サイレントプッシュ）を受け取る（要件 T-13）
# - CKSharingSupported: 相手の招待（共有の URL）を開いて受け入れる（ふたりで使う）
RELEASE_INFO_PLIST_CHECK = \
	app=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:ApplicationPath" "$(RELEASE_ARCHIVE)/Info.plist" 2>/dev/null); \
	plist="$(RELEASE_ARCHIVE)/Products/$$app/Info.plist"; \
	if ! /usr/libexec/PlistBuddy -c "Print :UIBackgroundModes" "$$plist" 2>/dev/null | sed 's/^ *//' | grep -Fqx remote-notification; then \
		echo "error: アプリの Info.plist の UIBackgroundModes に remote-notification がありません。Inkling/Info.plist に入っているかを確かめてください（iCloud の変更の知らせを受け取れなくなる）。"; \
		exit 1; \
	fi; \
	if [ "$$(/usr/libexec/PlistBuddy -c "Print :CKSharingSupported" "$$plist" 2>/dev/null)" != true ]; then \
		echo "error: アプリの Info.plist の CKSharingSupported が true ではありません。Inkling/Info.plist に入っているかを確かめてください（相手の招待を開けなくなる）。"; \
		exit 1; \
	fi

# アーカイブのアプリにウィジェットの拡張（InklingWidgets.appex）が入っていて、WidgetKit の拡張であることと、版とビルド番号が
# アプリと同じことを確かめるシェルの文（archive のレシピで使う）。拡張の版がアプリと食い違うと App Store Connect がアップロードを
# 弾き、拡張が入っていないとウィジェットが出ないまま届いてしまうため。
RELEASE_WIDGET_CHECK = \
	app=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:ApplicationPath" "$(RELEASE_ARCHIVE)/Info.plist" 2>/dev/null); \
	appplist="$(RELEASE_ARCHIVE)/Products/$$app/Info.plist"; \
	plist="$(RELEASE_ARCHIVE)/Products/$$app/PlugIns/InklingWidgets.appex/Info.plist"; \
	if [ ! -f "$$plist" ]; then \
		echo "error: アプリにウィジェットの拡張（PlugIns/InklingWidgets.appex）が入っていません。project.yml のアプリの dependencies に InklingWidgets があるかを確かめてください。"; \
		exit 1; \
	fi; \
	point=$$(/usr/libexec/PlistBuddy -c "Print :NSExtension:NSExtensionPointIdentifier" "$$plist" 2>/dev/null); \
	if [ "$$point" != com.apple.widgetkit-extension ]; then \
		echo "error: ウィジェットの拡張の NSExtensionPointIdentifier が com.apple.widgetkit-extension ではありません（いま: $$point）。InklingWidgets/Info.plist を確かめてください。"; \
		exit 1; \
	fi; \
	for key in CFBundleShortVersionString CFBundleVersion; do \
		a=$$(/usr/libexec/PlistBuddy -c "Print :$$key" "$$appplist" 2>/dev/null); \
		w=$$(/usr/libexec/PlistBuddy -c "Print :$$key" "$$plist" 2>/dev/null); \
		if [ "$$a" != "$$w" ]; then \
			echo "error: ウィジェットの拡張の $$key（$$w）がアプリ（$$a）と違います。拡張も Config/Base.xcconfig の MARKETING_VERSION と CURRENT_PROJECT_VERSION を使っているかを確かめてください。"; \
			exit 1; \
		fi; \
	done; \
	echo "OK: ウィジェットの拡張が入っています（版とビルド番号はアプリと同じ）。"

# アーカイブのアプリに通知サービス拡張（InklingNotifications.appex）が入っていて、版とビルド番号がアプリと同じことと、
# 開発用のソフトの鍵（Inkling/Relay/RelayClient.swift の DevSigner。要件 T-15）が提出物に入っていないことを確かめるシェルの文
# （archive のレシピで使う）。DevSigner は #if DEBUG の中にだけあるので、Release のアプリに印の文字列があれば、
# 誰かが条件を外したということ。本番の中継は開発用の鍵を受け付けないが、提出物には抜け道の作りごと入れない。
RELEASE_NOTIFICATIONS_CHECK = \
	app=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:ApplicationPath" "$(RELEASE_ARCHIVE)/Info.plist" 2>/dev/null); \
	appdir="$(RELEASE_ARCHIVE)/Products/$$app"; \
	plist="$$appdir/PlugIns/InklingNotifications.appex/Info.plist"; \
	if [ ! -f "$$plist" ]; then \
		echo "error: アプリに通知サービス拡張（PlugIns/InklingNotifications.appex）が入っていません。project.yml のアプリの dependencies に InklingNotifications があるかを確かめてください。"; \
		exit 1; \
	fi; \
	point=$$(/usr/libexec/PlistBuddy -c "Print :NSExtension:NSExtensionPointIdentifier" "$$plist" 2>/dev/null); \
	if [ "$$point" != com.apple.usernotifications.service ]; then \
		echo "error: 通知サービス拡張の NSExtensionPointIdentifier が com.apple.usernotifications.service ではありません（いま: $$point）。InklingNotifications/Info.plist を確かめてください。"; \
		exit 1; \
	fi; \
	for key in CFBundleShortVersionString CFBundleVersion; do \
		a=$$(/usr/libexec/PlistBuddy -c "Print :$$key" "$$appdir/Info.plist" 2>/dev/null); \
		n=$$(/usr/libexec/PlistBuddy -c "Print :$$key" "$$plist" 2>/dev/null); \
		if [ "$$a" != "$$n" ]; then \
			echo "error: 通知サービス拡張の $$key（$$n）がアプリ（$$a）と違います。拡張も Config/Base.xcconfig の MARKETING_VERSION と CURRENT_PROJECT_VERSION を使っているかを確かめてください。"; \
			exit 1; \
		fi; \
	done; \
	if find "$$appdir" -type f -perm -u+x -exec strings -a {} \; 2>/dev/null | grep -Fq INKLING-DEV-SOFTWARE-KEY; then \
		echo "error: 提出用のアプリに開発用のソフトの鍵（DevSigner）が入っています。Inkling/Relay/RelayClient.swift の DevSigner が DEBUG の条件の中にあるかを確かめてください（要件 T-15）。"; \
		exit 1; \
	fi; \
	echo "OK: 通知サービス拡張が入っています（版とビルド番号はアプリと同じ）。開発用のソフトの鍵は入っていません。"

# 3 つとも揃っているときだけ API キーの認証フラグを付ける。
RELEASE_AUTH = $(if $(and $(ASC_API_KEY_ID),$(ASC_API_ISSUER_ID),$(ASC_API_KEY_PATH)),-authenticationKeyPath "$(ASC_API_KEY_PATH)" -authenticationKeyID "$(ASC_API_KEY_ID)" -authenticationKeyIssuerID "$(ASC_API_ISSUER_ID)")

.PHONY: version check-version check-tag tag archive export-ipa upload release-auth release-args

# 版の読み方・タグの打ち方・ビルド番号の付け方は、どのリポジトリでも同じ scripts/version.sh の 1 か所に寄せている。
# CI（build / release / tag-release）もこれを呼ぶので、書式を変えても片方だけ
# 読めなくなることがない。
version:
	@./scripts/version.sh show

check-version:
	@./scripts/version.sh files

# リリースのタグは手で打たず、ここを通す。連番か、版と CHANGELOG がタグと合っているか、main の先頭かを確かめてから打つ。
# release.yml も同じスクリプト（verify）を最初に通す。
check-tag:
	@./scripts/version.sh check

tag:
	@./scripts/version.sh tag $(if $(filter 1 YES yes,$(YES)),--yes)

# 3 つのうち一部だけが入っていると、上の $(and) で認証フラグがまるごと落ち、
# xcodebuild は Xcode のアカウントを探しにいって原因の分かりにくいエラーになる。先に止める。
release-auth:
	@n=0; \
	if [ -n "$(ASC_API_KEY_ID)" ]; then n=$$((n + 1)); fi; \
	if [ -n "$(ASC_API_ISSUER_ID)" ]; then n=$$((n + 1)); fi; \
	if [ -n "$(ASC_API_KEY_PATH)" ]; then n=$$((n + 1)); fi; \
	if [ $$n -ne 0 ] && [ $$n -ne 3 ]; then \
		echo "error: ASC_API_KEY_ID / ASC_API_ISSUER_ID / ASC_API_KEY_PATH は 3 つとも指定してください（手元で Xcode のアカウントを使うなら 3 つとも外す）。"; \
		exit 1; \
	fi; \
	if [ $$n -eq 3 ] && [ ! -f "$(ASC_API_KEY_PATH)" ]; then \
		echo "error: ASC_API_KEY_PATH の .p8 がありません: $(ASC_API_KEY_PATH)"; \
		exit 1; \
	fi; \
	if [ $$n -eq 3 ]; then \
		echo "認証: App Store Connect API キー"; \
	else \
		echo "認証: Xcode にサインインしているアカウント"; \
	fi

# 引数の書き間違いは、プロジェクトの生成やアーカイブ（数分かかる）より前に止める。
# App Store Connect のビルド番号は「ピリオドで区切った 3 つまでの整数」しか受け付けない。
release-args:
	@case "$(BUILD_NUMBER)" in \
		"") ;; \
		*[!0-9.]* | .* | *. | *..* | *.*.*.*) \
			echo "error: BUILD_NUMBER「$(BUILD_NUMBER)」は整数（ピリオド区切りで 3 つまで）にしてください。"; exit 1 ;; \
	esac
	@case "$(ARCHIVE_SIGNING)" in \
		YES | NO) ;; \
		*) echo "error: ARCHIVE_SIGNING は YES か NO を指定してください（いま: $(ARCHIVE_SIGNING)）。"; exit 1 ;; \
	esac
	@case "$(INTERNAL_BUILD)" in \
		YES | NO) ;; \
		*) echo "error: INTERNAL_BUILD は YES か NO を指定してください（いま: $(INTERNAL_BUILD)）。"; exit 1 ;; \
	esac
	@# キーチェーンの指定が黙って無視されたり、無いキーチェーンを codesign に渡して署名の段階
	@# （アーカイブの終わり近く）で落ちたりしないように、ここで止める。
	@if [ -n "$(ARCHIVE_KEYCHAIN)" ]; then \
		if [ "$(ARCHIVE_SIGNING)" != YES ]; then \
			echo "error: ARCHIVE_KEYCHAIN は ARCHIVE_SIGNING=YES のときだけ渡せます（いま: ARCHIVE_SIGNING=$(ARCHIVE_SIGNING)）。"; exit 1; \
		fi; \
		if [ ! -f "$(ARCHIVE_KEYCHAIN)" ]; then \
			echo "error: ARCHIVE_KEYCHAIN のキーチェーンがありません: $(ARCHIVE_KEYCHAIN)"; exit 1; \
		fi; \
	fi

# 提出に使うアーカイブは、バージョンと CHANGELOG が揃っていることを前提にする。
# ずれたまま出すと、App Store のリリースノートが別の版のものになる。
archive: release-args check-version release-auth generate
	rm -rf "$(RELEASE_ARCHIVE)"
	xcodebuild archive \
		-project $(RELEASE_PROJECT) \
		-scheme $(RELEASE_SCHEME) \
		-configuration Release \
		-destination 'generic/platform=iOS' \
		-archivePath "$(RELEASE_ARCHIVE)" \
		-derivedDataPath "$(RELEASE_DERIVED_DATA)" \
		$(if $(BUILD_NUMBER),CURRENT_PROJECT_VERSION=$(BUILD_NUMBER)) \
		$(if $(filter NO,$(ARCHIVE_SIGNING)),CODE_SIGNING_ALLOWED=NO) \
		$(if $(ARCHIVE_KEYCHAIN),OTHER_CODE_SIGN_FLAGS="--keychain $(ARCHIVE_KEYCHAIN)") \
		-allowProvisioningUpdates $(RELEASE_AUTH)
	@# できあがったアーカイブの中身で確かめる。Info.plist の CFBundleVersion が
	@# $$(CURRENT_PROJECT_VERSION) を参照していないと、BUILD_NUMBER を渡しても番号が変わらず、
	@# アップロードの段階で「同じビルド番号がある」と弾かれる。ここで先に止める。
	@# アイコンも同じ理由で見る。AppIcon が空でもビルドとアーカイブは通ってしまい、
	@# App Store Connect がアップロードを弾いて初めて分かる（develop や main へマージした後になる）。
	@# AppIcon に画像があれば actool がアプリの Info.plist に CFBundleIcons を足すので、その有無で確かめる。
	@plist="$(RELEASE_ARCHIVE)/Info.plist"; \
	ver=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleShortVersionString" "$$plist" 2>/dev/null); \
	build=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleVersion" "$$plist" 2>/dev/null); \
	want=$$(./scripts/version.sh show); \
	if [ -z "$$ver" ] || [ -z "$$build" ]; then \
		echo "error: アーカイブにアプリが入っていません（$$plist に ApplicationProperties が無い）。アプリのターゲットの SKIP_INSTALL が NO か確かめてください。"; \
		exit 1; \
	fi; \
	if [ "$$ver" != "$$want" ]; then \
		echo "error: アーカイブのバージョン $$ver が MARKETING_VERSION $$want と違います。Info.plist の CFBundleShortVersionString が \$$(MARKETING_VERSION) を参照しているか確かめてください。"; \
		exit 1; \
	fi; \
	if [ -n "$(BUILD_NUMBER)" ] && [ "$$build" != "$(BUILD_NUMBER)" ]; then \
		echo "error: アーカイブのビルド番号 $$build が BUILD_NUMBER=$(BUILD_NUMBER) と違います。Info.plist の CFBundleVersion が \$$(CURRENT_PROJECT_VERSION) を参照しているか確かめてください。"; \
		exit 1; \
	fi; \
	default=$$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION[[:space:]]*=[[:space:]]*\([0-9.]*\).*/\1/p' Config/Base.xcconfig); \
	if [ -n "$(BUILD_NUMBER)" ] && [ "$(BUILD_NUMBER)" = "$$default" ]; then \
		msg="BUILD_NUMBER=$(BUILD_NUMBER) は Config/Base.xcconfig の CURRENT_PROJECT_VERSION と同じ値なので、ビルド番号の上書きが Info.plist に届いているかは確かめられていません。既定値と違う値を渡してください。"; \
		if [ "$$GITHUB_ACTIONS" = true ]; then echo "::warning title=release.mk::$$msg"; else echo "warning: $$msg"; fi; \
	fi; \
	app=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:ApplicationPath" "$$plist" 2>/dev/null); \
	if ! /usr/libexec/PlistBuddy -c "Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName" "$(RELEASE_ARCHIVE)/Products/$$app/Info.plist" >/dev/null 2>&1; then \
		echo "error: アプリにアイコンが入っていません（$(RELEASE_ARCHIVE)/Products/$$app/Info.plist に CFBundleIcons が無い）。Inkling/Assets.xcassets/AppIcon.appiconset の画像（1024x1024 の PNG、透過なし。ライトは必須、ダーク・色付きは任意）が消えていないか、Contents.json の filename で参照されているかを確かめてください。"; \
		exit 1; \
	fi; \
	echo "アーカイブ: $(RELEASE_ARCHIVE)（バージョン $${ver}、ビルド $${build}）"
	@# iCloud の知らせと共有を受ける設定（remote-notification・CKSharingSupported）が入っているかを確かめる。
	@$(RELEASE_INFO_PLIST_CHECK)
	@# ウィジェットの拡張が入っていて、版とビルド番号がアプリと同じかを確かめる。
	@$(RELEASE_WIDGET_CHECK)
	@# 通知サービス拡張が入っていて、開発用のソフトの鍵が入っていないかを確かめる（要件 T-9・T-15）。
	@$(RELEASE_NOTIFICATIONS_CHECK)

# 送信せずに .ipa を書き出す。署名（クラウド管理の配布証明書）と API キーの権限が
# 足りているかを、App Store Connect に何も残さずに確かめられる。
# 書き出したアプリとウィジェットの署名とエンタイトルメントも表示し、RELEASE_ENTITLEMENTS のキーと
# RELEASE_ENTITLEMENT_VALUES の値（aps-environment が production になっているか、iCloud のコンテナなど）を照合して、
# 食い違えば止まる（目で見るだけだと、ログに流れて見落とす）。RELEASE_ENTITLEMENTS_CHECK=warn なら警告だけ出して続ける。
export-ipa: release-auth
	@case "$(RELEASE_ENTITLEMENTS_CHECK)" in \
		error | warn) ;; \
		*) echo "error: RELEASE_ENTITLEMENTS_CHECK は error か warn を指定してください（いま: $(RELEASE_ENTITLEMENTS_CHECK)）。"; exit 1 ;; \
	esac
	@case "$(INTERNAL_BUILD)" in \
		YES | NO) ;; \
		*) echo "error: INTERNAL_BUILD は YES か NO を指定してください（いま: $(INTERNAL_BUILD)）。"; exit 1 ;; \
	esac
	@test -d "$(RELEASE_ARCHIVE)" || { echo "error: $(RELEASE_ARCHIVE) がありません。先に make archive を実行してください。"; exit 1; }
	@$(RELEASE_INFO_PLIST_CHECK)
	rm -rf "$(RELEASE_EXPORT_DIR)"
	@mkdir -p "$(dir $(RELEASE_EXPORT_OPTIONS_LOCAL))"
	cp "$(RELEASE_EXPORT_OPTIONS)" "$(RELEASE_EXPORT_OPTIONS_LOCAL)"
	/usr/libexec/PlistBuddy -c "Set :destination export" "$(RELEASE_EXPORT_OPTIONS_LOCAL)"
	@# 送るとき（make upload）と同じ設定で書き出す。
	/usr/libexec/PlistBuddy -c "Set :testFlightInternalTestingOnly $(if $(filter YES,$(INTERNAL_BUILD)),true,false)" "$(RELEASE_EXPORT_OPTIONS_LOCAL)"
	xcodebuild -exportArchive \
		-archivePath "$(RELEASE_ARCHIVE)" \
		-exportOptionsPlist "$(RELEASE_EXPORT_OPTIONS_LOCAL)" \
		-exportPath "$(RELEASE_EXPORT_DIR)" \
		-allowProvisioningUpdates $(RELEASE_AUTH)
	@ipa=$$(ls "$(RELEASE_EXPORT_DIR)"/*.ipa 2>/dev/null | head -n 1); \
	if [ -z "$$ipa" ]; then echo "error: $(RELEASE_EXPORT_DIR) に .ipa ができていません。"; exit 1; fi; \
	tmp=$$(mktemp -d); \
	unzip -q "$$ipa" -d "$$tmp"; \
	app=$$(ls -d "$$tmp"/Payload/*.app | head -n 1); \
	app_id=$$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$$app/Info.plist" 2>/dev/null); \
	echo "書き出し: $$ipa"; \
	status=0; \
	hint="署名なし（ARCHIVE_SIGNING=NO）のアーカイブにはエンタイトルメントが焼かれません。アーカイブを署名ありで作ったかを確かめてください（docs/release-flow.md の「署名ありのアーカイブ」）。"; \
	report() { \
		if [ "$(RELEASE_ENTITLEMENTS_CHECK)" = warn ]; then \
			if [ "$$GITHUB_ACTIONS" = true ]; then echo "::warning title=エンタイトルメントの照合::$$1 $$hint"; fi; \
			echo "warning: $$1"; \
			echo "         $$hint"; \
			echo "         RELEASE_ENTITLEMENTS_CHECK=warn なので止めずに続けます。"; \
		else \
			echo "error: $$1"; \
			echo "       $$hint"; \
			status=1; \
		fi; \
	}; \
	for pair in $(RELEASE_ENTITLEMENTS); do \
		where=$${pair%%:*}; \
		file=$${pair#*:}; \
		target="$$app$${where:+/$$where}"; \
		name=$$(basename "$$target"); \
		if [ ! -d "$$target" ]; then report "$$name が書き出したものに入っていません。"; continue; fi; \
		echo "--- 署名（$$name）"; \
		codesign -dv "$$target" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier)='; \
		echo "--- エンタイトルメント（$$name）"; \
		codesign -d --entitlements - "$$target" 2>/dev/null; \
		codesign -d --entitlements - --xml "$$target" > "$$tmp/entitlements.plist" 2>/dev/null || true; \
		echo "--- 照合（$$name）: $$file"; \
		missing=""; \
		for key in $$(plutil -p "$$file" | sed -n 's/^  "\([^"]*\)" => .*/\1/p'); do \
			/usr/libexec/PlistBuddy -c "Print :$$key" "$$tmp/entitlements.plist" >/dev/null 2>&1 || missing="$$missing $$key"; \
		done; \
		if [ -n "$$missing" ]; then \
			report "$$name に $$file のエンタイトルメントが載っていません:$$missing"; \
		else \
			echo "OK: $$file のキーはすべて載っています。"; \
		fi; \
		wrong=""; \
		for value in $(RELEASE_ENTITLEMENT_VALUES); do \
			key=$${value%%=*}; \
			/usr/libexec/PlistBuddy -c "Print :$$key" "$$file" >/dev/null 2>&1 || continue; \
			expected=$$(printf '%s' "$${value#*=}" | sed "s/@APP_ID@/$$app_id/"); \
			actual=$$(/usr/libexec/PlistBuddy -c "Print :$$key" "$$tmp/entitlements.plist" 2>/dev/null | sed 's/^ *//'); \
			printf '%s\n' "$$actual" | grep -Fqx -- "$$expected" || wrong="$$wrong $$key=$$expected"; \
		done; \
		if [ -n "$$wrong" ]; then \
			report "$$name のエンタイトルメントが、次の値になっていません:$$wrong"; \
		else \
			echo "OK: $$name のエンタイトルメントの値はすべて期待どおりです。"; \
		fi; \
	done; \
	rm -rf "$$tmp"; \
	exit $$status

# Config/ExportOptions.plist（destination=upload）で書き出し、そのまま App Store Connect へ送る。
# 送った時点で戻る。App Store Connect 側の処理（10 分〜1 時間）は待たない
# （CI では release.yml の submit ジョブと beta-distribute ジョブが scripts/asc.py wait-build で待つ）。
#
# INTERNAL_BUILD=YES（mode=testflight）は、testFlightInternalTestingOnly を true にした写しで送る。
# develop のビルドが、審査や外部テストへ回らないようにするため（Apple が社内テスト専用のビルドを受け付けない）。
# TESTFLIGHT_EXTERNAL=true のリポジトリでは、release.yml が develop のビルドも INTERNAL_BUILD=NO で送る。
#
# 手元の端末から叩いたときだけ確認を挟む。本当に送信され、同じビルド番号では
# 二度と送れなくなるため。CI（CI=true、標準入力が端末でない）では聞かない。
upload: release-auth
	@case "$(INTERNAL_BUILD)" in \
		YES | NO) ;; \
		*) echo "error: INTERNAL_BUILD は YES か NO を指定してください（いま: $(INTERNAL_BUILD)）。"; exit 1 ;; \
	esac
	@test -d "$(RELEASE_ARCHIVE)" || { echo "error: $(RELEASE_ARCHIVE) がありません。先に make archive を実行してください。"; exit 1; }
	@# ビルド番号はアーカイブの中にもう焼かれている。make upload BUILD_NUMBER=… と渡しても
	@# 番号は変わらず、App Store Connect に「同じビルド番号がある」と弾かれるので、先に止める。
	@build=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleVersion" "$(RELEASE_ARCHIVE)/Info.plist" 2>/dev/null); \
	if [ -n "$(BUILD_NUMBER)" ] && [ "$$build" != "$(BUILD_NUMBER)" ]; then \
		echo "error: make upload は BUILD_NUMBER を読みません（アーカイブのビルド番号は $${build}）。make archive BUILD_NUMBER=$(BUILD_NUMBER) でアーカイブを作り直してから送ってください。"; \
		exit 1; \
	fi
	@$(RELEASE_INFO_PLIST_CHECK)
	@if [ -t 0 ] && [ -z "$$CI" ]; then \
		build=$$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleVersion" "$(RELEASE_ARCHIVE)/Info.plist" 2>/dev/null); \
		printf '%s' "ビルド $$build を App Store Connect へ送信します$(if $(filter YES,$(INTERNAL_BUILD)),（TestFlight の社内テスト専用）)。よろしいですか？ [y/N] "; \
		read answer; \
		case "$$answer" in y | Y | yes) ;; *) echo "やめました。"; exit 1 ;; esac; \
	fi
	rm -rf "$(RELEASE_EXPORT_DIR)"
	@mkdir -p "$(dir $(RELEASE_EXPORT_OPTIONS_UPLOAD))"
	cp "$(RELEASE_EXPORT_OPTIONS)" "$(RELEASE_EXPORT_OPTIONS_UPLOAD)"
	/usr/libexec/PlistBuddy -c "Set :testFlightInternalTestingOnly $(if $(filter YES,$(INTERNAL_BUILD)),true,false)" "$(RELEASE_EXPORT_OPTIONS_UPLOAD)"
	xcodebuild -exportArchive \
		-archivePath "$(RELEASE_ARCHIVE)" \
		-exportOptionsPlist "$(RELEASE_EXPORT_OPTIONS_UPLOAD)" \
		-exportPath "$(RELEASE_EXPORT_DIR)" \
		-allowProvisioningUpdates $(RELEASE_AUTH)
	@echo "App Store Connect へ送信しました。処理が終わると TestFlight に現れます$(if $(filter YES,$(INTERNAL_BUILD)),（社内テスト専用。審査や外部テストには出せません）)。"
