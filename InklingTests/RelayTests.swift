import CloudKit
import CryptoKit
import DeviceCheck
import Foundation
import PencilKit
import Testing
@testable import Inkling

/// 中継の知らせ（要件 T-7〜T-9・T-14〜T-16・T-31）。中継やサーバーには触らず、アプリ側の読み書きだけを確かめる。
struct RelayNoteTests {
    private let group = UUID()
    private let doodle = UUID()

    private func userInfo(kind: String, record: String) -> [AnyHashable: Any] {
        ["aps": ["alert": ["title": "Inkling", "body": "絵が届きました"]],
         "inkling": ["kind": kind, "group": group.uuidString, "record": record]]
    }

    @Test func 投函の知らせを読む() throws {
        let note = try #require(RelayNote(userInfo: userInfo(kind: "post", record: doodle.uuidString)))
        #expect(note.kind == .post)
        #expect(note.groupID == group)
        #expect(note.doodleID == doodle)
        #expect(note.openURL == URL(string: "inkling://doodle/\(doodle.uuidString)"))
        // ウィジェットから開いたときと同じ形の URL なので、描く画面（CanvasScreen.doodle(for:)）が同じ読み方で一枚を探せる（要件 F-20）。
        let url = try #require(note.openURL)
        #expect(url.scheme == "inkling")
        #expect(url.host == "doodle")
        #expect(UUID(uuidString: url.lastPathComponent) == doodle)
    }

    @Test func スタンプの知らせは返事の記録の名前から一枚と付けた人を読む() throws {
        let record = StoredReaction.recordName(doodleID: doodle, kind: .thanks, fromID: "_abc123")
        let note = try #require(RelayNote(userInfo: userInfo(kind: "stamp", record: record)))
        #expect(note.doodleID == doodle)
        let stamp = try #require(note.stamp)
        #expect(stamp.kind == .thanks)
        #expect(stamp.fromID == "_abc123")
    }

    @Test func 中継の知らせでなければ読まない() {
        // iCloud の変更の知らせ（CKSyncEngine が受け取る）には inkling の鍵が無い。
        #expect(RelayNote(userInfo: ["ck": ["ce": 1]]) == nil)
        #expect(RelayNote(userInfo: userInfo(kind: "live", record: "")) == nil)
        #expect(RelayNote(userInfo: ["inkling": ["kind": "post", "group": "not-a-uuid", "record": ""]]) == nil)
    }

    @Test func 解除の知らせは一枚を指さない() throws {
        let note = try #require(RelayNote(userInfo: userInfo(kind: "unpair", record: "")))
        #expect(note.doodleID == nil)
        #expect(note.openURL == nil)
        #expect(note.stamp == nil)
    }

    @Test func 返事の記録の名前が崩れていればスタンプを読まない() {
        let broken = RelayNote(kind: .stamp, groupID: group, record: "reaction.\(doodle.uuidString).wink._abc")
        #expect(broken.stamp == nil)
        let short = RelayNote(kind: .stamp, groupID: group, record: "reaction.\(doodle.uuidString)")
        #expect(short.stamp == nil)
    }
}

/// 通知の文（要件 T-8・T-9・D-6）。中継の仮の文を、受け取った端末が名前つきに書き直す。
struct RelayNoteTextTests {
    private func meta(texts: [String]) -> DoodleMeta {
        DoodleMeta(id: UUID(), from: "あおい", fromID: "_you", sentAt: .now, shape: .small, canvasWidth: 170, canvasHeight: 170,
                   texts: texts.map { TextItem(text: $0, centerX: 50, centerY: 50, size: .medium, color: .sumi, createdAt: .now) })
    }

    @Test func 投函は送った人の名前を題にする() {
        let text = RelayNoteText.post(meta(texts: []), hideWords: false)
        #expect(text.title == "あおい")
        #expect(text.body == "絵が届きました")
    }

    @Test func 置いた文字があれば添える() {
        let text = RelayNoteText.post(meta(texts: ["おはよ", "", "いってきます"]), hideWords: false)
        #expect(text.body == "絵が届きました「おはよ、いってきます」")
    }

    @Test func ロック中は隠す設定なら文字を出さない() {
        let text = RelayNoteText.post(meta(texts: ["ないしょ"]), hideWords: true)
        #expect(text.body == "絵が届きました")
    }

    @Test func スタンプは付けた人とスタンプの名前を書く() {
        #expect(RelayNoteText.stamp(.heart, from: "あおい") == .init(title: "あおい", body: "あなたの絵に「ハート」が届きました"))
        // 名前の写しが無い（前の版のアプリが書いた写し）ときは「相手」。
        #expect(RelayNoteText.stamp(.laugh, from: nil).title == "相手")
        #expect(RelayNoteText.stamp(.laugh, from: "").title == "相手")
    }
}

/// 中継の宛先（要件 T-3・T-24・T-31）。
struct RelayAddressTests {
    private let zoneID = CKRecordZone.ID(zoneName: "couple.\(UUID().uuidString)", ownerName: CKCurrentUserDefaultName)

    @Test func 宛先はつながった相手の同じ環境の鍵だけ() {
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: CKCurrentUserDefaultName, createdAt: .now)
        group.upsert(.init(id: "me", name: "たかし", updatedAt: .now, relayKeyID: "mykey", relayEnvironment: "development"))
        group.upsert(.init(id: "you", name: "あおい", updatedAt: .now, relayKeyID: "yourkey", relayEnvironment: "development"))
        // まだつながっていない（相手を待っている）グループには送らない。
        #expect(group.relayKeys(me: "me", environment: "development").isEmpty)
        group.pairedAt = .now
        #expect(group.relayKeys(me: "me", environment: "development") == ["yourkey"])
        // 相手が本番のビルド（TestFlight）なら、開発用の中継からは届かない（要件 T-24）。
        #expect(group.relayKeys(me: "me", environment: "production").isEmpty)
        // 自分が誰か分からないうちは送らない（自分に送ってしまわないように）。
        #expect(group.relayKeys(me: nil, environment: "development").isEmpty)
    }

    @Test func 前の版の端末は宛先を持たない() {
        var group = CloudGroup(id: UUID(), kind: .couple, ownerName: CKCurrentUserDefaultName, createdAt: .now)
        group.pairedAt = .now
        group.upsert(.init(id: "you", name: "あおい", updatedAt: .now))
        #expect(group.relayKeys(me: "me", environment: "development").isEmpty)
    }

    @Test func 端末の記録に鍵のIDと環境を載せて読み戻せる() throws {
        let record = CKRecord(recordType: CloudRecords.deviceType, recordID: CloudRecords.deviceRecordID(UUID(), in: zoneID))
        CloudRecords.fill(record, with: .init(memberID: "_me", name: "たかし", widgetSizes: [:], updatedAt: .now,
                                              morningMinutes: nil, timeZone: nil, relayKeyID: "key-id", relayEnvironment: "production"))
        let member = try #require(CloudRecords.member(from: record))
        #expect(member.relayKeyID == "key-id")
        #expect(member.relayEnvironment == "production")
        // トークンは載せない（要件 T-3）。宛先の鍵の ID と環境だけ。
        #expect(!record.allKeys().contains { $0.lowercased().contains("token") })
    }
}

/// 中継への頼みの署名（要件 T-15）。中継（relay/src/attest.ts）と同じ形で作っているかを確かめる。
struct RelaySigningTests {
    @Test func 署名する中身はメソッドと道と本文() {
        let body = Data(#"{"kind":"post"}"#.utf8)
        let data = RelayClient.clientData(method: "POST", path: "/notify", body: body)
        #expect(String(decoding: data, as: UTF8.self) == "POST /notify\n{\"kind\":\"post\"}")
    }

    @Test func 中継の断りの理由を読む() {
        // stale はカウンタの入れ替わり（作り直して送り直す）、unknown は中継が鍵を知らない（登録し直す）。
        #expect(RelayClient.errorCode(Data(#"{"error":"stale"}"#.utf8)) == "stale")
        #expect(RelayClient.errorCode(Data(#"{"error":"unknown"}"#.utf8)) == "unknown")
        #expect(RelayClient.errorCode(Data("not json".utf8)) == nil)
    }

    @Test func 開発用の鍵のauthenticatorDataはAppAttestと同じ並び() {
        let authData = DevSigner.authenticatorData(appID: "TEAM.com.example.App", counter: 0x0102_0304)
        #expect(authData.count == 37)
        #expect(authData.prefix(32) == Data(SHA256.hash(data: Data("TEAM.com.example.App".utf8))))
        #expect(authData[32] == 0x40)
        #expect(Array(authData.suffix(4)) == [0x01, 0x02, 0x03, 0x04])
    }

    @Test func 開発用の鍵のアサーションはCBORの2つの欄() {
        let signature = Data(repeating: 0xAB, count: 70)
        let authData = Data(repeating: 0xCD, count: 37)
        let cbor = DevSigner.assertionCBOR(signature: signature, authenticatorData: authData)
        // 2つの組の写像、"signature"（9文字）に70バイト、"authenticatorData"（17文字）に37バイト。
        var expected = Data([0xA2, 0x69]) + Data("signature".utf8) + Data([0x58, 70]) + signature
        expected += Data([0x71]) + Data("authenticatorData".utf8) + Data([0x58, 37]) + authData
        #expect(cbor == expected)
    }
}

/// #17 のレビューで直したところ（要件 T-3・T-15・T-38・F-8・R-5・F-20）。
struct RelayReviewTests {
    private let keys = ["a", "b", "c"]

    private func reply(_ results: [String: String]) -> Data {
        try! JSONEncoder().encode(["results": results])
    }

    @Test func 予約を預けられなかった宛先だけを返す() {
        let data = reply(["a": "scheduled", "b": "unknown", "c": "too-far"])
        #expect(RelayClient.unsettled(status: 202, reply: data, keys: keys) == ["b", "c"])
    }

    @Test func 時刻が来ていてすぐ送ったものは預けられたとみなす() {
        let data = reply(["a": "sent", "b": "queued", "c": "retrying"])
        #expect(RelayClient.unsettled(status: 202, reply: data, keys: keys).isEmpty)
    }

    @Test func 返事が読めない予約は全部の宛先を預け直す() {
        #expect(RelayClient.unsettled(status: 0, reply: Data(), keys: keys) == keys)
        #expect(RelayClient.unsettled(status: 429, reply: Data(#"{"error":"limited"}"#.utf8), keys: keys) == keys)
        #expect(RelayClient.unsettled(status: 202, reply: Data("x".utf8), keys: keys) == keys)
        // 返事に無い宛先も預け直す。
        #expect(RelayClient.unsettled(status: 202, reply: reply(["a": "scheduled"]), keys: keys) == ["b", "c"])
    }

    @Test func 鍵を捨てるのは中継が鍵を断ったときだけ() {
        #expect(RelayClient.rejectsKey(status: 400, reply: Data(#"{"result":"invalid"}"#.utf8)))
        #expect(RelayClient.rejectsKey(status: 409, reply: Data(#"{"result":"conflict"}"#.utf8)))
        #expect(!RelayClient.rejectsKey(status: 400, reply: Data(#"{"result":"no-challenge"}"#.utf8)))
        #expect(!RelayClient.rejectsKey(status: 403, reply: Data(#"{"result":"dev-not-allowed"}"#.utf8)))
        #expect(!RelayClient.rejectsKey(status: 503, reply: Data()))
    }

    @Test func 登録に続けて失敗したら間をあけて試す() {
        #expect(RelayClient.registerCooldown(failures: 0) == 0)
        #expect(RelayClient.registerCooldown(failures: 1) == 0)
        #expect(RelayClient.registerCooldown(failures: 2) == 60)
        #expect(RelayClient.registerCooldown(failures: 3) == 240)
        #expect(RelayClient.registerCooldown(failures: 30) == 24 * 60 * 60)
    }

    @Test func 鍵を作り直すのはinvalidKeyのときだけ() {
        #expect(RelaySigner.isInvalidKey(.invalidKey))
        #expect(!RelaySigner.isInvalidKey(.invalidInput))
        #expect(!RelaySigner.isInvalidKey(.serverUnavailable))
    }

    @Test func 取り消した一枚と解除したふたりの通知を選ぶ() {
        let group = UUID(), other = UUID(), doodle = UUID(), kept = UUID()
        let delivered: [(identifier: String, note: RelayNote?)] = [
            ("post", RelayNote(kind: .post, groupID: group, record: doodle.uuidString)),
            ("stamp", RelayNote(kind: .stamp, groupID: group, record: StoredReaction.recordName(doodleID: doodle, kind: .heart, fromID: "_you"))),
            ("kept", RelayNote(kind: .post, groupID: group, record: kept.uuidString)),
            ("other", RelayNote(kind: .post, groupID: other, record: UUID().uuidString)),
            ("plain", nil),
        ]
        #expect(DeliveredNotes.identifiers(in: delivered, doodleIDs: [doodle], groupIDs: []) == ["post", "stamp"])
        #expect(DeliveredNotes.identifiers(in: delivered, doodleIDs: [], groupIDs: [other]) == ["other"])
        #expect(DeliveredNotes.identifiers(in: delivered, doodleIDs: [], groupIDs: []).isEmpty)
    }

    @Test func ウィジェットの古いハートは知らせない() {
        let now = Date()
        let reaction = StoredReaction(doodleID: UUID(), kind: .heart, fromID: "_me", groupID: UUID(), createdAt: now)
        let fresh = ReactionChange(reaction: reaction, added: true, at: now.addingTimeInterval(-60), sent: true)
        let stale = ReactionChange(reaction: reaction, added: true, at: now.addingTimeInterval(-10 * 60), sent: true)
        let removed = ReactionChange(reaction: reaction, added: false, at: now, sent: true)
        #expect(CloudSync.shouldNotifyStamp(fresh, now: now))
        #expect(!CloudSync.shouldNotifyStamp(stale, now: now))
        #expect(!CloudSync.shouldNotifyStamp(removed, now: now))
    }

    @Test func 預けられなかった予約の扱い() {
        let now = Date()
        func meta(deliverAt: Date?) -> DoodleMeta {
            DoodleMeta(id: UUID(), from: "自分", fromID: "_me", sentAt: now.addingTimeInterval(-3600), shape: .small,
                       canvasWidth: 170, canvasHeight: 170, deliverAt: deliverAt)
        }
        #expect(CloudSync.retryPlan(for: meta(deliverAt: now.addingTimeInterval(3600)), now: now) == .schedule)
        #expect(CloudSync.retryPlan(for: meta(deliverAt: now.addingTimeInterval(-3600)), now: now) == .notify)
        #expect(CloudSync.retryPlan(for: meta(deliverAt: now.addingTimeInterval(-2 * 24 * 3600)), now: now) == .drop)
        #expect(CloudSync.retryPlan(for: meta(deliverAt: nil), now: now) == .drop)
    }

    @MainActor @Test func 押した通知の開く予定は少しの間だけ持つ() {
        let url = URL(string: "inkling://doodle/\(UUID().uuidString)")!
        let pushed = Date()
        NotificationRouter.open(url, at: pushed)
        #expect(NotificationRouter.current(now: pushed.addingTimeInterval(5)) == url)
        #expect(NotificationRouter.current(now: pushed.addingTimeInterval(NotificationRouter.lifetime + 1)) == nil)
        // 期限を過ぎたら捨てたので、そのあとは時刻を戻しても出てこない。
        #expect(NotificationRouter.current(now: pushed) == nil)
    }
}
