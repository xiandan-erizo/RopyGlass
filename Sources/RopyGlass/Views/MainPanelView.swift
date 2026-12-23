import AppKit
import SwiftUI

struct MainPanelView: View {
    @Bindable var appState: AppState
    @FocusState private var isSearchFocused: Bool

    private var deboxed: Bool {
        appState.useMultiIslandLayout
    }

    var body: some View {
        ZStack {
            // In Monolithic fallback mode, fill window with one NSGlassEffectView;
            // In Multi-Island mode (deboxed = true), keep root 100% transparent so desktop shows between floating islands.
            if !deboxed {
                WindowLiquidGlassBackdrop(style: .regular, cornerRadius: FloatingGlassPanel.islandCornerRadius)
            }

            Group {
                if appState.isShowingSettings {
                    SettingsView(appState: appState) {
                        withAnimation(.snappy(duration: 0.2)) {
                            appState.isShowingSettings = false
                        }
                    }
                    .modifier(IslandSurfaceModifier(enabled: deboxed, cornerRadius: FloatingGlassPanel.islandCornerRadius))
                } else {
                    HStack(spacing: deboxed ? FloatingGlassPanel.islandGap : 0) {
                        leftIslandColumn
                            .frame(
                                width: appState.isPreviewOpen ? FloatingGlassPanel.historyIslandWidth : nil
                            )
                            .frame(
                                maxWidth: appState.isPreviewOpen ? FloatingGlassPanel.historyIslandWidth : .infinity
                            )

                        if appState.isPreviewOpen {
                            if !deboxed {
                                Divider().opacity(0.35)
                            }
                            PreviewSlideoutView(appState: appState)
                                .transition(.scale(scale: 0.96, anchor: .leading).combined(with: .opacity))
                        }
                    }
                }
            }
            .padding(deboxed ? FloatingGlassPanel.shadowMargin : 0)
        }
        .onAppear {
            if !appState.isShowingSettings {
                isSearchFocused = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            if !appState.isShowingSettings, notification.object is FloatingGlassPanel {
                isSearchFocused = true
            }
        }
        .onKeyPress(.upArrow) {
            guard !appState.isShowingSettings else { return .ignored }
            appState.moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !appState.isShowingSettings else { return .ignored }
            appState.moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.return) {
            guard !appState.isShowingSettings, !appState.isEditingText else { return .ignored }
            let plainOnly = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.option)
            appState.confirmSelection(asPlainTextOnly: plainOnly)
            return .handled
        }
        .onKeyPress(.space) {
            guard !appState.isShowingSettings, !isSearchFocused, !appState.isEditingText else { return .ignored }
            withAnimation(.snappy(duration: 0.22)) {
                appState.isPreviewOpen.toggle()
            }
            return .handled
        }
        .onKeyPress(.escape) {
            if appState.pendingClearAction != nil {
                appState.pendingClearAction = nil
                return .handled
            }
            if appState.isShowingSettings {
                withAnimation(.snappy(duration: 0.2)) {
                    appState.isShowingSettings = false
                }
                return .handled
            }
            if appState.isEditingText {
                appState.isEditingText = false
                return .handled
            }
            if !appState.searchQuery.isEmpty {
                appState.searchQuery = ""
                isSearchFocused = false
                return .handled
            }
            if appState.isPreviewOpen {
                withAnimation(.snappy(duration: 0.2)) {
                    appState.isPreviewOpen = false
                }
                return .handled
            }
            appState.onRequestClosePanel?()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "/")) { _ in
            guard !appState.isShowingSettings, !isSearchFocused, !appState.isEditingText else { return .ignored }
            isSearchFocused = true
            return .handled
        }
    }

    /// Two-island Spotlight-inspired layout in Multi-Island mode:
    /// (1) Floating Search Capsule + Unified 3-Action Glass Pill
    /// (2) Cohesive Main Glass Island (quiet filter strip + content-first list + minimal footer)
    private var leftIslandColumn: some View {
        VStack(spacing: deboxed ? 10 : 0) {
            topSearchAndOrbsRow
                .padding(.horizontal, deboxed ? 0 : 12)
                .padding(.top, deboxed ? 0 : 12)
                .padding(.bottom, deboxed ? 0 : 8)

            mainContentIsland
        }
    }

    private var topSearchAndOrbsRow: some View {
        let controlHeight: CGFloat = deboxed ? 38 : 34
        let iconSize: CGFloat = deboxed ? 28 : 26

        return HStack(spacing: 8) {
            // Standalone Floating Liquid Glass Search Capsule Island
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("搜索剪贴板…", text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isSearchFocused)
                    .onSubmit {
                        isSearchFocused = false
                    }

                if !appState.searchQuery.isEmpty {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 2) {
                    searchOptionToggle(label: "Aa", isOn: $appState.caseSensitive, help: "区分大小写")
                    searchOptionToggle(label: "ab", isOn: $appState.wholeWord, help: "全词匹配")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: controlHeight)
            .modifier(CapsuleSurfaceModifier(deboxed: deboxed, interactive: true))

            // Unified 3-action Liquid Glass capsule group
            HStack(spacing: 2) {
                ToolbarCapsuleIconButton(
                    symbol: appState.isWindowPinned ? "pin.fill" : "pin",
                    isActive: appState.isWindowPinned,
                    diameter: iconSize,
                    help: appState.isWindowPinned ? "取消固定面板" : "固定面板不随失焦收起"
                ) {
                    appState.isWindowPinned.toggle()
                }

                ToolbarCapsuleIconButton(
                    symbol: appState.layoutStyle == .list ? "square.grid.2x2" : "list.bullet",
                    isActive: appState.layoutStyle == .grid,
                    diameter: iconSize,
                    help: "切换列表 / 双列网格布局"
                ) {
                    appState.layoutStyle = appState.layoutStyle == .list ? .grid : .list
                }

                ToolbarCapsuleIconButton(
                    symbol: "slider.horizontal.3",
                    isActive: false,
                    diameter: iconSize,
                    help: "偏好设置"
                ) {
                    withAnimation(.snappy(duration: 0.2)) {
                        appState.isShowingSettings = true
                    }
                }
            }
            .padding(.horizontal, 5)
            .frame(height: controlHeight)
            .modifier(CapsuleSurfaceModifier(deboxed: deboxed, interactive: true))
        }
    }

    private var mainContentIsland: some View {
        VStack(spacing: 0) {
            filterStrip
            Divider().opacity(0.18)
            historyListBody
            Divider().opacity(0.16)
            bottomActionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(IslandSurfaceModifier(enabled: deboxed, cornerRadius: FloatingGlassPanel.islandCornerRadius))
    }

    private var filterStrip: some View {
        HStack(spacing: 2) {
            ForEach(ClipFilter.allCases) { filter in
                let active = appState.activeFilter == filter
                Button {
                    appState.activeFilter = filter
                } label: {
                    Text(filter.title)
                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .contentShape(Capsule())
                        .background {
                            if active {
                                Capsule()
                                    .fill(Color.primary.opacity(0.13))
                                    .overlay(
                                        Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                                    )
                            }
                        }
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    appState.favoritesOnly.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: appState.favoritesOnly ? "star.fill" : "star")
                        .font(.system(size: 10.5))
                        .foregroundStyle(appState.favoritesOnly ? .yellow : .secondary)
                    Text("收藏")
                        .font(.system(size: 11.5, weight: appState.favoritesOnly ? .semibold : .medium))
                        .foregroundStyle(appState.favoritesOnly ? Color.primary : Color.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .contentShape(Capsule())
                .background {
                    if appState.favoritesOnly {
                        Capsule()
                            .fill(Color.yellow.opacity(0.18))
                            .overlay(
                                Capsule().strokeBorder(Color.yellow.opacity(0.32), lineWidth: 0.5)
                            )
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var historyListBody: some View {
        let selectedIDValue = appState.selectedItem?.id
        return Group {
            if appState.items.isEmpty {
                ContentUnavailableView(
                    appState.searchQuery.isEmpty ? "剪贴板历史为空" : "没有匹配的记录",
                    systemImage: appState.searchQuery.isEmpty ? "clipboard" : "magnifyingglass",
                    description: Text(appState.searchQuery.isEmpty ? "复制任意文本、图片、颜色或文件后将自动出现在这里" : "尝试清除搜索词或切换上方分类")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        if appState.layoutStyle == .list {
                            LazyVStack(spacing: 2) {
                                clipCardRows(selectedIDValue: selectedIDValue, compactGrid: false)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                spacing: 8
                            ) {
                                clipCardRows(selectedIDValue: selectedIDValue, compactGrid: true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        }
                    }
                    .onChange(of: appState.selectedID) { _, newID in
                        if let newID {
                            proxy.scrollTo(newID)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func clipCardRows(selectedIDValue: Int64?, compactGrid: Bool) -> some View {
        ForEach(Array(appState.items.enumerated()), id: \.element.id) { idx, item in
            ClipCardView(
                item: item,
                index: idx,
                isSelected: selectedIDValue == item.id,
                compactGrid: compactGrid,
                database: appState.database,
                onConfirm: { plainOnly in appState.confirmSelection(asPlainTextOnly: plainOnly, indexOverride: idx) },
                onTogglePin: { appState.togglePin(item) },
                onToggleFavorite: { appState.toggleFavorite(item) },
                onDelete: { appState.deleteSelectedOrItem(item) }
            )
            .id(item.id)
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                if appState.isRecordingPaused {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 6, height: 6)
                    Text("监听已暂停")
                } else {
                    Text("\(appState.items.count) 条")
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)

            Spacer()

            footerHint(key: "↵", label: "粘贴")
            footerHint(key: "⇧↵", label: "纯文本")
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    appState.isPreviewOpen.toggle()
                }
            } label: {
                footerHint(key: "␣", label: appState.isPreviewOpen ? "收起" : "预览")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
    }

    private func footerHint(key: String, label: String) -> some View {
        HStack(spacing: 4) {
            KeyCapBadge(label: key)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func searchOptionToggle(label: String, isOn: Binding<Bool>, help: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: isOn.wrappedValue ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isOn.wrappedValue ? Color.primary : Color.secondary.opacity(0.85))
                .padding(.horizontal, 5)
                .padding(.vertical, 2.5)
                .contentShape(Capsule())
                .background(
                    Capsule()
                        .fill(isOn.wrappedValue ? Color.primary.opacity(0.15) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct ToolbarCapsuleIconButton: View {
    let symbol: String
    let isActive: Bool
    let diameter: CGFloat
    let help: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary.opacity(0.88))
                .frame(width: diameter, height: diameter)
                .background(
                    Circle().fill(
                        isActive
                            ? Color.accentColor.opacity(0.20)
                            : (isHovered ? Color.primary.opacity(0.10) : Color.clear)
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(help)
    }
}
