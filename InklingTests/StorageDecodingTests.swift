import Foundation
import Testing
@testable import Inkling

/// 保存したデータの読み込み（要件 T-33・T-34）。
struct StorageDecodingTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(json.utf8))
    }

    @Test func 文字の欄が無い前の形も読める() throws {
        let meta = try decode(DoodleMeta.self, """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","from":"あおい","sentAt":"2026-11-29T00:00:00Z",
         "shape":"medium","canvasWidth":336,"canvasHeight":128}
        """)
        #expect(meta.texts.isEmpty)
        #expect(meta.shape == .medium)
        // 届ける時刻の欄も無い（すぐ届いた一枚として読む）。
        #expect(meta.deliverAt == nil)
        #expect(meta.arrivesAt == meta.sentAt)
    }

    @Test func 時刻を決めた相手の一枚は時刻まで見せない() {
        let sent = Date(timeIntervalSince1970: 1_000)
        let at = Date(timeIntervalSince1970: 5_000)
        let meta = DoodleMeta(id: UUID(), from: "あおい", fromID: "you", sentAt: sent, shape: .small, canvasWidth: 100, canvasHeight: 100, deliverAt: at)
        #expect(meta.arrivesAt == at)
        #expect(meta.isWaiting(at: Date(timeIntervalSince1970: 4_999)))
        #expect(!meta.isVisible(me: "me", at: Date(timeIntervalSince1970: 4_999)))
        #expect(meta.isVisible(me: "me", at: at))
        // 送った本人には、届く前から見える。並びは送った順。
        #expect(meta.isVisible(me: "you", at: sent))
        #expect(meta.sortDate(me: "you") == sent)
        #expect(meta.sortDate(me: "me") == at)
    }

    @Test func 知らない色や大きさは既定の値で読む() throws {
        let meta = try decode(DoodleMeta.self, """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","from":"あおい","sentAt":"2026-11-29T00:00:00Z",
         "shape":"extraLarge","canvasWidth":336,"canvasHeight":128,
         "texts":[{"id":"7F9619FF-8B86-D011-B42D-00C04FC964FF","text":"またね","centerX":10,"centerY":20,
                   "size":"huge","color":"murasaki","createdAt":"2026-11-29T00:00:00Z"}]}
        """)
        #expect(meta.shape == .small)
        #expect(meta.texts.first?.color == .sumi)
        #expect(meta.texts.first?.size == .medium)
        #expect(meta.texts.first?.text == "またね")
    }

    @Test func 書いて読むと同じになる() throws {
        let item = TextItem(text: "おつかれ", centerX: 40, centerY: 30, size: .large, color: .shu, createdAt: Date(timeIntervalSince1970: 0))
        let meta = DoodleMeta(id: UUID(), from: "自分", sentAt: Date(timeIntervalSince1970: 100), shape: .large, canvasWidth: 300, canvasHeight: 280, texts: [item])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DoodleMeta.self, from: encoder.encode(meta))
        #expect(decoded == meta)
    }

    @Test func VoiceOverの文に文字を含める() {
        let item = TextItem(text: "またね", centerX: 0, centerY: 0, size: .medium, color: .sumi, createdAt: .now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let sentAt = Date.now
        let meta = DoodleMeta(id: UUID(), from: "あおい", sentAt: sentAt, shape: .small, canvasWidth: 100, canvasHeight: 100, texts: [item])
        #expect(meta.accessibilityText(relativeTo: sentAt).hasPrefix("あおい からの絵「またね」、"))
    }
}
