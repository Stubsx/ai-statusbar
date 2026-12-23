import Cocoa
import SwiftUI

// UI 辅助：图标规范（NSColor 语义色、SF Symbol 绘制）、卡片背景材质、可拖动 HostingView。

// MARK: - 图标规范（与 ZSpaceMonitor 对齐）
// 运行时图标一律用 SF Symbol 程序化绘制 + 语义状态色，
// 不用 emoji 或 ●/▶ 等文本字符（渲染随系统字体漂移、明暗外观下不可控）。
// App 图标资产（AppIcon.icns / iconset）的规范见 ../icons/README.md。

extension NSColor {
    /// 三态语义色：busy=绿 idle=黄 off=灰。
    /// 菜单栏徽标、下拉菜单、面板共用同一映射，避免各处硬编码 RGB 后失配。
    static func toolStatusColor(_ state: String) -> NSColor {
        switch state {
        case "busy": return .systemGreen
        case "idle": return .systemYellow
        default: return .systemGray
        }
    }
}

/// 生成带颜色的 SF Symbol 图标（用于菜单行 NSMenuItem.image）。
/// 先绘制符号作为 alpha 蒙版，再用 sourceAtop 着色，保持背景透明。
/// 所有图标画在固定 16×16pt 画布上并居中：菜单的图标列按图片实际尺寸排布，
/// 各符号画布宽窄不一会让图标左右参差、文字缩进不齐。
/// template=true 时只保留符号 alpha（填黑色）并标记为模板图：颜色由 AppKit
/// 按菜单实际外观动态上色（深/浅、高亮反色都自动适配）。普通单色图标必须用
/// 模板模式——烘焙进位图的动态色按绘制时外观解析一次就不再变化，面板强制
/// 深色而系统为浅色时，图标会是浅外观的深灰色，在深菜单上几乎看不见。
/// 只有真正需要固定色彩（状态点、红色退出等）才用 color 烘焙。
func symbol(_ name: String, color: NSColor = .secondaryLabelColor,
            size: CGFloat = 13, weight: NSFont.Weight = .regular,
            template: Bool = false) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    let src = base.withSymbolConfiguration(cfg) ?? base

    // 创建位图，固定 2x retina 尺寸保证菜单渲染稳定
    let scale: CGFloat = 2
    let cell: CGFloat = 16
    let px = Int(cell * scale)
    guard let bmp = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    // NSBitmapImageRep 默认以像素作为逻辑尺寸；显式设为 point 尺寸，
    // 否则 2x Retina 位图会把 SF Symbol 显示成正常大小的一半。
    bmp.size = NSSize(width: cell, height: cell)
    let out = NSImage(size: NSSize(width: cell, height: cell))
    out.addRepresentation(bmp)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)

    // 宽符号（如 rectangle.on.rectangle）按比例缩小到画布内，再居中绘制。
    var glyph = src.size
    let maxGlyph: CGFloat = 15
    if glyph.width > maxGlyph || glyph.height > maxGlyph {
        let ratio = min(maxGlyph / glyph.width, maxGlyph / glyph.height)
        glyph.width = floor(glyph.width * ratio)
        glyph.height = floor(glyph.height * ratio)
    }
    let glyphRect = NSRect(
        x: floor((cell - glyph.width) / 2),
        y: floor((cell - glyph.height) / 2),
        width: glyph.width,
        height: glyph.height)

    // 先画符号建立透明蒙版，再把颜色 sourceAtop 到符号区域。
    // 若先填整张位图，透明背景也会保留下来，菜单中就会显示成色块。
    // 模板图只需 alpha 通道，填什么颜色都可以，统一用黑。
    src.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    (template ? NSColor.black : color).set()
    NSRect(origin: .zero, size: NSSize(width: cell, height: cell)).fill(using: .sourceAtop)

    NSGraphicsContext.restoreGraphicsState()
    out.isTemplate = template
    return out
}

// MARK: - 卡片背景：非液态玻璃系统（macOS 15 及以下）的回退材质
// macOS 26+ 由 AppKit 的 NSGlassEffectView 提供官方液态玻璃，不走这里

struct GlassCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.primary.opacity(0.12)))
                    .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
            )
    }
}

/// bare=true 时背景由外层 NSGlassEffectView 提供，SwiftUI 不再画任何背景
struct ConditionalGlass: ViewModifier {
    let bare: Bool
    func body(content: Content) -> some View {
        if bare {
            content
        } else {
            content.modifier(GlassCard())
        }
    }
}

// MARK: - 可拖动的 HostingView：让 isMovableByWindowBackground 生效（原生拖动，零抖动）

/// 状态面板支持四个页面的直接快捷键，包括焦点在原生滚动区域内时。
final class TaskPanel: NSPanel {
    var navigationDefaults = UserDefaults.standard
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let current = PanelPage.restored(navigationDefaults.string(forKey: "panelTab"))
        var destination: String?
        if modifiers == .command {
            destination = PanelPage.allCases.first { $0.shortcut == key }?.rawValue
        } else if modifiers.isEmpty && event.keyCode == 53 && current != .status {
            destination = "status"
        }
        if let destination, attachedSheet == nil {
            navigationDefaults.set(destination, forKey: "panelTab")
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if isMovableByWindowBackground, !event.modifierFlags.contains(.control) {
            performDrag(with: event)
            return
        }
        super.mouseDown(with: event)
    }
}

final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 悬浮球 / 桌宠等整窗可点的无边框浮窗单击回调。
    /// 在 AppKit 层用 3pt 阈值区分单击与拖动，拖过阈值后交给 WindowServer 原生
    /// performDrag(with:)：避免 macOS 27+ 上 SwiftUI .onTapGesture 拦截 mouseDown
    /// 导致 isMovableByWindowBackground 失效。
    var primaryClickHandler: (() -> Void)?

    // 右键菜单构建回调：由 AppDelegate 注入，读运行时置顶状态构建菜单。
    var contextMenuBuilder: (() -> NSMenu)?

    // AppKit 在右键派发早期调用本方法，覆盖整个 hosting view 区域，
    // 不受 SwiftUI .contextMenu 命中测试限制——空白处也能弹菜单。
    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuBuilder?()
    }

    override func mouseDown(with event: NSEvent) {
        guard let click = primaryClickHandler,
              let window,
              !event.modifierFlags.contains(.control)
        else {
            super.mouseDown(with: event)
            return
        }
        guard window.isMovableByWindowBackground else {
            click()
            return
        }
        let start = NSEvent.mouseLocation
        var shouldDrag = false
        var shouldClick = false
        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: .greatestFiniteMagnitude,
            mode: .eventTracking
        ) { next, stop in
            guard let next else { stop.pointee = true; return }
            switch next.type {
            case .leftMouseDragged:
                let current = NSEvent.mouseLocation
                if hypot(current.x - start.x, current.y - start.y) >= 3 {
                    shouldDrag = true
                    stop.pointee = true
                }
            case .leftMouseUp:
                shouldClick = true
                stop.pointee = true
            default:
                break
            }
        }
        if shouldDrag {
            window.performDrag(with: event)
        } else if shouldClick {
            click()
        }
    }
}

// MARK: - 用量数字格式化（面板与设置窗口共用，保证两处缩写口径一致）

enum NumberFormat {
    /// token 数缩写：unit=metric 时 1.2K/3.4M/5.6B，unit=wan 时 1.2万/3.4亿。
    static func tokens(_ n: Int, unit: String) -> String {
        if unit == "wan" {
            if n >= 100_000_000 { return String(format: "%.1f亿", Double(n) / 100_000_000) }
            if n >= 10_000 { return String(format: "%.1f万", Double(n) / 10_000) }
            return "\(n)"
        }
        if n >= 1_000_000_000 { return String(format: "%.1fB", Double(n) / 1_000_000_000) }
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 10_000 { return String(format: "%.0fK", Double(n) / 1_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}
