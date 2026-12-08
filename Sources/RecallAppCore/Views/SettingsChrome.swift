import SwiftUI
import RecallKit

/// Shared settings chrome. Cards, rows and status rows stay on one scale so each
/// settings panel reads as the same kind of page.
@MainActor
enum SettingsTone {
    case normal, warning, inactive
    var color: Color {
        switch self {
        case .normal: RecallPalette.accent
        case .warning: RecallPalette.warning
        case .inactive: RecallPalette.secondary
        }
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(RecallPalette.accent)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(RecallPalette.secondary)
                        .frame(maxWidth: 600, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 4)
            content()
        }
        .settingsSurface()
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(RecallPalette.border).frame(height: 1)
    }
}

/// Title and explanation on the left, control on the right, vertically centered.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String = ""
    var selectableDetail = false
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(RecallPalette.text)
                if !detail.isEmpty {
                    detailText
                }
            }
            .frame(maxWidth: 600, alignment: .leading)
            .layoutPriority(1)
            Spacer(minLength: 12)
            trailing()
                .fixedSize(horizontal: true, vertical: true)
        }
        .padding(.vertical, 16)
        .frame(minHeight: 56, alignment: .center)
    }
    private var detailText: some View {
        let text = Text(detail)
            .font(.system(size: 13))
            .foregroundStyle(RecallPalette.secondary)
            .fixedSize(horizontal: false, vertical: true)
        return Group {
            if selectableDetail { text.textSelection(.enabled) } else { text }
        }
    }
}

struct SettingsStatusRow<Trailing: View>: View {
    let symbol: String
    let title: String
    var detail: String = ""
    var tone: SettingsTone = .normal
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tone.color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tone == .inactive ? RecallPalette.secondary : RecallPalette.text)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(RecallPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 600, alignment: .leading)
            .layoutPriority(1)
            Spacer(minLength: 12)
            trailing()
                .fixedSize(horizontal: true, vertical: true)
        }
        .padding(.vertical, 16)
        .frame(minHeight: 56, alignment: .center)
    }
}

extension SettingsStatusRow where Trailing == EmptyView {
    init(symbol: String, title: String, detail: String = "", tone: SettingsTone = .normal) {
        self.init(symbol: symbol, title: title, detail: detail, tone: tone) { EmptyView() }
    }
}

struct SettingsCallout: View {
    let text: String
    var tone: SettingsTone = .warning
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: tone == .warning ? "exclamationmark.triangle.fill" : tone == .normal ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tone.color)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(RecallPalette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 600, alignment: .leading)
        .background(tone.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.vertical, 8)
    }
}

struct SettingsCapsuleChrome: View {
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(RecallPalette.text)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(RecallPalette.background, in: Capsule())
        .overlay(Capsule().stroke(RecallPalette.border, lineWidth: 1))
    }
}

struct SettingsChoice<Value: Hashable>: View {
    let label: String
    @Binding var value: Value
    let options: [Value]
    let title: (Value) -> String
    var body: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    value = option
                } label: {
                    if option == value {
                        Label(title(option), systemImage: "checkmark")
                    } else {
                        Text(title(option))
                    }
                }
            }
        } label: {
            SettingsCapsuleChrome(title: title(value))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
    }
}

/// Right-aligned capsule for a wide integer range. The value stays exact; the stepper is not inline.
struct SettingsCountControl: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let label: (Int) -> String
    @State private var showsStepper = false
    var body: some View {
        Button { showsStepper = true } label: {
            SettingsCapsuleChrome(title: label(value))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label(value))
        .popover(isPresented: $showsStepper, arrowEdge: .bottom) {
            Stepper(label(value), value: $value, in: range)
                .font(.system(size: 13, weight: .medium))
                .padding(16)
                .frame(minWidth: 180)
        }
    }
}

struct SettingsTextField: View {
    let prompt: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(RecallPalette.secondary))
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused(focused)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RecallPalette.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(focused.wrappedValue ? RecallPalette.accent : RecallPalette.border, lineWidth: 1))
    }
}

/// Shows Save only after the draft differs, and also writes when the field loses focus.
struct SettingsField: View {
    let prompt: String
    @Binding var text: String
    let saved: String
    let save: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            SettingsTextField(prompt: prompt, text: $text, focused: $focused)
                .onSubmit { commitIfNeeded() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commitIfNeeded() }
                }
            if text != saved {
                Button(RecallLocalization.text("保存"), action: commitIfNeeded)
                    .buttonStyle(SettingsSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: 600, alignment: .leading)
    }
    private func commitIfNeeded() {
        guard text != saved else { return }
        save()
    }
}

struct SettingsFieldBlock: View {
    let title: String
    var detail: String = ""
    let prompt: String
    @Binding var text: String
    let saved: String
    let save: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(RecallPalette.text)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(RecallPalette.secondary)
                    .frame(maxWidth: 600, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingsField(prompt: prompt, text: $text, saved: saved, save: save)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsChipFlow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let rows = rows(in: width, subviews: subviews)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in row.items {
                item.view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }
    private struct Item { let view: LayoutSubview; let size: CGSize }
    private struct Row { var items: [Item] = []; var height: CGFloat = 0 }
    private func rows(in width: CGFloat, subviews: Subviews) -> [Row] {
        var result: [Row] = []
        var current = Row()
        var x: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if !current.items.isEmpty && x + size.width > width {
                result.append(current)
                current = Row()
                x = 0
            }
            current.items.append(Item(view: subview, size: size))
            current.height = max(current.height, size.height)
            x += size.width + spacing
        }
        if !current.items.isEmpty { result.append(current) }
        return result
    }
}

struct SettingsSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(RecallPalette.accent)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(RecallPalette.selected.opacity(configuration.isPressed ? 0.65 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct SettingsDangerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(RecallPalette.danger)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(RecallPalette.danger.opacity(configuration.isPressed ? 0.2 : 0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct SettingsLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(RecallPalette.accent)
            .frame(minHeight: 32)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

extension View {
    func settingsSurface() -> some View {
        padding(EdgeInsets(top: 24, leading: 28, bottom: 24, trailing: 28))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RecallPalette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(RecallPalette.border, lineWidth: 1))
    }
    func settingsSecondaryButton() -> some View { buttonStyle(SettingsSecondaryButtonStyle()) }
    func settingsDangerButton() -> some View { buttonStyle(SettingsDangerButtonStyle()) }
    func settingsLinkButton() -> some View { buttonStyle(SettingsLinkButtonStyle()) }
}
