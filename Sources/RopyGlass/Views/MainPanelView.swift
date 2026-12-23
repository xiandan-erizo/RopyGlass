import AppKit
import SwiftUI

struct MainPanelView: View {
    @Bindable var appState: AppState
    @FocusState private var isSearchFocused: Bool
    @Namespace private var filterPillNamespace
    @State private var isSearchHovered = false
    @Environment(\.colorScheme) private var colorScheme

    private var deboxed: Bool {
        appState.useMultiIslandLayout
    }

    private var showSearchControls: Bool {
        !appState.searchQuery.isEmpty || appState.caseSensitive || appState.wholeWord || isSearchHovered
    }

    var body: some View {
        ZStack {
            // In Monolithic fallback mode, fill window with one NSGlassEffectView;
            // In Multi-Island mode (deboxed = true), keep root 100% transparent so desktop shows between floating islands.
            if !deboxed {
                WindowLiquidGlassBackdrop(style: appState.glassBackdropStyle, cornerRadius: FloatingGlassPanel.islandCornerRadius)
            }

            Group {
                if appState.isShowingSettings {
                    SettingsView(appState: appState) {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            appState.isShowingSettings = false
                        }
                    }
                    .modifier(
                        IslandSurfaceModifier(
                            enabled: deboxed,
                            cornerRadius: FloatingGlassPanel.islandCornerRadius,
                            glassStyle: appState.glassBackdropStyle
                        )
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else {
                    HStack(alignment: .center, spacing: deboxed ? FloatingGlassPanel.islandGap : 0) {
                        leftIslandColumn
                            .frame(
                                width: appState.isPreviewMounted ? FloatingGlassPanel.historyIslandWidth : nil
                            )
                            .frame(
                                maxWidth: appState.isPreviewMounted ? FloatingGlassPanel.historyIslandWidth : .infinity
                            )

                        if appState.isPreviewMounted {
                            if !deboxed {
                                Divider().opacity(0.28)
                            }
                            PreviewSlideoutView(appState: appState)
                                .scaleEffect(appState.isPreviewRevealed ? 1.0 : 0.945, anchor: .leading)
                                .offset(x: appState.isPreviewRevealed ? 0 : -12)
                                .opacity(appState.isPreviewRevealed ? 1.0 : 0.0)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.86), value: appState.isShowingSettings)
            .padding(deboxed ? FloatingGlassPanel.shadowMargin : 0)
        }
        .scaleEffect(appState.isPanelPresented ? 1.0 : 0.968, anchor: .top)
        .offset(y: appState.isPanelPresented ? 0 : -6)
        .opacity(appState.isPanelPresented ? 1.0 : 0.0)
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
            appState.isPreviewOpen.toggle()
            return .handled
        }
        .onKeyPress(.escape) {
            if appState.pendingClearAction != nil {
                appState.pendingClearAction = nil
                return .handled
            }
            if appState.isShowingSettings {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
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
                appState.isPreviewOpen = false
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
                    .foregroundStyle(isSearchFocused ? Color.primary.opacity(0.75) : Color.secondary)
                    .animation(.easeOut(duration: 0.16), value: isSearchFocused)

                TextField("搜索剪贴板…", text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isSearchFocused)
                    .onSubmit {
                        isSearchFocused = false
                    }

                if !appState.searchQuery.isEmpty {
                    Button {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                            appState.searchQuery = ""
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.86))
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
                }

                if showSearchControls {
                    HStack(spacing: 2) {
                        searchOptionToggle(label: "Aa", isOn: $appState.caseSensitive, help: "区分大小写")
                        searchOptionToggle(label: "ab", isOn: $appState.wholeWord, help: "全词匹配")
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.86, anchor: .trailing)))
                } else if !isSearchFocused {
                    KeyCapBadge(label: "/")
                        .opacity(0.65)
                        .transition(.opacity)
                }
            }
            .animation(.spring(response: 0.24, dampingFraction: 0.84), value: showSearchControls)
            .animation(.spring(response: 0.22, dampingFraction: 0.84), value: appState.searchQuery.isEmpty)
            .animation(.easeOut(duration: 0.16), value: isSearchFocused)
            .padding(.horizontal, 12)
            .frame(height: controlHeight)
            .modifier(
                CapsuleSurfaceModifier(
                    deboxed: deboxed,
                    interactive: true,
                    clearStyle: appState.useClearGlassStyle
                )
            )
            .onHover { hovering in
                isSearchHovered = hovering
            }

            // Unified 3-action Liquid Glass capsule group
            HStack(spacing: 2) {
                ToolbarCapsuleIconButton(
                    symbol: appState.isWindowPinned ? "pin.fill" : "pin",
                    isActive: appState.isWindowPinned,
                    diameter: iconSize,
                    help: appState.isWindowPinned ? "取消固定面板" : "固定面板不随失焦收起"
                ) {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                        appState.isWindowPinned.toggle()
                    }
                }

                ToolbarCapsuleIconButton(
                    symbol: appState.layoutStyle == .list ? "square.grid.2x2" : "list.bullet",
                    isActive: appState.layoutStyle == .grid,
                    diameter: iconSize,
                    help: "切换列表 / 双列网格布局"
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        appState.layoutStyle = appState.layoutStyle == .list ? .grid : .list
                    }
                }

                ToolbarCapsuleIconButton(
                    symbol: "slider.horizontal.3",
                    isActive: false,
                    diameter: iconSize,
                    help: "偏好设置"
                ) {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        appState.isShowingSettings = true
                    }
                }
            }
            .padding(.horizontal, 5)
            .frame(height: controlHeight)
            .modifier(
                CapsuleSurfaceModifier(
                    deboxed: deboxed,
                    interactive: true,
                    clearStyle: appState.useClearGlassStyle
                )
            )
        }
    }

    private var mainContentIsland: some View {
        VStack(spacing: 0) {
            filterStrip
            historyListBody
            bottomActionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(
            IslandSurfaceModifier(
                enabled: deboxed,
                cornerRadius: FloatingGlassPanel.islandCornerRadius,
                glassStyle: appState.glassBackdropStyle
            )
        )
    }

    private var filterStrip: some View {
        HStack(spacing: 2) {
            ForEach(ClipFilter.allCases) { filter in
                let active = appState.activeFilter == filter
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                        appState.activeFilter = filter
                    }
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
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.095))
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.48),
                                                lineWidth: 0.5
                                            )
                                    )
                                    .matchedGeometryEffect(id: "activeFilterPill", in: filterPillNamespace)
                            }
                        }
                }
                .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.95))
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                    appState.favoritesOnly.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: appState.favoritesOnly ? "star.fill" : "star")
                        .font(.system(size: 10.5))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: appState.favoritesOnly)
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
                            .fill(Color.yellow.opacity(colorScheme == .dark ? 0.18 : 0.22))
                            .overlay(
                                Capsule().strokeBorder(Color.yellow.opacity(0.34), lineWidth: 0.5)
                            )
                    }
                }
            }
            .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.94))
        }
        .padding(.horizontal, 10)
        .padding(.top, 9)
        .padding(.bottom, 5)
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
                            .padding(.vertical, 10)
                            .transition(.opacity)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                                spacing: 8
                            ) {
                                clipCardRows(selectedIDValue: selectedIDValue, compactGrid: true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .transition(.opacity)
                        }
                    }
                    .mask(
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                .frame(height: 10)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 12)
                        }
                    )
                    .onChange(of: appState.selectedID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.14)) {
                                proxy.scrollTo(newID)
                            }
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
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.16), value: appState.items.count)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)

            Spacer()

            footerHint(key: "↵", label: "粘贴")
            footerHint(key: "⇧↵", label: "纯文本")
            Button {
                appState.isPreviewOpen.toggle()
            } label: {
                footerHint(key: "␣", label: appState.isPreviewOpen ? "收起" : "预览", highlighted: appState.isPreviewOpen)
            }
            .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.94))
        }
        .padding(.horizontal, 13)
        .padding(.top, 5)
        .padding(.bottom, 9)
    }

    private func footerHint(key: String, label: String, highlighted: Bool = false) -> some View {
        HStack(spacing: 4) {
            KeyCapBadge(label: key, prominent: highlighted)
            Text(label)
                .font(.system(size: 11, weight: highlighted ? .medium : .regular))
                .foregroundStyle(highlighted ? Color.primary.opacity(0.9) : Color.secondary)
        }
    }

    private func searchOptionToggle(label: String, isOn: Binding<Bool>, help: String) -> some View {
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                isOn.wrappedValue.toggle()
            }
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
        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.90))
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
                .contentTransition(.symbolEffect(.replace))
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
        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.88))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(help)
    }
}
