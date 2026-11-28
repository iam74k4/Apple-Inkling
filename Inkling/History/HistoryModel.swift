import Observation
import UIKit
import WidgetKit

/// 綴りの状態（要件 F-7・F-8）。描く画面の上に並べる一枚と、その小さな絵を持つ。
@MainActor
@Observable
final class HistoryModel {
    private(set) var items: [StoredDoodle] = []
    /// いまウィジェットに出ている一枚。
    private(set) var latestID: UUID?
    private(set) var lastError: String?
    @ObservationIgnored private let store: HistoryStore?
    /// 小さな絵の作り置き。並べ直すたびに作り直さないように、一枚と明暗ごとに覚えておく。
    @ObservationIgnored private var thumbnails: [String: UIImage] = [:]

    init(store: HistoryStore? = .standard) {
        self.store = store
        reload()
    }

    func reload() {
        items = store?.all() ?? []
        latestID = SharedStore.loadLatest()?.id
    }

    func add(_ doodle: StoredDoodle) {
        do {
            try store?.add(doodle)
        } catch {
            lastError = "綴りに残せませんでした。"
        }
        items.insert(doodle, at: 0)
        latestID = doodle.id
    }

    /// 取り消し（要件 F-8）。綴りから消し、ウィジェットに出ていた一枚なら、ひとつ前の一枚に戻す。
    func remove(_ doodle: StoredDoodle) {
        do {
            try store?.remove(doodle.id)
        } catch {
            lastError = "取り消せませんでした。もう一度試してください。"
            return
        }
        items.removeAll { $0.id == doodle.id }
        thumbnails = thumbnails.filter { !$0.key.hasPrefix(doodle.id.uuidString) }
        if latestID == doodle.id {
            if let previous = items.first, (try? SharedStore.saveLatest(previous)) != nil {
                latestID = previous.id
            } else {
                SharedStore.clearLatest()
                latestID = nil
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func clearError() {
        lastError = nil
    }

    /// 綴りに並べる小さな絵。高さ height に収め、紙の色は並べる側で敷く。
    func thumbnail(for doodle: StoredDoodle, height: CGFloat, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(doodle.id.uuidString)-\(dark)-\(Int(height))"
        if let cached = thumbnails[key] { return cached }
        let size = doodle.meta.canvasSize
        let target = CGSize(width: height * size.width / max(size.height, 1), height: height)
        let image = DrawingRenderer.image(
            of: doodle.drawing,
            texts: doodle.meta.texts,
            canvasSize: size,
            fitting: target,
            displayScale: scale,
            style: dark ? .dark : .light
        )
        thumbnails[key] = image
        return image
    }
}
