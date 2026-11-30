import Foundation
import PencilKit

/// 一枚の添え書き。線のデータ（PKDrawing）とは別のファイルに置く。
struct DoodleMeta: Codable, Sendable, Hashable {
    var id: UUID
    /// 送り主の名前。ひとり使いでは「自分」。
    var from: String
    /// 送り主の iCloud のユーザーの記録の名前。自分の一枚か、相手の一枚かを見分ける（要件 F-3）。
    /// ひとり使いの一枚と、前の形のファイルには無い。
    var fromID: String?
    var sentAt: Date
    var shape: PaperShape
    /// 描いたときの紙の大きさ（ポイント）。ウィジェットの大きさに合わせて縮めるときの元にする。
    var canvasWidth: Double
    var canvasHeight: Double
    /// 紙の上に置いた文字（要件 F-15・T-33）。
    var texts: [TextItem] = []
    /// どのグループの一枚か（要件 G-1）。前の形のファイルには無いので省ける。
    var groupID: UUID?
    /// 届ける時刻（要件 F-21・T-38）。すぐ送った一枚は nil。前の形のファイルには無い。
    var deliverAt: Date?

    var canvasSize: CGSize { CGSize(width: canvasWidth, height: canvasHeight) }

    /// 自分が描いた一枚か。送り主の ID が無い一枚（ひとり使い）は自分の一枚。
    func isMine(me: String?) -> Bool {
        guard let fromID else { return true }
        return fromID == me
    }

    /// 相手に届く時刻。すぐ送った一枚は送った時刻（CloudKit の作成日時。要件 T-25）。
    /// 時刻を決めて送った一枚は、送った人の端末で決めた時刻。
    var arrivesAt: Date { max(deliverAt ?? sentAt, sentAt) }

    /// まだ届けない一枚か（時刻を決めて送り、その時刻より前）。
    func isWaiting(at now: Date) -> Bool {
        guard let deliverAt else { return false }
        return deliverAt > now
    }

    /// この端末で見せてよいか。相手の一枚は、届く時刻になるまで出さない（要件 T-38）。自分の一枚はいつでも見える。
    func isVisible(me: String?, at now: Date) -> Bool {
        isMine(me: me) || !isWaiting(at: now)
    }

    /// 並べる順の時刻。自分の一枚は送った時刻、相手の一枚は届いた時刻。
    func sortDate(me: String?) -> Date {
        isMine(me: me) ? sentAt : arrivesAt
    }

    init(id: UUID, from: String, fromID: String? = nil, sentAt: Date, shape: PaperShape, canvasWidth: Double, canvasHeight: Double, texts: [TextItem] = [], groupID: UUID? = nil, deliverAt: Date? = nil) {
        self.groupID = groupID
        self.deliverAt = deliverAt
        self.id = id
        self.from = from
        self.fromID = fromID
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
        fromID = try container.decodeIfPresent(String.self, forKey: .fromID)
        sentAt = try container.decode(Date.self, forKey: .sentAt)
        shape = try container.decode(PaperShape.self, forKey: .shape)
        canvasWidth = try container.decode(Double.self, forKey: .canvasWidth)
        canvasHeight = try container.decode(Double.self, forKey: .canvasHeight)
        texts = try container.decodeIfPresent([TextItem].self, forKey: .texts) ?? []
        groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
        deliverAt = try container.decodeIfPresent(Date.self, forKey: .deliverAt)
    }

    /// VoiceOver で読む文（要件 F-17・S-4）。時刻は届いた時刻。自分の一枚は「自分の絵」と読む。
    func accessibilityText(relativeTo now: Date, mine: Bool = false) -> String {
        let time = NoteTime.string(for: arrivesAt, relativeTo: now)
        let words = texts.map(\.text).joined(separator: "、")
        return words.isEmpty ? "\(title(mine: mine))、\(time)" : "\(title(mine: mine))「\(words)」、\(time)"
    }

    /// 共有のシートや VoiceOver に出す、一枚の呼び名。
    func title(mine: Bool) -> String {
        mine ? "自分の絵" : "\(from) からの絵"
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
struct WidgetSizeRecord: Codable, Sendable, Hashable {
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
    /// 時刻を決めて送られ、まだ届いていない相手の一枚のうち、いちばん早く届くもの（要件 F-21・T-38）。
    /// ウィジェットは、その時刻になったら（アプリが動いていなくても）こちらに切り替える。
    private static let upcomingFile = "upcoming-doodle.json"
    private static let tokenFile = "widget-push-token.json"
    private static let settingsFile = "settings.json"
    private static let cloudContextFile = "cloud-context.json"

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

    static func saveUpcoming(_ doodle: StoredDoodle?) {
        guard let directory else { return }
        let url = directory.appending(path: upcomingFile)
        if let doodle {
            try? DoodleFile.encoder().encode(DoodleFile(doodle)).write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func loadUpcoming() -> StoredDoodle? {
        let file: DoodleFile? = readJSON(upcomingFile)
        return file?.doodle
    }

    /// ウィジェットが now に出す一枚。まだ届いていなかった一枚の時刻が来ていれば、そちらを出す（要件 T-38）。
    static func doodle(at date: Date) -> StoredDoodle? {
        if let upcoming = loadUpcoming(), !upcoming.meta.isWaiting(at: date) { return upcoming }
        return loadLatest()
    }

    // MARK: ウィジェットの ♡ ボタンの手がかり

    static func saveCloudContext(_ context: CloudContext) {
        writeJSON(context, to: cloudContextFile)
    }

    static func loadCloudContext() -> CloudContext? {
        readJSON(cloudContextFile)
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

    /// この端末のウィジェットが測った寸法。外したウィジェットの記録も残っているので、
    /// いま置かれているものだけを使うときは、アプリが WidgetCenter に聞いて絞る（AppModel）。
    static func widgetSizes() -> [WidgetPlacement: WidgetSizeRecord] {
        var result: [WidgetPlacement: WidgetSizeRecord] = [:]
        for placement in WidgetPlacement.allCases {
            if let record: WidgetSizeRecord = readJSON(sizeFile(placement)) { result[placement] = record }
        }
        return result
    }

    /// ウィジェットが getTimeline のたびに呼ぶ。寸法が変わったときだけ書く。
    /// 置き場所ごとに別のファイルにして、置いてある小・中・大・ロック画面が同時に書いても消し合わないようにする。
    static func recordWidgetSize(_ size: CGSize, for placement: WidgetPlacement) {
        guard size.width > 0, size.height > 0 else { return }
        let record = WidgetSizeRecord(width: size.width, height: size.height)
        if let current: WidgetSizeRecord = readJSON(sizeFile(placement)),
           current.width == record.width, current.height == record.height { return }
        writeJSON(record, to: sizeFile(placement))
    }

    private static func sizeFile(_ placement: WidgetPlacement) -> String {
        "widget-content-size-\(placement.rawValue).json"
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
