import CloudKit
import Foundation
import PencilKit

/// iCloud の記録の形（要件 T-3）。一枚は Doodle、メンバーの端末は Device、返事は Reaction（ReactionRecord）。
/// 通報は公開のデータベースの Report（要件 T-19）。知らない値があっても既定の値で読む（要件 T-34）。
enum CloudRecords {
    static let doodleType = "Doodle"
    static let deviceType = "Device"
    static let reactionType = ReactionRecord.type
    static let reportType = "Report"
    private static let devicePrefix = "device."

    enum DoodleField {
        static let fromID = "fromID"
        static let fromName = "fromName"
        static let sentAt = "sentAt"
        static let shape = "shape"
        static let canvasWidth = "canvasWidth"
        static let canvasHeight = "canvasHeight"
        static let texts = "texts"
        static let drawing = "drawing"
        /// 届ける時刻（要件 F-21・T-38）。すぐ送った一枚には無い。
        static let deliverAt = "deliverAt"
    }

    enum DeviceField {
        static let memberID = "memberID"
        static let displayName = "displayName"
        static let widgetSizes = "widgetSizes"
        static let updatedAt = "updatedAt"
        /// 朝の時刻（0 時からの分）と、端末のタイムゾーン。朝に届く手紙の時刻を、届け先の土地で数える（要件 F-21）。
        static let morningMinutes = "morningMinutes"
        static let timeZone = "timeZone"
    }

    /// 通報（要件 F-9・T-19）。集めるのは、その絵の画像と、描いた人と一枚の ID だけ（要件 T-28）。
    enum ReportField {
        static let image = "image"
        static let reportedID = "reportedID"
        static let doodleID = "doodleID"
        static let drawnAt = "drawnAt"
    }

    // MARK: Doodle

    /// 一枚の記録の ID は、投函する前に決めた一枚の ID そのもの（要件 R-5）。
    static func doodleRecordID(_ id: UUID, in zoneID: CKRecordZone.ID) -> CKRecord.ID {
        DoodleRecordID.make(id, in: zoneID)
    }

    static func doodleID(of recordID: CKRecord.ID) -> UUID? {
        UUID(uuidString: recordID.recordName)
    }

    static func fill(_ record: CKRecord, with doodle: StoredDoodle) {
        let meta = doodle.meta
        record[DoodleField.fromID] = meta.fromID
        record[DoodleField.fromName] = meta.from
        record[DoodleField.sentAt] = meta.sentAt
        record[DoodleField.shape] = meta.shape.rawValue
        record[DoodleField.canvasWidth] = meta.canvasWidth
        record[DoodleField.canvasHeight] = meta.canvasHeight
        // 置いた文字は、線のデータとは別の欄に JSON で持つ（要件 T-33）。
        if let data = try? DoodleFile.encoder().encode(meta.texts) {
            record[DoodleField.texts] = String(decoding: data, as: UTF8.self)
        }
        record[DoodleField.drawing] = doodle.drawing.dataRepresentation()
        record[DoodleField.deliverAt] = meta.deliverAt
    }

    /// me は自分の iCloud のユーザーの記録の名前。送り主の欄が無い記録を、作った人で見分けるのに使う。
    static func doodle(from record: CKRecord, groupID: UUID, me: String? = nil) -> StoredDoodle? {
        guard record.recordType == doodleType,
              let id = doodleID(of: record.recordID),
              let data = record[DoodleField.drawing] as? Data,
              let drawing = try? PKDrawing(data: data)
        else { return nil }
        let shape = (record[DoodleField.shape] as? String).flatMap(PaperShape.init(rawValue:)) ?? .small
        let texts: [TextItem] = (record[DoodleField.texts] as? String)
            .flatMap { try? DoodleFile.decoder().decode([Lenient<TextItem>].self, from: Data($0.utf8)) }?
            .compactMap(\.value) ?? []
        let width = record[DoodleField.canvasWidth] as? Double ?? 0
        let height = record[DoodleField.canvasHeight] as? Double ?? 0
        // 送り主の欄が無ければ、記録を作った人にする。自分が作った記録の作った人は
        // CKCurrentUserDefaultName（"__defaultOwner__"）で返るので、自分の名前に置き換える（自分の絵を相手の絵と取り違えないように）。
        let creator = record.creatorUserRecordID?.recordName
        let meta = DoodleMeta(
            id: id,
            // 名前が空で届いた一枚（前の版で名前を消して送った、など）は「相手」と出す。
            from: (record[DoodleField.fromName] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "相手",
            fromID: record[DoodleField.fromID] as? String ?? (creator == CKCurrentUserDefaultName ? me : creator),
            // 並びは、端末の時計ではなく CloudKit が付けた作成日時で決める（要件 T-25）。保存前なら端末の時刻。
            sentAt: record.creationDate ?? record[DoodleField.sentAt] as? Date ?? .now,
            shape: shape,
            canvasWidth: width > 0 ? width : 170,
            canvasHeight: height > 0 ? height : 170,
            texts: texts,
            groupID: groupID,
            deliverAt: record[DoodleField.deliverAt] as? Date
        )
        return StoredDoodle(drawing: drawing, meta: meta)
    }

    // MARK: Device

    /// 端末ごとに1つ。名前とウィジェットの寸法を載せる（要件 T-3・T-30）。トークンは中継を作るときに足す。
    struct DeviceInfo: Sendable, Equatable {
        var memberID: String
        var name: String
        var widgetSizes: [String: WidgetSizeRecord]
        var updatedAt: Date
        var morningMinutes: Int?
        var timeZone: String?
    }

    static func deviceRecordID(_ deviceID: UUID, in zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: devicePrefix + deviceID.uuidString, zoneID: zoneID)
    }

    static func isDevice(_ recordID: CKRecord.ID) -> Bool {
        recordID.recordName.hasPrefix(devicePrefix)
    }

    static func fill(_ record: CKRecord, with device: DeviceInfo) {
        record[DeviceField.memberID] = device.memberID
        record[DeviceField.displayName] = device.name
        if let data = try? JSONEncoder().encode(device.widgetSizes) {
            record[DeviceField.widgetSizes] = String(decoding: data, as: UTF8.self)
        }
        record[DeviceField.updatedAt] = device.updatedAt
        record[DeviceField.morningMinutes] = device.morningMinutes
        record[DeviceField.timeZone] = device.timeZone
    }

    static func member(from record: CKRecord) -> CloudGroup.Member? {
        guard record.recordType == deviceType, let id = record[DeviceField.memberID] as? String, !id.isEmpty else { return nil }
        let sizes = (record[DeviceField.widgetSizes] as? String)
            .flatMap { try? JSONDecoder().decode([String: WidgetSizeRecord].self, from: Data($0.utf8)) } ?? [:]
        let name = (record[DeviceField.displayName] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "相手"
        return CloudGroup.Member(
            id: id,
            name: name,
            widgetSizes: sizes,
            updatedAt: record[DeviceField.updatedAt] as? Date ?? record.modificationDate ?? .distantPast,
            morningMinutes: (record[DeviceField.morningMinutes] as? Int).flatMap { (0..<(24 * 60)).contains($0) ? $0 : nil },
            timeZone: (record[DeviceField.timeZone] as? String).flatMap { TimeZone(identifier: $0) == nil ? nil : $0 }
        )
    }

    // MARK: Report

    /// 通報の記録。画像は呼ぶ側が一時ファイルに書いて渡す（CKAsset はファイルから読む）。
    static func report(of doodle: StoredDoodle, imageFile: URL) -> CKRecord {
        let record = CKRecord(recordType: reportType)
        record[ReportField.image] = CKAsset(fileURL: imageFile)
        record[ReportField.reportedID] = doodle.meta.fromID
        record[ReportField.doodleID] = doodle.id.uuidString
        record[ReportField.drawnAt] = doodle.meta.sentAt
        return record
    }

    // MARK: 記録の控え

    /// 書き換える記録（Device）は、サーバーの版の印（システムの欄）を残しておき、次に書くときに使う。
    static func systemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func record(fromSystemFields data: Data) -> CKRecord? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }
}
