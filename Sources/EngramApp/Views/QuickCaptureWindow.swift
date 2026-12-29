import SwiftUI
import EngramCore

struct QuickCaptureWindowView: View {
    let theme: EngramTheme
    let onSave: (_ body: String) -> Void
    let onCancel: () -> Void

    @State private var bodyText: String = ""
    @FocusState private var isEditorFocused: Bool

    init(
        theme: EngramTheme,
        onSave: @escaping (_ body: String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.theme = theme
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var canSave: Bool {
        !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $bodyText)
                .scrollContentBackground(.hidden)
                .font(.system(size: 14))
                .foregroundStyle(theme.textColor)
                .focused($isEditorFocused)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Note")

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Spacer()

                Button {
                    cancel()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.dimTextColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel")

                Button {
                    save()
                } label: {
                    HStack(spacing: 5) {
                        Text("Save")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("⌘↩")
                            .font(.system(size: 11))
                            .foregroundStyle(canSave ? theme.dimTextColor : theme.dimTextColor.opacity(0.4))
                    }
                    .foregroundStyle(canSave ? theme.textColor : theme.dimTextColor.opacity(0.45))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(canSave ? theme.selectionBgColor : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Save")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(theme.listBgColor)
        }
        .frame(width: 460, height: 240)
        .background(theme.editorBgColor)
        .onAppear {
            isEditorFocused = true
        }
        .task {
            isEditorFocused = true
        }
        .onKeyPress(.escape) {
            cancel()
            return .handled
        }
    }

    private func save() {
        guard canSave else { return }
        let captured = bodyText
        bodyText = ""
        onSave(captured)
    }

    private func cancel() {
        bodyText = ""
        onCancel()
    }
}
