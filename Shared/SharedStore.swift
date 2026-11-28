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
    /// 紙の上に置いた文字（要件 F-15・T-33）。
    var texts: [TextItem] = []
    /// どのグループの一枚か（要件 G-1）。前の形のファイルには無いので省ける。
    var groupID: UUID?

    var canvasSize: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }

    init(id: UUID, from: String, sentAt: Date, shape: PaperShape, canvasWidth: Double, canvasHeight: Double, texts: [TextItem] = [], groupID: UUID? = nil) {
        self.groupID = groupID
        self.id = id
        self.from = from
        self.sentAt = sentAt
        self.shape = shape
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.texts = texts
    }

    /// 文字の欄が無い前の形のファイルも読めるようにする。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        from = try container.decode(String.self, forKey: .from)
        sentAt = try container.decode(Date.self, forKey: .sentAt)
        shape = try container.decode(PaperShape.self, forKey: .shape)
        canvasWidth = try container.decode(Double.self, forKey: .canvasWidth)
        canvasHeight = try container.decode(Double.self, forKey: .canvasHeight)
        texts = try container.decodeIfPresent([TextItem].self, forKey: .texts) ?? []
        groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
    }

    /// VoiceOver で読む文（要件 F-17・S-4）。
    func accessibilityText(relativeTo now: Date) -> String {
        let time = NoteTime.string(for: sentAt, relativeTo: now)
        let words = texts.map(\.text).joined(separator: "、")
        return words.isEmpty ? "\(from) からの落書き、\(time)" : "\(from) からの落書き「\(words)」、\(time)"
    }
}

struct StoredDoodle: Identifiable, Sendable {
    var drawing: PKDrawing
    var meta: DoodleMeta

    var id: UUID { meta.id }
}

/// 一枚を1つのファイルに書くときの形。線のデータと添え書きを一緒に書く（片方だけ新しくなるのを防ぐ）。
struct DoodleFile: Codable {
    var meta: DoodleMeta
    var drawing: Data

    init(_ doodle: StoredDoodle) {
        meta = doodle.meta
        drawing = doodle.drawing.dataRepresentation()
    }

    var doodle: StoredDoodle? {
        guard let drawing = try? PKDrawing(data: drawing) else { return nil }
        return StoredDoodle(drawing: drawing, meta: meta)
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// ウィジェットのプッシュのトークン（試し打ち M1 で Mac から送るときに使う）。
struct WidgetTokenRecord: Codable, Sendable {
    var token: String
    var families: [String]
    var updatedAt: Date
}

/// ウィジェットが測った、置かれた大きさごとの「絵が入る枠」の寸法（要件 D-2・T-30）。
/// ウィジェットの外寸ではなく、余白と添え書きを除いた枠（WidgetLayout.contentSize）。機種によって縦横の比が違う。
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
    /// 最新の一枚。線のデータと添え書きを1つのファイルにまとめる（書いている途中にウィジェットが読んでも、
    /// 新しい線と古い添え書きを組み合わせないように）。
    private static let latestFile = "latest-doodle.json"
    private static let tokenFile = "widget-push-token.json"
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
        try DoodleFile.encoder().encode(DoodleFile(doodle)).write(to: directory.appending(path: latestFile), options: .atomic)
    }

    static func loadLatest() -> StoredDoodle? {
        let file: DoodleFile? = readJSON(latestFile)
        return file?.doodle
    }

    /// ウィジェットの一枚を消す（最後の一枚を取り消したとき）。
    static func clearLatest() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: latestFile))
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
        var result: [PaperShape: WidgetSizeRecord] = [:]
        for shape in PaperShape.allCases {
            if let record: WidgetSizeRecord = readJSON(sizeFile(shape)) { result[shape] = record }
        }
        return result
    }

    /// ウィジェットが getTimeline のたびに呼ぶ。寸法が変わったときだけ書く。
    /// 大きさごとに別のファイルにして、置いてある小・中・大が同時に書いても消し合わないようにする。
    static func recordWidgetSize(_ size: CGSize, for shape: PaperShape) {
        guard size.width > 0, size.height > 0 else { return }
        let record = WidgetSizeRecord(width: size.width, height: size.height)
        if let current: WidgetSizeRecord = readJSON(sizeFile(shape)),
           current.width == record.width, current.height == record.height { return }
        writeJSON(record, to: sizeFile(shape))
    }

    private static func sizeFile(_ shape: PaperShape) -> String {
        "widget-content-size-\(shape.rawValue).json"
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
