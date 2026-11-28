import Foundation

/// 綴り（要件 F-7）。投函した一枚を、1枚につき1つのファイルで残す。
/// 試作（M0）ではこの端末の中だけ。M2 から iCloud の共有ゾーンの写しになる（要件 T-2）。
struct HistoryStore {
    let directory: URL

    /// アプリの Application Support の中の history。
    static var standard: HistoryStore? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        return HistoryStore(directory: base.appending(path: "history", directoryHint: .isDirectory))
    }

    func add(_ doodle: StoredDoodle) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DoodleFile.encoder().encode(DoodleFile(doodle)).write(to: url(for: doodle.id), options: .atomic)
    }

    /// 新しい順。読めないファイルは飛ばす（1枚が壊れていても、ほかの一枚は見られるように）。
    func all() -> [StoredDoodle] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        let decoder = DoodleFile.decoder()
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return (try? decoder.decode(DoodleFile.self, from: data))?.doodle
            }
            .sorted { $0.meta.sentAt > $1.meta.sentAt }
    }

    func remove(_ id: UUID) throws {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    private func url(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }
}
