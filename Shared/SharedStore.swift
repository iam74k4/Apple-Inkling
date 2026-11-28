import Foundation
import PencilKit

/// 一枚の添え書き。線のデータ（PKDrawing）とは別のファイルに置く。
struct DoodleMeta: Codable, Sendable, Hashable {
    var id: UUID
    /// 送り主の名前。試作では「自分」。
    var from: String
    var sentAt: Date
    var shape: PaperShape
    /// 描いたときの紙の大きさ（ポイント）。ウィジェットの大きさに合わせて縮めるときの元にする。
    var canvasWidth: Double
    var canvasHeight: Double

    var canvasSize: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }
}

struct StoredDoodle: Identifiable, Sendable {
    var drawing: PKDrawing
    var meta: DoodleMeta

    var id: UUID { meta.id }
}

/// ウィジェットのプッシュのトークン（試し打ち M1 で Mac から送るときに使う）。
struct WidgetTokenRecord: Codable, Sendable {
    var token: String
    var families: [String]
    var updatedAt: Date
}

/// ウィジェットが測った、置かれた大きさごとの実際の寸法（要件 D-2・T-30）。機種によって縦横の比が違う。
struct WidgetSizeRecord: Codable, Sendable {
    var width: Double
    var height: Double

    var aspectRatio: CGFloat { height > 0 ? width / height : 1 }
}

/// アプリとウィジェットの両方が読む設定。
struct SharedSettings: Codable, Sendable {
    /// ロック画面と StandBy で、ロック中は絵を隠す（要件 D-6）。既定はオフ。
    var hideWhenLocked = false
}

/// アプリとウィジェットが App Group の共有の領域で受け渡すもの。
/// 拡張とウィジェットはデータベースを開かず、ここの小さなファイルだけを読み書きする（要件 T-26）。
/// 試作（M0）では最新の1枚だけを置く。iCloud の共有は M2 で足す（要件 T-2）。
enum SharedStore {
    private static let drawingFile = "latest.drawing"
    private static let metaFile = "latest.json"
    private static let tokenFile = "widget-push-token.json"
    private static let sizesFile = "widget-sizes.json"
    private static let settingsFile = "settings.json"

    /// App Group の ID。Info.plist の InklingAppGroup（Config/Base.xcconfig の APP_GROUP_ID）から読む。
    static var groupID: String? {
        Bundle.main.object(forInfoDictionaryKey: "InklingAppGroup") as? String
    }

    static var directory: URL? {
        guard let groupID else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
    }

    static func saveLatest(_ doodle: StoredDoodle) throws {
        guard let directory else { throw StoreError.noContainer }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try doodle.drawing.dataRepresentation()
            .write(to: directory.appending(path: drawingFile), options: .atomic)
        try encoder.encode(doodle.meta)
            .write(to: directory.appending(path: metaFile), options: .atomic)
    }

    static func loadLatest() -> StoredDoodle? {
        guard let directory,
              let drawingData = try? Data(contentsOf: directory.appending(path: drawingFile)),
              let metaData = try? Data(contentsOf: directory.appending(path: metaFile)),
              let drawing = try? PKDrawing(data: drawingData)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let meta = try? decoder.decode(DoodleMeta.self, from: metaData) else { return nil }
        return StoredDoodle(drawing: drawing, meta: meta)
    }

    static func saveWidgetToken(_ record: WidgetTokenRecord) {
        guard let directory else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(record).write(to: directory.appending(path: tokenFile), options: .atomic)
    }

    static func loadWidgetToken() -> WidgetTokenRecord? {
        guard let directory,
              let data = try? Data(contentsOf: directory.appending(path: tokenFile))
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetTokenRecord.self, from: data)
    }

    // MARK: ウィジェットの寸法

    static func widgetSizes() -> [PaperShape: WidgetSizeRecord] {
        guard let raw: [String: WidgetSizeRecord] = readJSON(sizesFile) else { return [:] }
        var result: [PaperShape: WidgetSizeRecord] = [:]
        for (key, value) in raw {
            if let shape = PaperShape(rawValue: key) { result[shape] = value }
        }
        return result
    }

    /// ウィジェットが getTimeline のたびに呼ぶ。寸法が変わったときだけ書く。
    static func recordWidgetSize(_ size: CGSize, for shape: PaperShape) {
        guard size.width > 0, size.height > 0 else { return }
        var raw: [String: WidgetSizeRecord] = readJSON(sizesFile) ?? [:]
        let record = WidgetSizeRecord(width: size.width, height: size.height)
        if let current = raw[shape.rawValue], current.width == record.width, current.height == record.height { return }
        raw[shape.rawValue] = record
        writeJSON(raw, to: sizesFile)
    }

    // MARK: 設定

    static func settings() -> SharedSettings {
        readJSON(settingsFile) ?? SharedSettings()
    }

    static func saveSettings(_ settings: SharedSettings) {
        writeJSON(settings, to: settingsFile)
    }

    // MARK: 読み書き

    private static func readJSON<T: Decodable>(_ name: String) -> T? {
        guard let directory, let data = try? Data(contentsOf: directory.appending(path: name)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private static func writeJSON<T: Encodable>(_ value: T, to name: String) {
        guard let directory else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(value).write(to: directory.appending(path: name), options: .atomic)
    }

    enum StoreError: Error {
        case noContainer
    }
}
