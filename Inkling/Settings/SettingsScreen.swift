import SwiftUI
import WidgetKit

/// 設定。ロック中は隠す（要件 D-6）と、ウィジェットがすぐ変わらないときの説明（要件 F-14）。
struct SettingsScreen: View {
    @State private var hideWhenLocked = SharedStore.settings().hideWhenLocked
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("ロック中は隠す", isOn: $hideWhenLocked)
                        .onChange(of: hideWhenLocked) { _, newValue in
                            var settings = SharedStore.settings()
                            settings.hideWhenLocked = newValue
                            SharedStore.saveSettings(settings)
                            WidgetCenter.shared.reloadAllTimelines()
                        }
                } header: {
                    Text("ウィジェット")
                } footer: {
                    Text("オンにすると、ロック画面と StandBy のウィジェットは、ロックを解除するまで絵を隠します。")
                }

                Section("ウィジェットがすぐ変わらないとき") {
                    Text("一枚はすぐに届きます。ただ、ウィジェットを描き直す回数は iOS が決めているので、ウィジェットだけ少し遅れることがあります。アプリを開くと、すぐ描き直されます。")
                        .font(.callout)
                }

                #if DEBUG
                Section("開発用") {
                    NavigationLink("試作の道具") {
                        PrototypeToolsScreen()
                    }
                }
                #endif
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}
