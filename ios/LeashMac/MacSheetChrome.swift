import SwiftUI

// The Mac's modal sheets share New Thread's grammar (TeamNewThreadSheet): a flat Theme.bgBase surface, a title with a
// line under it and a round close button, raised cards and sunken wells drawn with a hairline, and a footer of glass
// buttons under a divider. One accent: selection, focus, healthy capacity and the primary action.

/// A sheet's title, a quieter line under it, and the round close button (with an optional accessory beside it).
struct MacSheetHeader<Subtitle: View, Accessory: View>: View {
    let title: LocalizedStringKey
    let cancelShortcut: Bool
    let close: () -> Void
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let subtitle: () -> Subtitle

    init(_ title: LocalizedStringKey, cancelShortcut: Bool = false, close: @escaping () -> Void,
         @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder subtitle: @escaping () -> Subtitle) {
        self.title = title
        self.cancelShortcut = cancelShortcut
        self.close = close
        self.accessory = accessory
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                subtitle()
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            accessory()
            MacSheetCloseButton(cancelShortcut: cancelShortcut, action: close)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }
}

extension MacSheetHeader where Accessory == EmptyView {
    init(_ title: LocalizedStringKey, cancelShortcut: Bool = false, close: @escaping () -> Void, @ViewBuilder subtitle: @escaping () -> Subtitle) {
        self.init(title, cancelShortcut: cancelShortcut, close: close, accessory: { EmptyView() }, subtitle: subtitle)
    }
}

extension MacSheetHeader where Subtitle == Text, Accessory == EmptyView {
    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey, cancelShortcut: Bool = false, close: @escaping () -> Void) {
        self.init(title, cancelShortcut: cancelShortcut, close: close) { Text(subtitle) }
    }
}

/// The 26 pt round xmark at a sheet's top trailing corner. Takes Esc when the footer has no Cancel button.
struct MacSheetCloseButton: View {
    var cancelShortcut = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 26, height: 26)
                .background(Theme.bgSunken, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .help(Text("Close"))
        .accessibilityLabel(Text("Close"))
        if cancelShortcut {
            button.keyboardShortcut(.cancelAction)
        } else {
            button
        }
    }
}

/// A divider, then a hint or status on the leading side and the sheet's buttons on the trailing side.
struct MacSheetFooter<Leading: View, Actions: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.hairline)
            HStack(spacing: 10) {
                leading()
                    .font(Theme.MacFont.meta)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                actions()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }
}

/// A section's small semibold label.
struct MacSheetSectionLabel: View {
    let key: LocalizedStringKey
    init(_ key: LocalizedStringKey) { self.key = key }

    var body: some View {
        Text(key)
            .font(Theme.MacFont.sidebarSection)
            .foregroundStyle(Theme.textSecondary)
    }
}

/// A one-line notice inside a sheet: amber for an agent that is not running, red for an error.
struct MacSheetBanner: View {
    let text: Text
    let systemImage: String
    let tint: Color
    var bordered = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous)
        Label { text } icon: { Image(systemName: systemImage) }
            .font(.system(size: 12))
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(tint.opacity(0.09), in: shape)
            .overlay { if bordered { shape.strokeBorder(tint.opacity(0.35)) } }
            .transition(Motion.reveal)
    }

    /// An error, as New Thread shows one.
    static func error(_ message: String) -> MacSheetBanner {
        MacSheetBanner(text: Text(verbatim: message), systemImage: "exclamationmark.triangle.fill", tint: Theme.danger, bordered: false)
    }
}

/// A keyboard shortcut with no visible control (⌘1…⌘9, Esc on a sheet whose only button is Done).
struct MacSheetShortcut: View {
    let shortcut: KeyboardShortcut
    let action: () -> Void

    init(_ shortcut: KeyboardShortcut, action: @escaping () -> Void) {
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Button(String(), action: action)
            .keyboardShortcut(shortcut)
            .frame(width: 1, height: 1)
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// The sheets' sunken surface: inputs, list wells, quota cells.
    func macSheetSunken(cornerRadius: CGFloat = Theme.Radius.inset, stroke: Color = Theme.hairline) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Theme.bgSunken, in: shape)
            .overlay { shape.strokeBorder(stroke).allowsHitTesting(false) }
    }

    /// The sheets' raised card.
    func macSheetRaised(cornerRadius: CGFloat = Theme.Radius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Theme.bgRaised, in: shape)
            .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }
}
