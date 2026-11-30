import SwiftUI

/// 時刻を決めて送る（要件 F-21）。いまから1分後から7日後までのあいだで選ぶ。
/// 見出しは出さず、暦と時刻だけを見せる（要件 D-8）。
struct DeliveryTimeSheet: View {
    @State private var date: Date
    /// 相手の端末のタイムゾーン（この端末と違うときだけ）。選んだ時刻が相手の土地で何時かを書き添える。
    let partnerTimeZone: TimeZone?
    var onSend: (Date) -> Void
    @Environment(\.dismiss) private var dismiss

    init(initial: Date, partnerTimeZone: TimeZone? = nil, onSend: @escaping (Date) -> Void) {
        _date = State(initialValue: initial)
        self.partnerTimeZone = partnerTimeZone
        self.onSend = onSend
    }

    /// 選んだ時刻を、相手の土地の時刻で書く（例：「相手の時刻で 明日 7:00」）。
    static func partnerTime(_ date: Date, in zone: TimeZone, now: Date) -> String {
        var calendar = Calendar.current
        calendar.timeZone = zone
        return "相手の時刻で \(NoteTime.upcoming(date, relativeTo: now, calendar: calendar))"
    }

    private static let earliest: TimeInterval = 60
    private static let latest: TimeInterval = 7 * 24 * 60 * 60

    var body: some View {
        let now = Date.now
        NavigationStack {
            DatePicker(
                "届ける時刻",
                selection: $date,
                in: now.addingTimeInterval(Self.earliest)...now.addingTimeInterval(Self.latest),
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .padding(.horizontal)
            .safeAreaInset(edge: .bottom) {
                if let partnerTimeZone {
                    Label(Self.partnerTime(date, in: partnerTimeZone, now: now), systemImage: "globe.asia.australia")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 8)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("やめる", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("送る", systemImage: "paperplane.fill") {
                        // 選んでいる間に時刻が過ぎていたら、1分後にする。
                        onSend(max(date, Date.now.addingTimeInterval(Self.earliest)))
                        dismiss()
                    }
                }
            }
        }
    }
}
