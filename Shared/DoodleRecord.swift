import CloudKit
import Foundation
import PencilKit

/// 一枚の記録（iCloud の Doodle）の欄と読み方（要件 T-3・T-33・T-34）。
/// アプリ（CloudSync）と通知サービス拡張（要件 T-9）の両方が読むので、Shared に置く。
enum DoodleRecord {
    static let type = "Doodle"

    enum Field {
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

    static func fill(_ record: CKRecord, with doodle: StoredDoodle) {
        let meta = doodle.meta
        record[Field.fromID] = meta.fromID
        record[Field.fromName] = meta.from
        record[Field.sentAt] = meta.sentAt
        record[Field.shape] = meta.shape.rawValue
        record[Field.canvasWidth] = meta.canvasWidth
        record[Field.canvasHeight] = meta.canvasHeight
        // 置いた文字は、線のデータとは別の欄に JSON で持つ（要件 T-33）。
        if let data = try? DoodleFile.encoder().encode(meta.texts) {
            record[Field.texts] = String(decoding: data, as: UTF8.self)
        }
        record[Field.drawing] = doodle.drawing.dataRepresentation()
        record[Field.deliverAt] = meta.deliverAt
    }

    /// me は自分の iCloud のユーザーの記録の名前。送り主の欄が無い記録を、作った人で見分けるのに使う。
    static func doodle(from record: CKRecord, groupID: UUID, me: String? = nil) -> StoredDoodle? {
        guard record.recordType == type,
              let id = UUID(uuidString: record.recordID.recordName),
              let data = record[Field.drawing] as? Data,
              let drawing = try? PKDrawing(data: data)
        else { return nil }
        let shape = (record[Field.shape] as? String).flatMap(PaperShape.init(rawValue:)) ?? .small
        let texts: [TextItem] = (record[Field.texts] as? String)
            .flatMap { try? DoodleFile.decoder().decode([Lenient<TextItem>].self, from: Data($0.utf8)) }?
            .compactMap(\.value) ?? []
        let width = record[Field.canvasWidth] as? Double ?? 0
        let height = record[Field.canvasHeight] as? Double ?? 0
        // 送り主の欄が無ければ、記録を作った人にする。自分が作った記録の作った人は
        // CKCurrentUserDefaultName（"__defaultOwner__"）で返るので、自分の名前に置き換える（自分の絵を相手の絵と取り違えないように）。
        let creator = record.creatorUserRecordID?.recordName
        let meta = DoodleMeta(
            id: id,
            // 名前が空で届いた一枚（前の版で名前を消して送った、など）は「相手」と出す。
            from: (record[Field.fromName] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "相手",
            fromID: record[Field.fromID] as? String ?? (creator == CKCurrentUserDefaultName ? me : creator),
            // 並びは、端末の時計ではなく CloudKit が付けた作成日時で決める（要件 T-25）。保存前なら端末の時刻。
            sentAt: record.creationDate ?? record[Field.sentAt] as? Date ?? .now,
            shape: shape,
            canvasWidth: width > 0 ? width : 170,
            canvasHeight: height > 0 ? height : 170,
            texts: texts,
            groupID: groupID,
            deliverAt: record[Field.deliverAt] as? Date
        )
        return StoredDoodle(drawing: drawing, meta: meta)
    }
}
