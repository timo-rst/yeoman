import AppKit
import Combine
import SwiftUI

public final class MissionControlIconsModule: NSObject, CustomizerModule, ObservableObject {
    public let id = "mission_control_icons"
    public let name = "Mission Control App-Icons"
    public let moduleDescription = "Zeigt in Mission Control oben links an jedem Fenster das App-Icon im Stil des iPhone App-Switchers."
    public let iconName = "rectangle.3.group"
    public let category = ModuleCategory.windowManagement

    private static let enabledKey = "mission_control_icons_is_enabled"
    private static let statusItemKey = "mission_control_icons_shows_status_item"
    private static let placementKey = "mission_control_icons_placement"
    private static let badgeSizeKey = "mission_control_icons_badge_size"
    private static let showAppNameKey = "mission_control_icons_show_app_name"
    private static let showWindowTitleKey = "mission_control_icons_show_window_title"

    @Published public var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                start()
            } else {
                stop()
            }
            ModuleManager.shared.objectWillChange.send()
            ModuleManager.shared.recreateAllStatusItems()
        }
    }

    @Published public var showsDedicatedStatusItem: Bool {
        didSet {
            UserDefaults.standard.set(showsDedicatedStatusItem, forKey: Self.statusItemKey)
            ModuleManager.shared.recreateAllStatusItems()
        }
    }

    @Published public var placement: MissionControlBadgePlacement {
        didSet {
            UserDefaults.standard.set(placement.rawValue, forKey: Self.placementKey)
            MissionControlIconsController.shared.placement = placement
        }
    }

    @Published public var badgeSize: MissionControlBadgeSize {
        didSet {
            UserDefaults.standard.set(badgeSize.rawValue, forKey: Self.badgeSizeKey)
            MissionControlIconsController.shared.badgeSize = badgeSize
        }
    }

    @Published public var showAppName: Bool {
        didSet {
            UserDefaults.standard.set(showAppName, forKey: Self.showAppNameKey)
            MissionControlIconsController.shared.showAppName = showAppName
        }
    }

    @Published public var showWindowTitle: Bool {
        didSet {
            UserDefaults.standard.set(showWindowTitle, forKey: Self.showWindowTitleKey)
            MissionControlIconsController.shared.showWindowTitle = showWindowTitle
        }
    }

    private var statusItem: NSStatusItem?

    public override init() {
        let defaults = UserDefaults.standard
        self.isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        self.showsDedicatedStatusItem = defaults.object(forKey: Self.statusItemKey) as? Bool ?? false

        if let rawPlacement = defaults.string(forKey: Self.placementKey),
           let parsed = MissionControlBadgePlacement(rawValue: rawPlacement) {
            self.placement = parsed
        } else {
            self.placement = .aboveTopLeft
        }

        if let rawSize = defaults.string(forKey: Self.badgeSizeKey),
           let parsed = MissionControlBadgeSize(rawValue: rawSize) {
            self.badgeSize = parsed
        } else {
            self.badgeSize = .standard
        }

        self.showAppName = defaults.object(forKey: Self.showAppNameKey) as? Bool ?? true
        self.showWindowTitle = defaults.object(forKey: Self.showWindowTitleKey) as? Bool ?? false

        super.init()

        let controller = MissionControlIconsController.shared
        controller.placement = placement
        controller.badgeSize = badgeSize
        controller.showAppName = showAppName
        controller.showWindowTitle = showWindowTitle
    }

    public func start() {
        guard isEnabled else { return }
        let controller = MissionControlIconsController.shared
        controller.placement = placement
        controller.badgeSize = badgeSize
        controller.showAppName = showAppName
        controller.showWindowTitle = showWindowTitle
        controller.start()
        updateStatusItemVisibility()
    }

    public func stop() {
        MissionControlIconsController.shared.stop()
        removeStatusItem()
    }

    public func updateStatusItemVisibility() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isEnabled && self.showsDedicatedStatusItem {
                self.setupStatusItem()
            } else {
                self.removeStatusItem()
            }
        }
    }

    public func setupStatusItem() {
        guard statusItem == nil else { return }
        guard isEnabled && showsDedicatedStatusItem else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: iconName, accessibilityDescription: l10n("mission_control_icons.title"))
            img?.isTemplate = true
            button.image = img
            button.toolTip = l10n("mission_control_icons.title")
        }
        self.statusItem = item
        rebuildMenu()
    }

    public func removeStatusItem() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()
        let titleItem = NSMenuItem(title: l10n("mission_control_icons.title"), action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)
        menu.addItem(NSMenuItem.separator())
        let settingsItem = NSMenuItem(title: l10n("menu.settings"), action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        statusItem?.menu = menu
    }

    @objc private func openSettings() {
        StatusItemController.shared.openSettingsWindow()
    }

    public func settingsView() -> AnyView {
        AnyView(MissionControlIconsSettingsView(module: self))
    }
}

// MARK: - Settings UI & Live Visual Preview

public struct MissionControlIconsSettingsView: View {
    @ObservedObject var module: MissionControlIconsModule
    @ObservedObject var controller = MissionControlIconsController.shared
    @ObservedObject var l10nObj = LocalizationManager.shared

    public init(module: MissionControlIconsModule) {
        self.module = module
    }

    public var body: some View {
        VStack(spacing: 0) {
            ModuleHeaderView(
                title: l10n("mission_control_icons.title"),
                subtitle: l10n("mission_control_icons.subtitle"),
                icon: module.iconName,
                isEnabled: $module.isEnabled
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !controller.isAccessibilityTrusted {
                        accessibilityBanner
                    }

                    previewCard
                    appearanceCard
                    menuBarCard
                }
                .padding(20)
            }
        }
        .onAppear {
            controller.checkAccessibility(prompt: false)
        }
    }

    private var accessibilityBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundColor(.orange)

                VStack(alignment: .leading, spacing: 3) {
                    Text(l10n("mission_control_icons.permission_required"))
                        .fontWeight(.medium)
                    Text(l10n("mission_control_icons.permission_description"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button(l10n("scroll_reverser.check_again")) {
                        controller.checkAccessibility(prompt: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(l10n("scroll_reverser.open_settings")) {
                        controller.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Divider()

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(l10n("scroll_reverser.permission_hint"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.12)))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(l10n("mission_control_icons.preview_title"))
                    .font(.headline)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(controller.isAccessibilityTrusted ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(controller.isAccessibilityTrusted ? l10n("mission_control_icons.status_ready") : l10n("mission_control_icons.status_needs_ax"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.10, green: 0.14, blue: 0.24), Color(red: 0.16, green: 0.18, blue: 0.28)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                HStack(spacing: 28) {
                    PreviewWindowThumbnail(
                        symbolName: "safari",
                        accent: .blue,
                        appName: "Safari",
                        windowTitle: "GitHub — yeoman",
                        placement: module.placement,
                        badgeSize: module.badgeSize,
                        showAppName: module.showAppName,
                        showWindowTitle: module.showWindowTitle
                    )

                    PreviewWindowThumbnail(
                        symbolName: "terminal.fill",
                        accent: .green,
                        appName: "Terminal",
                        windowTitle: "zsh — swift run",
                        placement: module.placement,
                        badgeSize: module.badgeSize,
                        showAppName: module.showAppName,
                        showWindowTitle: module.showWindowTitle
                    )
                }
                .padding(.vertical, 22)
                .padding(.horizontal, 20)
            }
            .frame(height: 175)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n("mission_control_icons.appearance_title"))
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n("mission_control_icons.placement_label"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Picker("", selection: $module.placement) {
                    ForEach(MissionControlBadgePlacement.allCases) { p in
                        Text(p.localizedTitle).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(l10n("mission_control_icons.size_label"))
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Picker("", selection: $module.badgeSize) {
                    ForEach(MissionControlBadgeSize.allCases) { s in
                        Text(s.localizedTitle).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Divider()

            Toggle(l10n("mission_control_icons.show_app_name"), isOn: $module.showAppName)
            Toggle(l10n("mission_control_icons.show_window_title"), isOn: $module.showWindowTitle)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var menuBarCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(l10n("mission_control_icons.show_status_item"), isOn: $module.showsDedicatedStatusItem)
            Text(l10n("mission_control_icons.how_it_works_note"))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

private struct PreviewWindowThumbnail: View {
    let symbolName: String
    let accent: Color
    let appName: String
    let windowTitle: String
    let placement: MissionControlBadgePlacement
    let badgeSize: MissionControlBadgeSize
    let showAppName: Bool
    let showWindowTitle: Bool

    var body: some View {
        let showText = showAppName || showWindowTitle
        let badge = PreviewBadgePill(
            symbolName: symbolName,
            accent: accent,
            appName: appName,
            windowTitle: windowTitle,
            iconDim: min(26, badgeSize.iconDimension * 0.85),
            showAppName: showAppName,
            showWindowTitle: showWindowTitle
        )

        VStack(alignment: .leading, spacing: 6) {
            if placement == .aboveTopLeft {
                badge
                    .padding(.leading, 2)
            }

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .overlay(
                        VStack(spacing: 6) {
                            HStack(spacing: 4) {
                                Circle().fill(Color.red.opacity(0.8)).frame(width: 6, height: 6)
                                Circle().fill(Color.yellow.opacity(0.8)).frame(width: 6, height: 6)
                                Circle().fill(Color.green.opacity(0.8)).frame(width: 6, height: 6)
                                Spacer()
                            }
                            .padding(.top, 8)
                            .padding(.horizontal, 10)
                            RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)).frame(height: 10).padding(.horizontal, 10)
                            RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.05)).frame(height: 10).padding(.horizontal, 10)
                            Spacer()
                        }
                    )
                    .frame(width: 190, height: showText ? 96 : 104)

                if placement == .insideTopLeft {
                    badge
                        .padding(7)
                }
            }
        }
    }
}

private struct PreviewBadgePill: View {
    let symbolName: String
    let accent: Color
    let appName: String
    let windowTitle: String
    let iconDim: CGFloat
    let showAppName: Bool
    let showWindowTitle: Bool

    var body: some View {
        let showText = showAppName || showWindowTitle
        HStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: iconDim * 0.24, style: .continuous)
                    .fill(accent.gradient)
                    .frame(width: iconDim, height: iconDim)
                Image(systemName: symbolName)
                    .font(.system(size: iconDim * 0.54, weight: .semibold))
                    .foregroundColor(.white)
            }

            if showText {
                VStack(alignment: .leading, spacing: 0) {
                    if showAppName {
                        Text(appName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    if showWindowTitle {
                        Text(windowTitle)
                            .font(.system(size: 9.5))
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, showText ? 7 : 0)
        .padding(.vertical, showText ? 4 : 0)
        .background(
            Group {
                if showText {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black.opacity(0.78))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                        )
                }
            }
        )
        .shadow(color: .black.opacity(0.42), radius: 4, y: 2)
    }
}
