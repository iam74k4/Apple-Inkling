import Foundation

/// 描きかけ（要件 F-12）。アプリだけが使うので、App Group ではなくアプリの Application Support に置く。
struct Draft: Codable {
    var drawing: Data
    var shape: PaperShape
    var texts: [TextItem]?
}

enum DraftStore {
    private static var url: URL? {
        guard let directory = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ) else { return nil }
        return directory.appending(path: "draft.json")
    }

    static func load() -> Draft? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Draft.self, from: data)
    }

    static func save(_ draft: Draft) {
        guard let url, let data = try? JSONEncoder().encode(draft) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func clear() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
