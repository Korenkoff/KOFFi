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
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #else
        content
        #endif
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
        #if compiler(>=6.2)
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
        #else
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
        #endif
    }

    @ViewBuilder
    func koffiGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        #if compiler(>=6.2)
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
        #else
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
        #endif
    }

    /// Лёгкая подсветка строки при наведении без живого Metal-шейдера .glassEffect()
    /// (исключает десятки пересчётов backdrop-блюра в секунду при быстрой прокрутке под курсором).
    @ViewBuilder
    func koffiHoverHighlight(cornerRadius: CGFloat = KoffiRadius.rowHover) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color.primary.opacity(0.055))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.065), lineWidth: 0.6))
    }

    /// Лёгкий бейдж для ячеек списков (App Store, На Mac, ↑ vX.Y):
    /// визуально в стиле Liquid Glass, но без живого backdrop-захвата внутри LazyVGrid/LazyVStack.
    func koffiRowBadge(tint: Color) -> some View {
        self
            .background(tint.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 0.6))
    }

    /// Быстрая кнопка-капсула для строк каталога/списков (стиль Mac App Store, 120 FPS скролл).
    func koffiRowButton(prominent: Bool = false) -> some View {
        self.buttonStyle(KoffiRowButtonStyle(prominent: prominent))
    }

    /// Быстрая круглая иконочная кнопка для строк списков (без тяжёлого backdrop-эффекта на каждой ячейке).
    func koffiRowIconButton(destructive: Bool = false) -> some View {
        self.buttonStyle(KoffiRowIconButtonStyle(destructive: destructive))
    }

    @ViewBuilder
    func koffiGlassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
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
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        } else {
            self.buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        #endif
    }

    @ViewBuilder
    func koffiGlassIconButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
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
        #else
        if prominent {
            self.buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
        } else {
            self.buttonStyle(.bordered)
                .buttonBorderShape(.circle)
        }
        #endif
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

/// Лёгкий стиль кнопки-капсулы для строк прокручиваемых списков (0 backdrop-слоёв, плавные 120 FPS).
public struct KoffiRowButtonStyle: ButtonStyle {
    public var prominent: Bool = false

    public init(prominent: Bool = false) {
        self.prominent = prominent
    }

    public func makeBody(configuration: Configuration) -> some View {
        KoffiRowButtonBody(configuration: configuration, prominent: prominent)
    }

    private struct KoffiRowButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let prominent: Bool
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 4.5)
                .background {
                    if prominent {
                        Capsule().fill(Color.accentColor.opacity(configuration.isPressed ? 0.80 : (isHovering ? 0.92 : 1.0)))
                    } else {
                        Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.17 : (isHovering ? 0.13 : 0.08)))
                    }
                }
                .overlay {
                    if !prominent {
                        Capsule().strokeBorder(Color.primary.opacity(isHovering ? 0.16 : 0.10), lineWidth: 0.7)
                    }
                }
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
                .onHover { isHovering = $0 }
        }
    }
}

/// Лёгкий стиль круглой иконочной кнопки для строк списков (0 backdrop-слоёв).
public struct KoffiRowIconButtonStyle: ButtonStyle {
    public var destructive: Bool = false

    public init(destructive: Bool = false) {
        self.destructive = destructive
    }

    public func makeBody(configuration: Configuration) -> some View {
        KoffiRowIconButtonBody(configuration: configuration, destructive: destructive)
    }

    private struct KoffiRowIconButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let destructive: Bool
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.caption.weight(.medium))
                .foregroundStyle(destructive && isHovering ? KoffiPalette.dangerText : Color.primary)
                .frame(width: 26, height: 26)
                .background {
                    Circle().fill(
                        destructive && isHovering
                            ? Color.red.opacity(0.16)
                            : Color.primary.opacity(configuration.isPressed ? 0.16 : (isHovering ? 0.12 : 0.07))
                    )
                }
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(isHovering ? 0.15 : 0.09), lineWidth: 0.7)
                }
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
                .onHover { isHovering = $0 }
        }
    }
}
