import Foundation

/// 綴り（要件 F-7）。一枚を、1枚につき1つのファイルで残す。
/// ひとり使いの一枚はこの端末の中だけ。ふたりの一枚は、iCloud の共有ゾーンの写し（要件 T-2。CloudSync が書く）。
/// どのグループの一枚かは、添え書きの groupID で分ける。
struct HistoryStore: Sendable {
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

    /// 1枚だけ読む（iCloud に送るときに使う）。
    func load(_ id: UUID) -> StoredDoodle? {
        guard let data = try? Data(contentsOf: url(for: id)) else { return nil }
        return (try? DoodleFile.decoder().decode(DoodleFile.self, from: data))?.doodle
    }

    /// その一枚が綴りにあるか（中身は読まない）。
    func contains(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id).path)
    }

    /// あるグループの一枚を全部消す（解除・抜けたとき。要件 T-18・G-8）。
    func removeAll(groupID: UUID) {
        for doodle in all() where doodle.meta.groupID == groupID {
            try? remove(doodle.id)
        }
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
