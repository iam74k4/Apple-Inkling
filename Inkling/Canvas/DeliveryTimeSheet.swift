import SwiftUI

/// 時刻を決めて送る（要件 F-21）。いまから1分後から7日後までのあいだで選ぶ。
/// 見出しは出さず、暦と時刻だけを見せる（要件 D-8）。
struct DeliveryTimeSheet: View {
    @State private var date: Date
    var onSend: (Date) -> Void
    @Environment(\.dismiss) private var dismiss

    init(initial: Date, onSend: @escaping (Date) -> Void) {
        _date = State(initialValue: initial)
        self.onSend = onSend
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
