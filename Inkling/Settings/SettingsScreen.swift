import SwiftUI
import WidgetKit

/// 設定。あなたの名前とふたりで使う（要件 G-1）、ロック中は隠す（要件 D-6）、ウィジェットの遅れの一言（要件 F-14）。
struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var hideWhenLocked = SharedStore.settings().hideWhenLocked
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                Section {
                    // 名前の欄だと分かるように、人の記号を付ける（ふたりで使う画面とそろえる）。
                    Label {
                        TextField("あなたの名前", text: $app.displayName)
                            .textContentType(.nickname)
                    } icon: {
                        Image(systemName: "person.fill")
                            .foregroundStyle(Color(uiColor: Palette.note))
                    }
                    .accessibilityLabel("あなたの名前")
                    NavigationLink {
                        PairingScreen.Content()
                    } label: {
                        LabeledContent {
                            Text(pairingSummary)
                        } label: {
                            Label("ふたりで使う", systemImage: "person.2")
                        }
                    }
                }

                Section {
                    Toggle(isOn: $hideWhenLocked) {
                        Label("ロック中は隠す", systemImage: "lock")
                    }
                    .onChange(of: hideWhenLocked) { _, newValue in
                        var settings = SharedStore.settings()
                        settings.hideWhenLocked = newValue
                        SharedStore.saveSettings(settings)
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                } footer: {
                    // ウィジェットの遅れは、ここに一言だけ書く（要件 R-3・F-14）。
                    Text("ウィジェットは少し遅れて変わることがあります。")
                }

                #if DEBUG
                Section("開発用") {
                    NavigationLink("試作の道具") {
                        PrototypeToolsScreen()
                    }
                }
                #endif
            }
            .onDisappear { app.pushProfile() }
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

private extension SettingsScreen {
    var pairingSummary: String {
        guard let couple = app.couple else { return "" }
        if couple.isPaired { return couple.partner(me: app.me)?.name ?? "" }
        return "待っています"
    }
}
