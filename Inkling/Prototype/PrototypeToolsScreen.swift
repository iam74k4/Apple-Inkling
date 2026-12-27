#if DEBUG
import SwiftUI
import UIKit
import WidgetKit

/// 試作の道具（開発用のビルドだけに入る）。ウィジェットのプッシュのトークンを見て、Mac から送るときに写す。
struct PrototypeToolsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var fetching = false
    @State private var token = SharedStore.loadWidgetToken()
    @State private var copied = false
    @State private var sizes = SharedStore.widgetSizes()

    var body: some View {
        List {
            Section {
                LabeledContent("状態", value: statusText)
                LabeledContent("自分の ID", value: app.me.map { String($0.prefix(12)) + "…" } ?? "まだ")
                ForEach(app.groups) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.zoneName)
                            .font(.caption.monospaced())
                        Text("\(group.isOwner ? "作った" : "招かれた")・\(group.isPaired ? "つながっている" : "相手を待っている")・メンバー \(group.members.map(\.name).joined(separator: "、"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
                Button(fetching ? "取りに行っています…" : "いますぐ iCloud から取る", systemImage: "icloud.and.arrow.down") {
                    fetching = true
                    Task {
                        await CloudSync.shared.refresh()
                        await app.reload()
                        fetching = false
                    }
                }
                .disabled(fetching)
            } header: {
                Text("iCloud")
            } footer: {
                Text("シミュレータでは iCloud の知らせが届かないことがあります。届かないときは、ここから取りに行きます。")
            }

            Section {
                if let token {
                    Text(token.token)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    LabeledContent("置かれた大きさ", value: token.families.joined(separator: "、"))
                    LabeledContent("受け取った日時", value: token.updatedAt.formatted(date: .abbreviated, time: .standard))
                    Button(copied ? "コピーしました" : "トークンをコピー", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = token.token
                        copied = true
                    }
                } else {
                    Text("まだありません。ホーム画面にウィジェットを置くと、iOS がトークンを渡します。")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("ウィジェットのプッシュのトークン")
            } footer: {
                Text("Mac で scripts/send-widget-push.swift に渡します。手順は docs/prototype.md にあります。")
            }

            Section("ウィジェットの絵の枠（測った寸法）") {
                if sizes.isEmpty {
                    Text("まだありません。ホーム画面にウィジェットを置くと記録されます。")
                        .foregroundStyle(.secondary)
                }
                ForEach(WidgetPlacement.allCases) { placement in
                    if let size = sizes[placement] {
                        LabeledContent(
                            placement.label + (app.placedWidgets?.contains(placement) == false ? "（外した）" : ""),
                            value: "\(Int(size.width)) × \(Int(size.height))"
                        )
                    }
                }
            }

            Section("ウィジェット") {
                Button("ウィジェットを描き直させる", systemImage: "arrow.clockwise") {
                    WidgetCenter.shared.reloadAllTimelines()
                }
                Button("読み直す", systemImage: "arrow.down.doc") {
                    token = SharedStore.loadWidgetToken()
                    sizes = SharedStore.widgetSizes()
                    copied = false
                }
            }
        }
        .navigationTitle("試作の道具")
        .navigationBarTitleDisplayMode(.inline)
    }
}
private extension PrototypeToolsScreen {
    var statusText: String {
        switch app.status {
        case .checking: "確かめています"
        case .available: "使える"
        case .noAccount: "サインインしていない"
        case .restricted: "制限されている"
        case .unavailable: "使えない"
        }
    }
}
#endif
