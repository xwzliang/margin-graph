import SwiftUI
#if os(macOS)
import MarginGraphCore
#endif

struct ReferenceSearchBar<Field: View>: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    @ViewBuilder let field: () -> Field

    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var fieldSize: CGFloat = 13
    // Let the hit area extend beyond the visible Mac border. At large
    // text sizes the field grows with its content instead of clipping.
    private var borderInset: CGFloat {
        let height = max(ReferenceLayout.searchHeight, fieldSize * 1.25 + 6)
        return max(0, (clearSize - height) / 2)
    }
    private let clearSize: CGFloat = 44
    private let background = Color(uiColor: .systemBackground)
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
                #if os(macOS)
                .onExitCommand { text = ""; focus.wrappedValue = false }
                #else
                .onKeyPress(.escape) { text = ""; focus.wrappedValue = false; return .handled }
                #endif
                #if os(iOS)
                .frame(minHeight: clearSize)
                .contentShape(Rectangle())
                .onTapGesture { focus.wrappedValue = true }
                #endif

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
                .hoverHint("Clear search")
            }
        }
        .padding(.leading, 7)
        .padding(.trailing, 3)
        .frame(minHeight: max(ReferenceLayout.searchHeight, clearSize))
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
