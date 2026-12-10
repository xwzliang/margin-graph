import SwiftUI

struct ReferenceSearchBar<Field: View>: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    @ViewBuilder let field: () -> Field

    #if os(iOS)
    private let clearSize: CGFloat = 44
    private let background = Color(uiColor: .secondarySystemBackground)
    private let border = Color(uiColor: .separator)
    #else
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
        .background(background, in: RoundedRectangle(cornerRadius: 5))
        .overlay {
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(focus.wrappedValue ? Color.accentColor : border,
                              lineWidth: focus.wrappedValue ? 2 : 1)
                .allowsHitTesting(false)
        }
    }
}
