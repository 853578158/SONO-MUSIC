import SwiftUI
import AppKit

struct SearchScopeInteraction: View {
    @Environment(\.sonoTheme) private var theme
    let selectedGlobal: Bool
    var allowsGlobalSearch = true
    var expanded = true
    var open: () -> Void = {}
    let select: (Bool) -> Void
    @State private var hoveredGlobal: Bool?

    var body: some View {
        HStack(spacing: SonoDesktopTokens.Spacing.s4) {
            scopeButton(allowsGlobalSearch ? "全局搜索" : "歌单搜索",
                        icon: allowsGlobalSearch || !expanded ? "magnifyingglass" : "text.page.badge.magnifyingglass",
                        global: allowsGlobalSearch)
            if expanded && allowsGlobalSearch {
                scopeButton("歌单搜索", icon: "text.page.badge.magnifyingglass", global: false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("搜索范围")
    }

    private func scopeButton(_ title: String, icon: String, global: Bool) -> some View {
        let selected = expanded && selectedGlobal == global
        let hovered = hoveredGlobal == global
        return Button {
            if expanded { select(global) } else { open() }
        } label: {
            Image(systemName: icon)
                .font(.system(size: expanded ? SonoDesktopTokens.SymbolSize.navigation : SonoDesktopTokens.SymbolSize.control, weight: SonoDesktopTokens.FontWeight.regular))
                .contentTransition(.symbolEffect(.replace))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color(nsColor: !expanded ? SonoGeneratedColors.toolIcon : selected ? theme.foreground(onAccent: SonoGeneratedColors.scopeIcon) : SonoGeneratedColors.scopeIconMuted))
                .sonoIconFrame(SonoDesktopTokens.IconFrame.s28).frame(width: 32, height: 32)
                .background(selected ? Color(nsColor: theme.color(pink: SonoGeneratedColors.scopeSelection)) : expanded && hovered ? Color(nsColor: SonoGeneratedColors.scopeHover) : Color.clear, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            (inside ? NSCursor.pointingHand : .arrow).set()
            if inside { hoveredGlobal = global }
            else if hoveredGlobal == global { hoveredGlobal = nil }
        }
        .help(expanded ? title : "展开搜索")
        .accessibilityLabel(expanded ? title : "展开搜索")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
