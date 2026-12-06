import CloudKit
import Foundation
import PencilKit

/// iCloud の記録の形（要件 T-3）。一枚は Doodle、メンバーの端末は Device、返事は Reaction（ReactionRecord）。
/// 通報は公開のデータベースの Report（要件 T-19）。知らない値があっても既定の値で読む（要件 T-34）。
enum CloudRecords {
    static let doodleType = DoodleRecord.type
    static let deviceType = "Device"
    static let reactionType = ReactionRecord.type
    static let reportType = "Report"
    private static let devicePrefix = "device."

    /// 一枚の欄は、通知サービス拡張も読むので Shared の DoodleRecord に置いている。
    typealias DoodleField = DoodleRecord.Field

    enum DeviceField {
        static let memberID = "memberID"
        static let displayName = "displayName"
        static let widgetSizes = "widgetSizes"
        static let updatedAt = "updatedAt"
        /// 朝の時刻（0 時からの分）と、端末のタイムゾーン。朝に届く手紙の時刻を、届け先の土地で数える（要件 F-21）。
        static let morningMinutes = "morningMinutes"
        static let timeZone = "timeZone"
        /// 中継の宛先（この端末の App Attest の鍵の ID）と、どちらの中継か（development / production。要件 T-3・T-24）。
        /// APNs のトークンは載せない。受け取る端末が中継に直に登録する（要件 T-31。2026-12-06 に決めた）。
        static let relayKeyID = "relayKeyID"
        static let relayEnvironment = "relayEnvironment"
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
        DoodleRecord.fill(record, with: doodle)
    }

    /// me は自分の iCloud のユーザーの記録の名前。送り主の欄が無い記録を、作った人で見分けるのに使う。
    static func doodle(from record: CKRecord, groupID: UUID, me: String? = nil) -> StoredDoodle? {
        DoodleRecord.doodle(from: record, groupID: groupID, me: me)
    }

    // MARK: Device

    /// 端末ごとに1つ。名前とウィジェットの寸法と、中継の宛先を載せる（要件 T-3・T-30）。
    struct DeviceInfo: Sendable, Equatable {
        var memberID: String
        var name: String
        var widgetSizes: [String: WidgetSizeRecord]
        var updatedAt: Date
        var morningMinutes: Int?
        var timeZone: String?
        var relayKeyID: String? = nil
        var relayEnvironment: String? = nil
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
        record[DeviceField.relayKeyID] = device.relayKeyID
        record[DeviceField.relayEnvironment] = device.relayEnvironment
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
            timeZone: (record[DeviceField.timeZone] as? String).flatMap { TimeZone(identifier: $0) == nil ? nil : $0 },
            relayKeyID: (record[DeviceField.relayKeyID] as? String).flatMap { $0.isEmpty ? nil : $0 },
            relayEnvironment: record[DeviceField.relayEnvironment] as? String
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
