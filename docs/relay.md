# 中継（relay/）

2026-12-06 に作った。相手の投函・スタンプ・取り消し・解除を、数秒で知らせるための中継（要件 R-2〜R-5・T-7〜T-9・T-14〜T-17・T-24・T-31・T-38）。
Cloudflare Workers と Durable Objects で動く。コードは `relay/`、テストは `relay/test/`。

所有者にしかできないこと（Cloudflare のアカウント、`wrangler` のログインとデプロイ、APNs の鍵の登録、通知サービス拡張の Bundle ID の登録、本番の App Attest の確認）は、下の「所有者に頼むこと」にまとめた。
鍵（.p8）やトークンは、リポジトリに入れない。

## 仕組み

```
送る端末 A ──(1) iCloud に保存──────────────▶ iCloud の共有ゾーン
          └─(1) POST /notify {to: B の鍵の ID, 用件, グループ, 記録の名前} ─▶ 中継
                                                          │ B の箱：A から受け取ってよいか（T-31）
                                                          │ 30 秒のまとめ（R-4）
                                                          ▼
                                       APNs ─▶ B の通知（通知サービス拡張が iCloud から一枚を取る）
                                            └▶ B のウィジェットのプッシュ
```

- 宛先は、相手の端末の App Attest の鍵の ID。鍵の ID は、相手の Device の記録に載っている（T-3）
- APNs のトークンは、受け取る端末が自分で中継に登録する（`PUT /inbox`）。トークンは相手にも iCloud にも渡さない
  - 2026-12-06 に所有者が決めた。トークンを宛先にすると、解除した元の相手が、覚えているトークンで受け取る側の登録を横取りできてしまうため
- 中継を通るのは、宛先の鍵の ID・用件・グループの ID・記録の名前だけ。名前や絵は通さない（T-8）。通知の文は、受け取った端末の通知サービス拡張が書く
- 中継が持つのは、受け取る人ごとの箱（トークン・受け取ってよい相手・30 秒の窓・時刻指定の予約・送り直しの控え）と、送る人の鍵ごとの箱（App Attest の公開鍵・カウンタ・回数の上限）と、APNs の JWT を1つだけ持つ箱だけ（T-17）
  - 送る人の鍵ごとの箱に書くのは、確かめが通ったあとだけ（証明が通った登録と、署名が通った頼み）。名乗っただけの鍵の ID では箱を作らない
- 用件ごとの送り分け（要件の表）

| 用件 | 通知 | アプリを裏で起こす | ウィジェット |
|---|---|---|---|
| 投函（post） | 出す | − | 送る |
| スタンプ（stamp） | 出す | − | 送る |
| 取り消し（delete） | 出さない | 送る | 送る |
| 解除（unpair） | 出さない | 送る | 送る |

  - 受け取る人が設定で通知を切っていれば（F-4）、投函とスタンプも「アプリを裏で起こす」にする
  - 取り消しと解除は通知を出さないので、通知サービス拡張は動かない。アプリを裏で起こして、iCloud から取り直させ、ウィジェットの写しを直す
- まとめ方（R-4・T-16）：受け取る人ごとに、最初の1回はすぐ送り、そこから 30 秒の窓を開く。窓の間に来た頼みは、同じ送り主の同じ用件（投函どうし・スタンプどうし）ごとに最後の1回だけを残し、窓の終わりに送る。送ったら、また 30 秒の窓を開く
  - 取り消しと解除は、窓に関係なくすぐ送る。後の投函に上書きされて取り消しが届かない、ということが無いように。取り消した一枚の待っている投函と、解除した相手の待っている知らせ・予約は捨てる
  - 2026-12-06 のレビューで直した。前は、用件や送り主が違っても窓の中の最後の1件だけが残り、投函がスタンプに上書きされて届かないことがあった
- 送り直し：APNs が混んでいた（429）・具合が悪かった（5xx）・届かなかったときは、10 秒・1 分・5 分おいて、届かなかった先（端末かウィジェットか）だけを送り直す。それでも届かなければ諦める（iCloud の知らせが遅れて追いつく）
- 使えなくなったトークン：APNs が端末のトークンを使えないと返したら（410・BadDeviceToken など）、トークンだけを捨てる。受け取ってよい相手と予約は残し、同じ鍵で登録し直したら（トークンが変わった、開発用と本番用を取り違えた、など）そこから届ける。30 日登録し直されなければ箱を消す
  - アプリを入れ直すと App Attest の鍵も作り直しになり、宛先が変わる。前の鍵の箱に置かれた予約は届かない（相手のアプリが新しい鍵を知るのは、Device の記録が届いてから）
- APNs の JWT：1つの箱（`TokenObject`）で作り、50 分は全部の箱で同じものを使う。箱ごとに作ると、箱が眠って起きるたびに新しい JWT になり、APNs が `429 TooManyProviderTokenUpdates` を返すおそれがあるため
- 時刻指定（T-38）：`POST /schedule` で受け取る人の箱に予約を置き、Durable Objects の alarm で時刻まで待つ。時刻が来たら、ふだんの投函と同じ知らせを送り、予約を消す。取り消すと予約も消す（`DELETE /schedule`）。予約の後に解除されていれば送らない

## 窓口

| 窓口 | すること | 確かめ |
|---|---|---|
| `POST /attest/challenge` | 鍵の登録の前に、challenge（鍵の ID に結びつけ、中継の秘密で署名した 5 分の値）をもらう。箱には書かない | なし（IP ごとの上限） |
| `POST /attest` | App Attest の証明と、もらった challenge で鍵を登録する。開発用の中継だけは、シミュレータ向けのソフトの鍵も受け付ける（T-15）。本文の上限はここだけ 48KB（本物の証明はレシートと証明書2枚を含み、5KB を超えた例がある） | 証明（IP ごとの上限） |
| `PUT /inbox` | 受け取る側の登録：トークン・通知を出すか・受け取ってよい相手（T-31） | アサーション |
| `DELETE /inbox` | 受け取る側の取り消し（解除。予約もまとめて消える） | アサーション |
| `POST /notify` | 知らせを頼む | アサーション |
| `POST /schedule` | 時刻指定の投函の予約（T-38） | アサーション |
| `DELETE /schedule` | 予約の取り消し。予約した本人だけが消せる | アサーション |
| `GET /live` | 常時接続（T-36）。今回は作っていない（501 を返す） | − |

- アサーションは、見出しの `x-inkling-key`（鍵の ID）と `x-inkling-assertion`（base64）で渡す。clientData は「メソッド パス\n本文」。窓口や本文を差し替えた頼みは通らない。カウンタが進んでいない頼み（使い回し）も通らない
  - カウンタは、前より大きいものしか通さない。**アプリは同じ端末の頼みを1つずつ順に送る**（`RelayClient` は前の頼みの返事を待ってから次を送る）。それでも順が入れ替わったときは、`401 {"error":"stale"}` が返るので、アサーションを作り直して一度だけ送り直す
- 回数の上限は2つある
  - 鍵ごと：続けて 30 回まで、そのあとは 20 秒に1回ずつ戻る（1時間に 180 回ほど）。数えるのは署名が通った頼みだけ。ほかの人が鍵の ID を名乗って叩いても、持ち主の上限は減らない
  - IP ごと（Workers の Rate Limiting）：確かめの要らない窓口（`/attest/challenge`・`/attest`）は1分に 20 回、確かめに落ちた頼みは1分に 30 回まで。Cloudflare の拠点ごとのおおよその数
  - 2026-12-06 のレビューで直した。前は名乗った鍵の ID ごとに数えていて、解除した元の相手が challenge を叩くだけで、相手の頼みを 429 にでき、登録の途中の challenge も上書きできた
- 運営が端末を止める道具（T-32）は、まだ無い。別の PR で作る

## アプリ側（T-3・T-9・T-29・T-31・F-4）

| どこ | すること |
|---|---|
| `Inkling/Relay/RelayClient.swift` | 鍵を用意して中継に登録する（`prepare`）。受け取る側の登録（`PUT/DELETE /inbox`）。知らせ・予約を頼む。頼みは1つずつ順に送る（カウンタが送った順に届くように） |
| `Inkling/Sync/CloudSync.swift` | 鍵の ID と環境を Device の記録に載せる（T-3）。投函・スタンプ・取り消し・解除のとき、iCloud への保存と同時に中継を呼ぶ（R-5）。つながっている相手の鍵の ID を、受け取ってよい相手として渡す（T-31） |
| `Inkling/App/AppDelegate.swift` | トークンを受け取って登録する。アプリを開いている間は通知を出さずに取りに行く（T-29）。通知を押したら、その一枚を描いた順に見せる（F-20）。中継がアプリを起こしたら、iCloud から取り直す |
| `InklingNotifications/` | 通知サービス拡張（T-9）。iCloud から一枚を取り、App Group に置き、名前と小さな絵を付け、ウィジェットを描き直させる。まだ見えなければ約6秒の間、取り直す（R-5） |
| `Inkling/Settings/SettingsScreen.swift` | 「通知」の切り替え（F-4）。中継の場所が書いてあるビルドで、ふたりのときだけ出る |

- 通知の許可は、相手とつながったときに一度だけ聞く。中継に渡す「通知を出すか」は、iOS の許可と設定の切り替えの両方がオンのとき
- 鍵の ID は、起動のときとアプリが前に出たときに用意し直し、中継に登録できたら（鍵を作り直したときも）すぐ Device の記録に載せる。受け取る側の箱も新しい鍵で登録し直す
  - 鍵を作り直すのは、App Attest が `invalidKey` を返したときと、中継が鍵を断った（`invalid`・`conflict`）ときだけ。登録に続けて失敗したら、1 分・4 分・16 分…（最長 1 日）おいてから試す（App Attest の証明を何度も作らない）
- 時刻を決めた一枚の予約を、中継に預けられなかったとき（相手の箱がまだ無い・相手がまだこの端末の鍵を知らない・届かなかった）は、控えておいて、アプリが前に出たとき・知らせが届いたとき・相手の鍵が変わったときに預け直す。時刻がもう来ていれば、ふだんの投函と同じに知らせる（1日より前のものは諦める）
- 取り消した一枚の通知（投函とスタンプ）と、解除したふたりの通知は、通知センターからも消す（F-8）。取り消しの知らせでアプリが起きたときと、iCloud から消えたと分かったとき
- iCloud への保存が失敗した一枚は（中継には保存と同時に頼んでいるので、相手には知らせだけが届いている）、取り消しの知らせを送って相手の通知を消させる。もう一度送れば、また知らせる
- ウィジェットで押した ♡ は、押してから 5 分のうちにアプリが動いたときだけ知らせる（何時間も前の ♡ が、いま押したように届かないように）
- 中継の場所は `Config/Base.xcconfig` の `RELAY_HOST_Debug`（開発用の中継）と `RELAY_HOST_Release`（本番の中継）。空のあいだは中継を使わず、いままでどおり iCloud の知らせだけで動く
  - `https://` を付けないホスト名だけを書く（xcconfig では `//` から後ろがコメントになるため）
  - 手元の `wrangler dev` で試すときは、`Config/Secrets.xcconfig`（.gitignore 済み）に `RELAY_HOST_Debug = localhost:8787` と書く。シミュレータから Mac の localhost に届く

### 最初の版でできないこと

- ウィジェットの ♡ ボタンは、中継を呼ばない。ウィジェットは App Attest の鍵を持てない（鍵はアプリのもの）ので、♡ は iCloud に書くだけにして、次にアプリが動いたときにアプリが知らせる（相手に届くのが遅れることがある）
- 宛先は人ごとに1つ（その人がいちばん新しく Device の記録を書いた端末の鍵）。最初の版は iPhone だけなので、ひとりで2台の iPhone を使うと、片方にしか知らせが届かない（もう片方は iCloud の知らせで追いつく）
- 送り手を止める道具（T-32）・描いています（T-36）・ライブアクティビティ（T-37）は、まだ無い

## 開発用と本番用（T-24・T-15）

`relay/wrangler.jsonc` の env で分ける。いつも `--env dev` か `--env production` を付ける。

| | dev（`inkling-relay-dev`） | production（`inkling-relay`） |
|---|---|---|
| 使うアプリ | Xcode から入れたアプリ・シミュレータ | TestFlight・App Store |
| APNs | `api.sandbox.push.apple.com` | `api.push.apple.com` |
| App Attest | 開発環境（`appattestdevelop`） | 本番環境（`appattest`） |
| シミュレータの抜け道 | 開ける（`ALLOW_DEV_KEYS=true`） | 開けない（`ATTEST_ENVIRONMENT=production` のときは、設定を誤っても開かない） |

シミュレータでは App Attest が使えないので、開発用のビルドだけ、ソフトの鍵（CryptoKit）で同じ形のアサーションを作る。
アプリ側の抜け道は `#if DEBUG` の中だけに置き、本番のアーカイブに入っていないことを `make archive` の検査で確かめる。

## テスト

```sh
make relay-test            # npm ci → 型の確かめ → 単体のテスト
```

- 単体のテストは `relay/test/`。CBOR・証明書の鎖・証明とアサーション（テストの中で作った CA で、本物と同じ形を組み立てる）・30 秒のまとめ・受け取ってよい相手・用件ごとの送り分け・時刻指定・APNs の見出しと JWT・ログの伏せ字を見る
- CI（`.github/workflows/build.yml`）は、まだ中継のテストを動かさない（ワークフローは所有者が見て変える決まりのため）。足すなら、`build` とは別のジョブで `make relay-test` を動かす
- 動いている中継に窓口を通して頼んでみるテストもある（ふだんは動かさない）

```sh
cd relay
npx wrangler dev --env dev                                # 手元で動かす（Cloudflare のアカウントは要らない）
RELAY_URL=http://localhost:8787 npm run test:e2e           # 別のターミナルで
```

## 所有者に頼むこと

### 1. Cloudflare にログインする（一度だけ）

```sh
cd relay
npm ci
npx wrangler login
```

- Durable Objects は SQLite のもの（`new_sqlite_classes`）を使っている。無料のプランでも使える

### 2. APNs の鍵を作る（一度だけ）

1. Apple Developer の「Certificates, Identifiers & Profiles」→「Keys」→「+」
2. 「Apple Push Notifications service (APNs)」に印を付け、環境は「Sandbox & Production」にする
3. 鍵（`AuthKey_XXXXXXXXXX.p8`）を落とし、リポジトリの外（例：`~/keys/`）に置く。鍵の ID（10 文字）を控える
   - M1 の試し打ち（`scripts/send-widget-push.swift`）で作った鍵があれば、同じものでよい

### 3. 鍵を中継に入れる（env ごとに）

```sh
cd relay
npx wrangler secret put APNS_KEY_ID --env dev                                   # 鍵の ID を打つ
npx wrangler secret put APNS_PRIVATE_KEY --env dev < ~/keys/AuthKey_XXXXXXXXXX.p8
npx wrangler secret put APNS_KEY_ID --env production
npx wrangler secret put APNS_PRIVATE_KEY --env production < ~/keys/AuthKey_XXXXXXXXXX.p8
```

- secret は Cloudflare に置かれ、リポジトリにもログにも出ない
- challenge（鍵の登録の前に渡す値）の署名の鍵も、`APNS_PRIVATE_KEY` から導く（HKDF で別の鍵にする）。secret を増やさずに済む。APNs の鍵を替えると、その時点で出ていた challenge（5 分）は使えなくなるが、アプリが取り直す

### 4. デプロイする

```sh
cd relay
npm run deploy:dev
npm run deploy:production
```

- いつも `--env dev` か `--env production` を付ける（npm の scripts は付けてある）。付け忘れても、いちばん上の name が `inkling-relay-no-env` なので、本番（`inkling-relay`）は上書きされない。間違ってできた `inkling-relay-no-env` は、ダッシュボードから消してよい
- 出てきた URL（`https://inkling-relay-dev.<アカウント>.workers.dev` と `https://inkling-relay.<アカウント>.workers.dev`）を控える
- URL は秘密ではない。アプリが読む先として、`Config/Base.xcconfig` の `RELAY_HOST_Debug` に開発用の、`RELAY_HOST_Release` に本番のホスト名（`https://` を付けない）を書き、作業ブランチから develop への PR でコミットする
  - 書くまでは、アプリは中継を使わない（設定の「通知」も出ない）
  - `RELAY_HOST_Release` を書く PR で、`CHANGELOG.md` に「相手が絵や返事を送ると、通知でお知らせします（設定で切れます）」を足す。空のまま出す版の変更点には書かない（事実と違うため）

### 5. デプロイを確かめる

```sh
cd relay
RELAY_URL=https://inkling-relay-dev.<アカウント>.workers.dev npm run test:e2e   # 開発用：通る
curl -i https://inkling-relay.<アカウント>.workers.dev/live                      # 本番：501 が返る
```

- 開発用の確かめは偽のトークンで送るので、通知は届かない。Cloudflare のダッシュボードの Workers のログに `apns.sent type=alert status=400 reason=BadDeviceToken` が出ていれば、Workers から APNs に届いている（APNs は HTTP/2 だけを受け付ける。Workers の fetch で届くかは、ここで初めて分かる）
- ログにトークンや鍵の ID が出ていないことも見る（T-17。長い並びは `[伏せ字]` になる）

### 6. 通知サービス拡張の Bundle ID を登録する（アプリ側の PR を develop に入れる前に）

2026-12-06 に登録した（iCloud のコンテナと App Groups も付けた）。作り直すときのために、手順を残す。

アプリ側の PR で、通知サービス拡張（`com.iam74k4.Inkling.Notifications`）が増えた。CI の書き出しは自動署名でも Bundle ID の登録や
Capability の変更をしないので、登録しないまま develop に入れると、release.yml が TestFlight へ送る段階でプロファイルを作れずに止まる。

1. Certificates, Identifiers & Profiles →「Identifiers」→「+」→「App IDs」→「App」
2. Bundle ID は Explicit で `com.iam74k4.Inkling.Notifications`
3. Capability は **iCloud**（CloudKit。コンテナ `iCloud.com.iam74k4.Inkling` を選ぶ）と **App Groups**（`group.com.iam74k4.Inkling` を選ぶ）。Push Notifications は要らない
   - 手元の Xcode で一度実機に入れれば、自動で登録される。そのときも、Identifiers で iCloud のコンテナと App Groups が付いているかを確かめる
4. `docs/release-flow.md` の「一度だけの準備」の表にも足してある

### 7. 本番の App Attest を確かめる（TestFlight のビルドで）

本番の App Attest は、TestFlight か App Store のアプリでしか試せない（Xcode から入れたアプリは開発環境）。

1. アプリ側の PR が develop に入り、TestFlight のビルドが届いたら、実機で入れて相手とつなぐ
2. Workers のログ（production）に `attest.registered source=attest` が出て、`attest.invalid` が出ていないこと
3. 送り合って、通知が届くこと（`docs/device-test.md` の「中継ができてから」）

App Attest のエンタイトルメント（`com.apple.developer.devicecheck.appattest-environment`）は付けていない。
Apple の資料（[Preparing to use the app attest service](https://developer.apple.com/documentation/devicecheck/preparing-to-use-the-app-attest-service)）では、
付けなければ開発中は開発環境を使い、TestFlight・App Store で配ったアプリは、付け方によらず本番環境になる。付けるのは「開発中に本番環境を使いたいとき」だけ。
中継の env（開発用は開発環境、本番用は本番環境）もこれに合わせてある。実機ではまだ確かめていない。
2 で `attest.registered` が出ず、アプリのログ（Console.app の `Relay`）に「鍵を登録できませんでした」が続くときは、
Identifiers の `com.iam74k4.Inkling` で「App Attest」に印を付けてプロファイルを作り直し、もう一度試す。

## まだ確かめていないこと

- Workers の fetch から APNs（HTTP/2）に届くか。上の 5 で確かめる
- 本物の App Attest の証明の大きさ。資料では、本番で要求が 5KB を超えた例がある。`/attest` だけ本文の上限を 48KB にしたので、収まるはず
- Cloudflare が箱をまたいで APNs への接続を使い回すか。分からないので、JWT は全部の箱で同じものを使う（上の「APNs の JWT」）
- 本番の App Attest の証明が通るか。上の 7 で確かめる（テストでは、テストの中で作った CA で、同じ形を確かめただけ）
- App Attest のエンタイトルメントと App ID の「App Attest」が無くても、実機で `attestKey` が通るか。資料では要らないが、上の 7 で確かめる
- アプリが裏で起こされたとき（取り消しの知らせ）に、通知センターの通知を消せるか
- 実機どうしで、送ってから通知・画面・ウィジェットが変わるまでの秒数（R-6）
- アプリ側は、シミュレータでビルドとテスト（`make ci`）が通るところまで。中継につないで、通知が届き、通知サービス拡張が文と絵を書き直すところは、
  中継のデプロイ（上の 4）のあとで `docs/device-test.md` の「中継ができてから」に沿って確かめる
- 通知サービス拡張が使えるメモリ（約 24 MB）に、大きな紙の絵が収まるか。長い辺を 600 ピクセルほどに縮めて描いているが、実機では測っていない
