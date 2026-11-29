import Foundation

/// 1件ずつ読み、読めないものは nil にする（要件 T-34）。アプリとウィジェットの両方で使う。
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
