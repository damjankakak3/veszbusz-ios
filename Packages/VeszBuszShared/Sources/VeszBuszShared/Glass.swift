import SwiftUI

// Liquid Glass from iOS 26, system materials before. Glass is for what floats
// above the content; lists and cards stay plain.

extension View {
    @ViewBuilder
    public func glass(_ shape: some Shape = .capsule, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.regularMaterial), in: shape)
                .overlay { shape.stroke(.primary.opacity(0.08), lineWidth: 0.5) }
        }
    }

    /// The one main action of a screen.
    @ViewBuilder
    public func mainButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent).controlSize(.large).tint(.brandFill)
        } else {
            buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule).tint(.brandFill)
        }
    }

    /// Everything next to the main action.
    @ViewBuilder
    public func sideButton() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass).controlSize(.large)
        } else {
            buttonStyle(.bordered).controlSize(.large).buttonBorderShape(.capsule)
        }
    }
}

/// Lets glass shapes next to each other blend and share one sampling pass.
public struct GlassGroup<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// The icon of a round glass button. Like the system's bar buttons it keeps its
/// size with larger text and shows itself enlarged on a long press instead.
public struct FloatingSymbol: View {
    private let symbol: String
    private let isOn: Bool
    private let isDestructive: Bool

    public init(_ symbol: String, isOn: Bool = false, isDestructive: Bool = false) {
        self.symbol = symbol
        self.isOn = isOn
        self.isDestructive = isDestructive
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(isDestructive ? Color.red : isOn ? Color.brand : .primary)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }
}

/// A round button floating over a map.
public struct FloatingButton: View {
    private let title: String
    private let symbol: String
    private let isOn: Bool
    private let isDestructive: Bool
    private let action: () -> Void

    public init(_ title: String, symbol: String, isOn: Bool = false, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isOn = isOn
        self.isDestructive = isDestructive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            FloatingSymbol(symbol, isOn: isOn, isDestructive: isDestructive)
        }
        .buttonStyle(.plain)
        .glass(.circle, interactive: true)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
