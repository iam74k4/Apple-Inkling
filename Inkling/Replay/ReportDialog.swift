import SwiftUI

extension View {
    /// 相手の一枚を通報する確かめ（要件 F-9・T-19）。通報だけか、通報して解除する（ブロックを兼ねる）かを選べる。
    /// onFinish には、解除したかどうかを渡す。
    func reportDialog(for doodle: Binding<StoredDoodle?>, onFinish: @escaping (_ left: Bool) -> Void = { _ in }) -> some View {
        modifier(ReportDialog(doodle: doodle, onFinish: onFinish))
    }
}

private struct ReportDialog: ViewModifier {
    @Binding var doodle: StoredDoodle?
    var onFinish: (Bool) -> Void
    @Environment(AppModel.self) private var app
    /// 通報の結果の知らせ。
    @State private var result: String?
    @State private var leftAfterReport = false
    /// 送っている間（画像を iCloud に送るので数秒かかる）。押せなくして、くるくるを出す。
    @State private var sending = false

    func body(content: Content) -> some View {
        content
            .disabled(sending)
            .overlay {
                if sending {
                    ProgressView()
                        .controlSize(.large)
                        .padding(24)
                        .background(.regularMaterial, in: .rect(cornerRadius: 16))
                        .accessibilityLabel("通報しています")
                }
            }
            .confirmationDialog(
                "この絵を通報しますか？",
                isPresented: Binding(get: { doodle != nil }, set: { if !$0 { doodle = nil } }),
                titleVisibility: .visible,
                presenting: doodle
            ) { doodle in
                Button("通報する", role: .destructive) { send(doodle, leave: false) }
                Button("通報して解除する", role: .destructive) { send(doodle, leave: true) }
                Button("やめる", role: .cancel) {}
            } message: { _ in
                // 解除で消えるのは、この相手との絵だけ（要件 T-18）。
                Text("絵が運営に送られます。解除すると、この相手との絵はすべて消えます。")
            }
            // 閉じたあとの処理は、閉じたときに1回だけ動かす（OK を押しても、ここを通る）。
            .alert(
                result ?? "",
                isPresented: Binding(get: { result != nil }, set: { if !$0 { finish() } })
            ) {
                Button("OK") {}
            }
    }

    private func send(_ doodle: StoredDoodle, leave: Bool) {
        // 運営が見る画像は、写真に保存するときと同じ描き方にする（紙の色を敷き、文字も描く）。
        let image = DrawingRenderer.photo(of: doodle.drawing, texts: doodle.meta.texts, canvasSize: doodle.meta.canvasSize, scale: 2)
        guard let data = image.pngData() else {
            result = "通報できませんでした。もう一度試してください。"
            return
        }
        sending = true
        Task {
            defer { sending = false }
            do {
                try await CloudSync.shared.report(doodle, image: data)
            } catch {
                result = "通報できませんでした。\(error.localizedDescription)"
                return
            }
            guard leave, let groupID = doodle.meta.groupID else {
                result = "通報しました。"
                return
            }
            do {
                try await CloudSync.shared.leave(groupID)
                leftAfterReport = true
                await app.reload()
                result = "通報して、解除しました。"
            } catch {
                result = "通報しました。解除はできませんでした。\(error.localizedDescription)"
            }
        }
    }

    private func finish() {
        guard result != nil else { return }
        result = nil
        let left = leftAfterReport
        leftAfterReport = false
        onFinish(left)
    }
}
