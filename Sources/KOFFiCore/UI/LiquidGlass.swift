import SwiftUI

public enum KoffiRadius {
    public static let large: CGFloat = 24
    public static let card: CGFloat = 22
    public static let rowHover: CGFloat = 18
    public static let inner: CGFloat = 16
    public static let sidebarRowHover: CGFloat = 13
    public static let hover: CGFloat = 12
    public static let field: CGFloat = 12
}

public struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

public struct SectionCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: Content

    public init(title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon)
                .font(.headline)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .koffiGlassPanel(cornerRadius: KoffiRadius.large)
    }
}

public extension View {
    @ViewBuilder
    func koffiGlassPanel(
        cornerRadius: CGFloat = KoffiRadius.card,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: shape)
                } else {
                    self.glassEffect(.regular.tint(tint), in: shape)
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: shape)
                } else {
                    self.glassEffect(.regular, in: shape)
                }
            }
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint {
                            shape.fill(tint)
                        }
                    }
                }
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
                )
        }
    }

    @ViewBuilder
    func koffiGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(macOS 26.0, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
                } else {
                    self.glassEffect(.regular.tint(tint), in: Capsule())
                }
            } else {
                if interactive {
                    self.glassEffect(.regular.interactive(), in: Capsule())
                } else {
                    self.glassEffect(.regular, in: Capsule())
                }
            }
        } else {
            self
                .background {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        if let tint {
                            Capsule().fill(tint)
                        }
                    }
                }
                .overlay(
                    Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
                )
        }
    }

    @ViewBuilder
    func koffiHoverHighlight(cornerRadius: CGFloat = KoffiRadius.rowHover) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape
                .fill(Color.primary.opacity(0.06))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.7))
        }
    }

    @ViewBuilder
    func koffiGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
            } else {
                self.buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
            } else {
                self.buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
            }
        }
    }

    @ViewBuilder
    func koffiGlassIconButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
            } else {
                self.buttonStyle(.glass)
                    .buttonBorderShape(.circle)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
            } else {
                self.buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
            }
        }
    }

    @ViewBuilder
    func koffiGlassMenu(prominent: Bool = false) -> some View {
        self
            .menuStyle(.button)
            .koffiGlassButton(prominent: prominent)
            .fixedSize(horizontal: true, vertical: false)
    }

    func koffiInputField(
        cornerRadius: CGFloat = KoffiRadius.field,
        verticalPadding: CGFloat = 8
    ) -> some View {
        self
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.9)
            )
    }
}
