import WidgetKit

extension WidgetPlacement {
    /// 一枚を出すウィジェットの kind。アプリが「いま置かれているウィジェット」を聞くときに使う。
    static let doodleWidgetKind = "InklingDoodle"

    /// WidgetKit の大きさから置き場所へ。一枚を出さない大きさは nil。
    init?(family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .small
        case .systemMedium: self = .medium
        case .systemLarge: self = .large
        case .accessoryRectangular: self = .lockScreen
        default: return nil
        }
    }
}
