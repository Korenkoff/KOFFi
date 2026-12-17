import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
public func pickFile(extensions: [String]) -> String? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
    return panel.runModal() == .OK ? panel.url?.path : nil
}

@MainActor
public func pickDirectory(title: String, initialURL: URL? = nil) -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.prompt = "Выбрать"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = initialURL
    return panel.runModal() == .OK ? panel.url : nil
}

@MainActor
public func saveDumpFile(defaultName: String) -> URL? {
    let panel = NSSavePanel()
    panel.canCreateDirectories = true
    panel.nameFieldStringValue = defaultName
    panel.allowedContentTypes = [.json]
    return panel.runModal() == .OK ? panel.url : nil
}

/// Нативный Liquid Glass сегментный переключатель без багов переполнения NSSegmentedControl.
/// Всегда занимает точный собственный размер, не залезает на соседние элементы и плавно анимирует пилюлю.
struct GlassSegmentedControl<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    @Namespace private var pillNamespace
    @State private var hoveredOption: Option?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = (option == selection)
                let isHovered = (hoveredOption == option && !isSelected)
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        selection = option
                    }
                } label: {
                    Text(title(option))
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : (isHovered ? Color.primary : Color.secondary))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "koffiSegmentPill", in: pillNamespace)
                            } else if isHovered {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        hoveredOption = option
                    } else if hoveredOption == option {
                        hoveredOption = nil
                    }
                }
            }
        }
        .padding(3)
        .koffiGlassCapsule()
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Единая строка списка с лёгкой GPU-подсветкой при наведении и мягким разделителем.
/// Не использует тяжёлые backdrop-эффекты и отложенные анимации, сохраняя стабильные 120 FPS при прокрутке.
struct GlassListRow<Content: View>: View {
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 10
    var leadingDividerInset: CGFloat = 70
    var trailingDividerInset: CGFloat = 12
    @ViewBuilder let content: (_ isHovering: Bool) -> Content
    @State private var isHovering = false

    var body: some View {
        VStack(spacing: 0) {
            content(isHovering)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background {
                    RoundedRectangle(cornerRadius: KoffiRadius.rowHover, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.055) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: KoffiRadius.rowHover, style: .continuous)
                                .strokeBorder(isHovering ? Color.primary.opacity(0.065) : Color.clear, lineWidth: 0.6)
                        )
                }
                .contentShape(RoundedRectangle(cornerRadius: KoffiRadius.rowHover, style: .continuous))
                .onHover { hovering in
                    if isHovering != hovering {
                        isHovering = hovering
                    }
                }

            Rectangle()
                .fill(Color.primary.opacity(isHovering ? 0.0 : 0.06))
                .frame(height: 0.5)
                .padding(.leading, leadingDividerInset)
                .padding(.trailing, trailingDividerInset)
        }
    }
}

struct AppIconView: View {
    let app: CatalogApp
    var size: CGFloat = 52
    private var iconManager: IconManager { IconManager.shared }

    var body: some View {
        let slot = iconManager.slot(for: app.id)
        Group {
            if let nsImg = slot.image {
                Image(nsImage: nsImg)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                    Image(systemName: app.displaySymbol)
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .task(id: iconManager.cacheGeneration) {
            await iconManager.prepareIcon(for: app)
        }
    }
}

struct LocalIPAIconView: View {
    let file: LocalIPAFile
    var size: CGFloat = 52
    private var iconManager: IconManager { IconManager.shared }

    var body: some View {
        let slot = iconManager.slot(for: file.iconCacheKey)
        Group {
            if let nsImg = slot.image {
                Image(nsImage: nsImg)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(Color.accentColor.gradient)
                    Image(systemName: "doc.zipper")
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .task(id: iconManager.cacheGeneration) {
            await iconManager.prepareIconForLocalIPA(file)
        }
    }
}

struct IdentifierIconView: View {
    let cacheKey: String
    let appId: String
    let bundleId: String
    let name: String
    var iconUrl: String? = nil
    var size: CGFloat = 44
    private var iconManager: IconManager { IconManager.shared }

    var body: some View {
        let slot = iconManager.slot(for: cacheKey)
        Group {
            if let nsImg = slot.image {
                Image(nsImage: nsImg)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                    Image(systemName: "app.fill")
                        .font(.system(size: size * 0.45, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .task(id: iconManager.cacheGeneration) {
            await iconManager.prepareIconForIdentifier(
                cacheKey: cacheKey,
                appId: appId,
                bundleId: bundleId,
                name: name,
                iconUrl: iconUrl
            )
        }
    }
}

struct SplitViewAnimationFix: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.configureIfNeeded(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard context.coordinator.needsConfiguration(for: nsView) else { return }
        DispatchQueue.main.async { context.coordinator.configureIfNeeded(from: nsView) }
    }

    final class Coordinator {
        private weak var configuredWindow: NSWindow?

        func needsConfiguration(for view: NSView) -> Bool {
            guard let win = view.window else { return true }
            return configuredWindow !== win
        }

        func configureIfNeeded(from view: NSView) {
            guard let win = view.window, configuredWindow !== win else { return }
            guard let splitVC = findSplitViewController(from: win.contentViewController),
                  splitVC.splitViewItems.count >= 2 else { return }

            let sidebarItem = splitVC.splitViewItems[0]
            let detailItem = splitVC.splitViewItems[1]

            if sidebarItem.collapseBehavior != .preferResizingSiblingsWithFixedSplitView {
                sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
            }
            if detailItem.holdingPriority != .defaultLow {
                detailItem.holdingPriority = .defaultLow
            }
            configuredWindow = win
        }

        private func findSplitViewController(from vc: NSViewController?) -> NSSplitViewController? {
            guard let vc else { return nil }
            if let split = vc as? NSSplitViewController { return split }
            for child in vc.children {
                if let found = findSplitViewController(from: child) { return found }
            }
            return nil
        }
    }
}

struct PopoverRowButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: KoffiRadius.hover, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

struct OperationQueuePopover: View {
    @Environment(AppState.self) var state

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Очередь задач")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !state.queuedOperations.isEmpty {
                    Button("Очистить") {
                        state.clearQueuedOperations()
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }

            if !state.currentOperationTitle.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.currentOperationTitle)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("Выполняется сейчас")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Стоп") {
                        state.cancelCurrentOperation()
                    }
                    .font(.caption2.weight(.semibold))
                    .koffiGlassButton()
                    .controlSize(.mini)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if !state.queuedOperations.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(state.queuedOperations) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "clock")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    if !item.subtitle.isEmpty {
                                        Text(item.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Button {
                                    state.cancelQueuedOperation(id: item.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                                .help("Убрать из очереди")
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .padding(12)
        .frame(width: 290)
    }
}

struct SafetyGuideSheet: View {
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Безопасность Apple Account", systemImage: "shield.checkered")
                    .font(.title3.bold())
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                .koffiGlassIconButton()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("• Восстановление своих покупок из Магазина и локальная подпись через .p12 безопасны для аккаунта.")
                Text("• Для бесплатной 7-дневной подписи сторонних .ipa (через Anisette) лучше завести отдельный пустой Apple Account.")
                Text("• Не авторизуйте один Apple ID на 5–10 чужих iPhone — ставьте приложения с аккаунта владельца телефона или используйте отдельный аккаунт.")
                Text("• Токены хранятся локально в зашифрованном AES-GCM сейфе на вашем Mac и передаются в ipatool через изолированную временную сессию (без окон Keychain). При удалении аккаунта стираются и токен, и веб-куки.")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Понятно") { dismiss() }
                    .koffiGlassButton(prominent: true)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 470)
    }
}

func extractDroppedFileURL(from item: NSSecureCoding?) -> URL? {
    if let url = item as? URL {
        return url
    }
    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
        return url
    }
    if let str = item as? String {
        if let url = URL(string: str), url.isFileURL {
            return url
        }
        return URL(fileURLWithPath: str)
    }
    return nil
}
