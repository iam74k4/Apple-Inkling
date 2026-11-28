import SwiftUI
import UIKit
import WidgetKit

/// 試作の道具（M0・M1 のあいだだけ）。ウィジェットのプッシュのトークンを見て、Mac から送るときに写す。
struct PrototypeToolsScreen: View {
    @State private var token = SharedStore.loadWidgetToken()
    @State private var copied = false
    @State private var hideWhenLocked = SharedStore.settings().hideWhenLocked
    @State private var sizes = SharedStore.widgetSizes()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let token {
                        Text(token.token)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                        LabeledContent("置かれた大きさ", value: token.families.joined(separator: "、"))
                        LabeledContent("受け取った日時", value: token.updatedAt.formatted(date: .abbreviated, time: .standard))
                        Button(copied ? "写しました" : "トークンを写す", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = token.token
                            copied = true
                        }
                    } else {
                        Text("まだありません。ホーム画面にウィジェットを置くと、iOS がトークンを渡します（実機のみ）。")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("ウィジェットのプッシュのトークン")
                } footer: {
                    Text("Mac で scripts/send-widget-push.swift に渡します。手順は README にあります。")
                }

                Section {
                    Toggle("ロック中は隠す", isOn: $hideWhenLocked)
                        .onChange(of: hideWhenLocked) { _, newValue in
                            var settings = SharedStore.settings()
                            settings.hideWhenLocked = newValue
                            SharedStore.saveSettings(settings)
                            WidgetCenter.shared.reloadAllTimelines()
                        }
                } footer: {
                    Text("オンにすると、ロック画面と StandBy のウィジェットは、ロックを解除するまで絵を隠します。")
                }

                Section("ウィジェットが測った寸法") {
                    if sizes.isEmpty {
                        Text("まだありません。ホーム画面にウィジェットを置くと記録されます。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(PaperShape.allCases) { shape in
                        if let size = sizes[shape] {
                            LabeledContent(shape.label, value: "\(Int(size.width)) × \(Int(size.height))")
                        }
                    }
                }

                Section("ウィジェット") {
                    Button("ウィジェットを描き直させる", systemImage: "arrow.clockwise") {
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                    Button("トークンを読み直す", systemImage: "arrow.down.doc") {
                        token = SharedStore.loadWidgetToken()
                        copied = false
                    }
                }
            }
            .navigationTitle("試作の道具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}
