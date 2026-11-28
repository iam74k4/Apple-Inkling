import SwiftUI

/// 紙の上に置いた文字の層。PKCanvasView の上に重ね、文字の上だけ指を受け取る（ほかの場所は線を引ける）。
struct TextLayer: View {
    @Bindable var model: CanvasModel
    let paperSize: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .allowsHitTesting(false)
            ForEach(model.texts) { item in
                PlacedText(item: item, paperSize: paperSize, model: model)
            }
        }
        .frame(width: paperSize.width, height: paperSize.height)
    }
}

private struct PlacedText: View {
    let item: TextItem
    let paperSize: CGSize
    let model: CanvasModel
    @State private var dragStart: CGPoint?

    var body: some View {
        let frame = DrawingRenderer.textFrame(item, canvasSize: paperSize)
        Text(item.text)
            .font(.custom(TextFont.name, fixedSize: item.size.points))
            .foregroundStyle(Color(uiColor: item.color.swatchColor))
            .multilineTextAlignment(.center)
            // 折り返しは描き出し（DrawingRenderer.textFrame）と同じ幅で行う。
            .frame(width: frame.width + 2)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
            .position(x: frame.midX, y: frame.midY)
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        if dragStart == nil { model.beginMoving() }
                        let start = dragStart ?? item.center
                        dragStart = start
                        model.move(item.id, to: CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height), within: paperSize)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        model.finishMoving()
                    }
            )
            .onTapGesture {
                model.beginEditing(item)
            }
            .accessibilityLabel("置いた文字：\(item.text)")
            .accessibilityHint("押すと直せます。指で動かせます。")
            .accessibilityAddTraits(.isButton)
    }
}

/// 文字を打つシート。大きさと色を選び、「置く」で紙に置く。直すときは「消す」もある。
/// 打っている文字はシートが自分で持つ（モデルの editingText を直に結ぶと、閉じるときに nil になって落ちるため）。
struct TextEditorSheet: View {
    let model: CanvasModel
    @State private var item: TextItem
    @State private var handled = false
    @FocusState private var focused: Bool
    private let isEditingExisting: Bool

    init(model: CanvasModel, item: TextItem) {
        self.model = model
        _item = State(initialValue: item)
        isEditingExisting = model.texts.contains { $0.id == item.id }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                // 紙に置いたときと同じ書体・大きさ・色で見せる（シートで紙が隠れても、置く前に分かるように）。
                Text(item.text.isEmpty ? "ここに文字が出ます" : item.text)
                    .font(.custom(TextFont.name, fixedSize: min(item.size.points, 36)))
                    .foregroundStyle(item.text.isEmpty ? Color(uiColor: Palette.note) : Color(uiColor: item.color.swatchColor))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .padding(.horizontal, 12)
                    .background(Color(uiColor: Palette.paper), in: .rect(cornerRadius: 14))
                    .accessibilityHidden(true)

                HStack(alignment: .firstTextBaseline) {
                    TextField("文字を打つ", text: $item.text, axis: .vertical)
                        .lineLimit(1...3)
                        .focused($focused)
                    // 字数の上限は、変換中の日本語を切らないように、打っている間は数を見せるだけにする。置くときに切る。
                    Text("\(item.text.count)/\(TextItem.maxLength)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(item.text.count > TextItem.maxLength ? Color.red : Color.secondary)
                        .accessibilityLabel("\(item.text.count)字。\(TextItem.maxLength)字まで")
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))

                HStack(spacing: 12) {
                    Picker("大きさ", selection: $item.size) {
                        ForEach(TextSize.allCases) { size in
                            Text(size.label).tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 150)

                    HStack(spacing: 4) {
                        ForEach(InkColor.allCases) { ink in
                            let selected = item.color == ink
                            Button {
                                item.color = ink
                            } label: {
                                Circle()
                                    .fill(Color(uiColor: ink.swatchColor))
                                    .frame(width: 24, height: 24)
                                    .padding(3)
                                    .overlay { Circle().strokeBorder(.primary.opacity(selected ? 0.85 : 0), lineWidth: 2) }
                                    .frame(width: 36, height: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("色：\(ink.name)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .onChange(of: item) { _, newValue in
                // 打っている途中の文字も描きかけに残す（要件 F-12）。
                model.editingDraft = newValue
            }
            .navigationTitle(isEditingExisting ? "文字を直す" : "文字を置く")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isEditingExisting {
                        Button("消す", systemImage: "trash", role: .destructive) {
                            handled = true
                            model.deleteText(item.id)
                        }
                    } else {
                        Button("やめる", systemImage: "xmark") {
                            handled = true
                            model.cancelEditing()
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditingExisting ? "直す" : "置く", systemImage: "checkmark") {
                        handled = true
                        model.commitText(item)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color("AccentColor"))
                }
            }
            .onAppear { focused = true }
            // 下に引いて閉じたときも、打った文字は置く。
            .onDisappear {
                if !handled { model.commitText(item) }
            }
        }
    }
}
