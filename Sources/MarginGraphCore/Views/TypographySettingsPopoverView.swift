import SwiftUI

public struct TypographySettingsPopoverView: View {
    public var documentMD5: String
    public var onApply: (TypographyOptions) -> Void

    @State private var options: TypographyOptions
    @State private var isApplying: Bool = false

    public init(documentMD5: String, onApply: @escaping (TypographyOptions) -> Void) {
        self.documentMD5 = documentMD5
        self.onApply = onApply
        _options = State(initialValue: TypographyPreferences.shared.options(forDocumentMD5: documentMD5))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TypographyHeader {
                options = .default
                TypographyPreferences.shared.resetOptions(forDocumentMD5: documentMD5)
                triggerApply(.default)
            }

            Divider()

            TypographyControls(options: $options, triggerApply: triggerApply)

            // Status Note
            HStack {
                Text("Reflowable eBook Format")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                Spacer()
                if isApplying {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 280)
    }

    private func triggerApply(_ newOptions: TypographyOptions) {
        isApplying = true
        onApply(newOptions)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            isApplying = false
        }
    }
}

struct TypographyHeader: View {
    let reset: () -> Void

    var body: some View {
        HStack {
            Label("Reading Appearance", systemImage: "textformat.size")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Button(action: reset) {
                Text("Reset")
                    #if os(iOS)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    #endif
            }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.accentColor)
        }
    }
}

struct TypographyControls: View {
    @Binding var options: TypographyOptions
    let triggerApply: (TypographyOptions) -> Void

    #if os(iOS)
    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = 12
    @State private var choosingFont = false
    private var labelFont: Font { .system(size: labelSize, weight: .medium) }
    private var valueFont: Font { .system(size: labelSize, weight: .semibold, design: .monospaced) }
    private let buttonSize = CGSize(width: 30, height: 30)
    #else
    private let labelFont = Font.system(size: 11, weight: .medium)
    private let valueFont = Font.system(size: 11, weight: .semibold, design: .monospaced)
    private let buttonSize = CGSize(width: 28, height: 22)
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 1. Font Size Control
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Font Size")
                        .font(labelFont)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(options.fontSize.rounded())) pt")
                        .font(valueFont)
                        .foregroundStyle(.primary)
                }

                HStack(spacing: 8) {
                    Button {
                        adjustFontSize(by: -1)
                    } label: {
                        Image(systemName: "textformat.size.smaller")
                            .font(.system(size: 12))
                            .frame(width: buttonSize.width, height: buttonSize.height)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Decrease font size")
                    .disabled(options.fontSize <= 11)

                    Slider(
                        value: Binding(
                            get: { options.fontSize },
                            set: { newVal in
                                options.fontSize = newVal
                            }
                        ),
                        in: 11...26,
                        step: 1
                    ) { editing in
                        if !editing {
                            triggerApply(options)
                        }
                    }
                    .accessibilityLabel("Font Size")

                    Button {
                        adjustFontSize(by: 1)
                    } label: {
                        Image(systemName: "textformat.size.larger")
                            .font(.system(size: 12))
                            .frame(width: buttonSize.width, height: buttonSize.height)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Increase font size")
                    .disabled(options.fontSize >= 26)
                }
            }

            // 2. Line Spacing Control
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Line Spacing")
                        .font(labelFont)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2fx", options.lineSpacing))
                        .font(valueFont)
                        .foregroundStyle(.primary)
                }

                Picker("Line Spacing", selection: Binding(
                    get: { options.lineSpacing },
                    set: { newVal in
                        options.lineSpacing = newVal
                        triggerApply(options)
                    }
                )) {
                    Text("1.25x").tag(CGFloat(1.25))
                    Text("1.50x").tag(CGFloat(1.50))
                    Text("1.75x").tag(CGFloat(1.75))
                    Text("2.00x").tag(CGFloat(2.00))
                }
                .pickerStyle(.segmented)
            }

            // 3. Font Style Control
            VStack(alignment: .leading, spacing: 6) {
                Text("Font Family")
                    .font(labelFont)
                    .foregroundStyle(.secondary)

                #if os(iOS)
                Button {
                    choosingFont.toggle()
                } label: {
                    HStack {
                        Text(options.fontStyle.displayName)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                    }.padding(.horizontal, 10).frame(minHeight: 44)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).font(labelFont)
                .accessibilityLabel("Font Family").accessibilityValue(options.fontStyle.displayName)
                if choosingFont {
                    ForEach(TypographyOptions.FontStyle.allCases, id: \.self) { style in
                        Button {
                            options.fontStyle = style
                            choosingFont = false
                            triggerApply(options)
                        } label: {
                            HStack {
                                Text(style.displayName)
                                Spacer()
                                if options.fontStyle == style { Image(systemName: "checkmark") }
                            }.padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).font(labelFont)
                            .accessibilityAddTraits(options.fontStyle == style ? .isSelected : [])
                    }
                }
                #else
                Picker("Font Family", selection: Binding(
                    get: { options.fontStyle },
                    set: { newVal in
                        options.fontStyle = newVal
                        triggerApply(options)
                    }
                )) {
                    ForEach(TypographyOptions.FontStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                #endif
            }
        }
    }

    private func adjustFontSize(by delta: CGFloat) {
        let newSize = max(11.0, min(26.0, (options.fontSize + delta).rounded()))
        guard newSize != options.fontSize else { return }
        options.fontSize = newSize
        triggerApply(options)
    }
}
