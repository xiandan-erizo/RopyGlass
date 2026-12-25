import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var appState: AppState
    let onBack: () -> Void
    @State private var launchAtLogin: Bool = false

    static func appName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }

    static func runningApps(excluding ignored: Set<String>) -> [(String, String)] {
        var seen: Set<String> = []
        return NSWorkspace.shared.runningApplications
            .compactMap { app -> (String, String)? in
                guard app.activationPolicy == .regular,
                      let id = app.bundleIdentifier,
                      !ignored.contains(id),
                      seen.insert(id).inserted else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    private func chooseApp() {
        appState.suppressAutoHide = true
        defer {
            appState.suppressAutoHide = false
            appState.onRequestFocusPanel?()
        }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowsMultipleSelection = true
        if p.runModal() == .OK {
            for url in p.urls {
                if let id = Bundle(url: url)?.bundleIdentifier { appState.ignoredBundleIDs.insert(id) }
            }
        }
    }

    private func row<C: View>(_ icon: String, _ title: String, @ViewBuilder trailing: () -> C) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            trailing()
        }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                ZStack {
                    Text("偏好设置")
                        .font(.system(size: 13, weight: .semibold))
                    HStack {
                        Button {
                            onBack()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("返回")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(TactileMicroButtonStyle(pressedScale: 0.94))
                        Spacer()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                    .padding(.horizontal, 12)

                Form {
                    Section("通用") {
                        row("keyboard", "呼出快捷键") {
                            HotKeyRecorderButton(combo: $appState.hotKey)
                        }
                        row("macwindow", "弹窗位置") {
                            Picker("", selection: $appState.panelPositionMode) {
                                Text("屏幕居中").tag(0)
                                Text("鼠标位置").tag(1)
                                Text("上次位置").tag(2)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                        row("menubar.rectangle", "菜单栏图标") {
                            Toggle("", isOn: $appState.showMenuBarIcon).labelsHidden()
                        }
                        row("power", "开机自动启动") {
                            Toggle("", isOn: $launchAtLogin).labelsHidden()
                                .onChange(of: launchAtLogin) { _, enabled in
                                    appState.setLaunchAtLogin(enabled)
                                }
                        }
                        if !appState.showMenuBarIcon {
                            Text("图标隐藏后，用快捷键或再次打开 App 呼出面板。")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }

                    Section("外观") {
                        row("square.on.square", "悬浮分岛布局") {
                            Toggle("", isOn: $appState.useMultiIslandLayout).labelsHidden()
                        }
                        row("sparkles", "玻璃质感") {
                            Picker("", selection: $appState.useClearGlassStyle) {
                                Text("标准").tag(false)
                                Text("清透").tag(true)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 112)
                        }
                    }

                    Section {
                        row("lock.shield", "完全磁盘访问权限") {
                            Button("打开系统设置…") {
                                appState.openFullDiskAccessSettings()
                            }
                            .controlSize(.small)
                        }
                    } header: {
                        Text("文件复制权限")
                    } footer: {
                        Text("复制「下载 / 桌面 / 文稿」及微信、飞书等应用目录中的文件时，macOS 要求剪贴板工具具备读取权限，否则系统会拦截剪贴板里的文件链接。")
                    }

                    Section {
                        ForEach(appState.ignoredBundleIDs.sorted(), id: \.self) { id in
                            HStack(spacing: 10) {
                                if let icon = AppIconCache.shared.icon(forBundleID: id) {
                                    Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                                } else {
                                    Image(systemName: "app").frame(width: 20, height: 20)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(Self.appName(id))
                                    Text(id).font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    appState.ignoredBundleIDs.remove(id)
                                } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("移除")
                            }
                        }
                        HStack {
                            Menu {
                                Button("选择应用…") { chooseApp() }
                                Divider()
                                ForEach(Self.runningApps(excluding: appState.ignoredBundleIDs), id: \.0) { (id, name) in
                                    Button(name) { appState.ignoredBundleIDs.insert(id) }
                                }
                            } label: {
                                Label("添加应用", systemImage: "plus")
                            }
                            .menuStyle(.button)
                            .controlSize(.small)
                            .fixedSize()
                            Spacer()
                        }
                    } header: {
                        Text("忽略的应用")
                    } footer: {
                        Text("这些应用复制的内容不会被记录。1Password、Bitwarden、钥匙串等敏感内容已默认忽略。")
                    }

                    Section("历史记录") {
                        row("number", "普通记录保留上限") {
                            HStack(spacing: 6) {
                                Text("\(appState.maxRegularRecords) 条")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Stepper("", value: $appState.maxRegularRecords, in: 50...2000, step: 50)
                                    .labelsHidden()
                            }
                            .fixedSize()
                        }
                        row("pause.circle", "暂停记录") {
                            Toggle("", isOn: $appState.isRecordingPaused).labelsHidden()
                        }
                    }

                    Section {
                        row("trash", "清除数据") {
                            Menu("清除…") {
                                Button("清除普通历史（保留置顶与收藏）") {
                                    appState.pendingClearAction = .regular
                                }
                                Button("清除全部历史", role: .destructive) {
                                    appState.pendingClearAction = .all
                                }
                                Divider()
                                Button("忘记弹窗位置") { FloatingGlassPanel.clearSavedPosition() }
                            }
                            .menuStyle(.button)
                            .controlSize(.small)
                            .fixedSize()
                        }
                    } header: {
                        Text("数据")
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
            .allowsHitTesting(appState.pendingClearAction == nil)

            if let action = appState.pendingClearAction {
                clearConfirmationOverlay(for: action)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.snappy(duration: 0.18), value: appState.pendingClearAction)
        .onAppear {
            launchAtLogin = appState.launchAtLoginEnabled
        }
    }

    @ViewBuilder
    private func clearConfirmationOverlay(for action: ClearHistoryAction) -> some View {
        ZStack {
            Color.black.opacity(0.24)
                .contentShape(Rectangle())
                .onTapGesture {
                    appState.pendingClearAction = nil
                }

            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Text(action == .all ? "清除全部历史？" : "清除普通历史？")
                        .font(.system(size: 14, weight: .semibold))
                    Text(action == .all ? "包括置顶与收藏，此操作无法撤销。" : "置顶与收藏会保留，此操作无法撤销。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 10) {
                    Button {
                        appState.pendingClearAction = nil
                    } label: {
                        Text("取消")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button(role: .destructive) {
                        appState.clearHistory(action)
                    } label: {
                        Text("清除")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                }
            }
            .padding(18)
            .frame(width: 280)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                    .allowsHitTesting(false)
            )
            .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        }
    }
}


struct HotKeyRecorderButton: View {
    @Binding var combo: HotKeyCombo
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(recording ? "请按下新的快捷键…（Esc 取消）" : combo.display) {
                recording ? stop() : start()
            }
            .controlSize(.small)
            if combo != .default && !recording {
                Button("恢复默认") { combo = .default }
                    .controlSize(.small)
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        stop()
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            if let new = HotKeyCombo.from(event: event) {
                combo = new
                stop()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
