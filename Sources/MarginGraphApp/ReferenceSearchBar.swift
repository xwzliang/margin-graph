import SwiftUI

struct ReferenceSearchBar<Field: View>: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    var compactBorder = false
    @ViewBuilder let field: () -> Field

    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var fieldSize: CGFloat = 13
    private var borderInset: CGFloat { compactBorder ? max(0, (clearSize - fieldSize * 1.25 - 6) / 2) : 0 }
    private let clearSize: CGFloat = 44
    private var background: Color { Color(uiColor: compactBorder ? .systemBackground : .secondarySystemBackground) }
    private let border = Color(uiColor: .separator)
    #else
    private let borderInset: CGFloat = 0
    private let clearSize: CGFloat = 20
    private let background = Color(nsColor: .textBackgroundColor)
    private let border = Color(nsColor: .separatorColor)
    #endif

    var body: some View {
        HStack(spacing: 4) {
            field()
                .textFieldStyle(.plain)
                .focused(focus)

            if !text.isEmpty {
                Button {
                    text = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: clearSize, height: clearSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .help("Clear search")
            }
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(minHeight: max(22, clearSize))
        .background {
            RoundedRectangle(cornerRadius: 5).fill(background).padding(.vertical, borderInset)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(focus.wrappedValue ? Color.accentColor : border,
                              lineWidth: focus.wrappedValue ? 2 : 1)
                .padding(.vertical, borderInset)
                .allowsHitTesting(false)
        }
    }
}
