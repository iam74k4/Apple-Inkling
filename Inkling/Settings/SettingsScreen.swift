import SwiftUI
import WidgetKit

/// 設定。あなたの名前とふたりで使う（要件 G-1）、朝の時刻（要件 F-21）、通知（要件 F-4）、ロック中は隠す（要件 D-6）、
/// ウィジェットの遅れの一言（要件 F-14）、自分の絵をまとめて消す・問い合わせ（要件 F-9）。
struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var hideWhenLocked = SharedStore.settings().hideWhenLocked
    @State private var confirmingDeleteAll = false
    /// iOS の設定で通知が許されているか。許されていなければ、設定への道を出す。
    @State private var notificationsAllowed = true
    /// まとめて消している間。押せなくして、くるくるを出す。
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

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
                    // 相手が「朝に届ける」と選んだ絵は、この時刻に届く（要件 F-21）。ふたりのときだけ出す。
                    if app.couple?.isPaired == true {
                        DatePicker(selection: morning, displayedComponents: .hourAndMinute) {
                            Label("朝の時刻", systemImage: "sunrise")
                        }
                    }
                }

                // 届いたら知らせる（要件 F-4）。中継につながるビルドで、ふたりのときだけ出す。
                if app.couple?.isPaired == true, RelayConfig.baseURL != nil {
                    Section {
                        Toggle(isOn: $app.notificationsOn) {
                            Label("通知", systemImage: "bell")
                        }
                        // iOS の設定で通知を切っているときだけ、理由と行き先を出す（要件 D-8）。
                        if app.notificationsOn, !notificationsAllowed {
                            Button("設定で通知を許可", systemImage: "gear") {
                                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                    }
                    // iOS の設定で許可して戻ってきたら、読み直してボタンを消す。
                    .task(id: scenePhase) { notificationsAllowed = await NotificationPermission.isAllowed() }
                }

                Section {
                    // ウィジェットの置き方は、描く画面の案内が消えた後も、ここからいつでも見られる（要件 F-22）。
                    NavigationLink {
                        GuideContent(step: .widget)
                    } label: {
                        Label("ウィジェットの置き方", systemImage: GuideStep.widget.symbol)
                    }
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

                Section {
                    Button("自分の絵をまとめて消す", systemImage: "trash", role: .destructive) {
                        confirmingDeleteAll = true
                    }
                    Link(destination: SupportLinks.support) {
                        Label("問い合わせ", systemImage: "envelope")
                    }
                }

                #if DEBUG
                Section("開発用") {
                    NavigationLink("試作の道具") {
                        PrototypeToolsScreen()
                    }
                }
                #endif
            }
            .disabled(deleting)
            .overlay {
                if deleting {
                    ProgressView()
                        .controlSize(.large)
                        .accessibilityLabel("消しています")
                }
            }
            .onDisappear { app.pushProfile() }
            .confirmationDialog("自分の絵をすべて消しますか？", isPresented: $confirmingDeleteAll, titleVisibility: .visible) {
                Button("すべて消す", role: .destructive) {
                    deleting = true
                    Task {
                        await CloudSync.shared.deleteAllMine()
                        await app.reload()
                        deleting = false
                        UIAccessibility.post(notification: .announcement, argument: "消しました")
                    }
                }
                Button("やめる", role: .cancel) {}
            } message: {
                // ふたりの絵は相手の画面からも消えるので、そのときだけ一言添える。
                Text(app.couple?.isPaired == true ? "相手の画面からも消えます。元に戻せません。" : "元に戻せません。")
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

private extension SettingsScreen {
    /// 朝の時刻を、今日のその時刻の Date として出し入れする。
    var morning: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: app.morningMinutes / 60, minute: app.morningMinutes % 60, second: 0, of: .now) ?? .now
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            app.morningMinutes = (parts.hour ?? 7) * 60 + (parts.minute ?? 0)
        }
    }

    var pairingSummary: String {
        guard let couple = app.couple else { return "" }
        if couple.isPaired { return couple.partner(me: app.me)?.name ?? "" }
        return "待っています"
    }
}
