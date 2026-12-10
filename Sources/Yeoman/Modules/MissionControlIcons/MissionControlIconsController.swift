import AppKit
import ApplicationServices
import Combine
import Foundation

// MARK: - Click-Through Per-Screen Overlay Panel

private final class MissionControlOverlayPanel: NSPanel {
    init(screenFrame: NSRect) {
        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let hostView = NSView(frame: NSRect(origin: .zero, size: screenFrame.size))
        hostView.wantsLayer = true
        contentView = hostView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Native Badge View (iPhone App Switcher Style)

private final class MissionControlBadgeView: NSView {
    init(
        icon: NSImage,
        appName: String,
        windowTitle: String,
        badgeSize: MissionControlBadgeSize,
        showAppName: Bool,
        showWindowTitle: Bool,
        maxWidth: CGFloat
    ) {
        let iconDim = badgeSize.iconDimension
        let showText = showAppName || (showWindowTitle && !windowTitle.isEmpty)

        let titleLine = showAppName ? appName : ""
        let subtitleLine = (showWindowTitle && !windowTitle.isEmpty && windowTitle != titleLine) ? windowTitle : ""
        let hasSubtitle = !subtitleLine.isEmpty

        let primaryFont = NSFont.systemFont(ofSize: badgeSize == .compact ? 11 : 12, weight: .semibold)
        let secondaryFont = NSFont.systemFont(ofSize: badgeSize == .compact ? 10 : 10.5, weight: .regular)

        var textWidth: CGFloat = 0
        if showText {
            if !titleLine.isEmpty {
                let w = ceil((titleLine as NSString).size(withAttributes: [.font: primaryFont]).width)
                textWidth = max(textWidth, w)
            }
            if hasSubtitle {
                let w = ceil((subtitleLine as NSString).size(withAttributes: [.font: secondaryFont]).width)
                textWidth = max(textWidth, w)
            }
        }

        let horizontalPad: CGFloat = showText ? 8 : 0
        let iconToTextGap: CGFloat = showText ? 6 : 0
        let textVerticalPad: CGFloat = hasSubtitle ? 8 : 6
        let height: CGFloat = showText ? max(badgeSize.pillHeight, (hasSubtitle ? 34 : 26) + textVerticalPad * 0.25) : iconDim
        let rawWidth: CGFloat = showText
            ? (horizontalPad + iconDim + iconToTextGap + textWidth + horizontalPad)
            : iconDim
        let totalWidth = min(max(iconDim, rawWidth), max(iconDim, maxWidth))

        super.init(frame: NSRect(x: 0, y: 0, width: totalWidth, height: height))
        wantsLayer = true

        if showText {
            layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.82).cgColor
            layer?.cornerRadius = min(height * 0.5, 11)
            layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            layer?.borderWidth = 0.75
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.42
            layer?.shadowRadius = 7
            layer?.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.50
            layer?.shadowRadius = 5
            layer?.shadowOffset = CGSize(width: 0, height: -2)
        }

        let iconX = showText ? horizontalPad : 0
        let iconY = (height - iconDim) * 0.5
        let imageView = NSImageView(frame: NSRect(x: iconX, y: iconY, width: iconDim, height: iconDim))
        imageView.image = icon
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = iconDim * 0.22
        imageView.layer?.masksToBounds = true
        addSubview(imageView)

        if showText {
            let labelX = horizontalPad + iconDim + iconToTextGap
            let availTextWidth = max(12, totalWidth - labelX - horizontalPad)

            if !titleLine.isEmpty && hasSubtitle {
                let primaryField = makeLabel(titleLine, font: primaryFont, color: .white)
                primaryField.frame = NSRect(x: labelX, y: height * 0.5 - 1, width: availTextWidth, height: 15)
                addSubview(primaryField)

                let secondaryField = makeLabel(subtitleLine, font: secondaryFont, color: NSColor.white.withAlphaComponent(0.76))
                secondaryField.frame = NSRect(x: labelX, y: height * 0.5 - 15, width: availTextWidth, height: 13)
                addSubview(secondaryField)
            } else {
                let text = !titleLine.isEmpty ? titleLine : subtitleLine
                let lineHeight: CGFloat = 15
                let label = makeLabel(text, font: primaryFont, color: .white)
                label.frame = NSRect(x: labelX, y: (height - lineHeight) * 0.5, width: availTextWidth, height: lineHeight)
                addSubview(label)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.isBezeled = false
        return field
    }
}

// MARK: - App Icon Cache (Main Thread Only)

private final class MissionControlAppIconCache {
    static let shared = MissionControlAppIconCache()
    private var cache: [pid_t: NSImage] = [:]
    private let maxEntries = 128

    func icon(for pid: pid_t, bundlePath: String?) -> NSImage {
        if let existing = cache[pid] {
            return existing
        }
        let img: NSImage
        if let bundlePath {
            img = NSWorkspace.shared.icon(forFile: bundlePath)
        } else if let app = NSRunningApplication(processIdentifier: pid), let appIcon = app.icon {
            img = appIcon
        } else {
            img = NSWorkspace.shared.icon(for: .application)
        }
        if cache.count >= maxEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[pid] = img
        return img
    }

    func clear() {
        cache.removeAll()
    }
}

// MARK: - Controller

public final class MissionControlIconsController: NSObject, ObservableObject {
    public static let shared = MissionControlIconsController()

    private static let dockBundleID = "com.apple.dock"
    private static let dockMessagingTimeout: Float = 0.25
    private static let appMessagingTimeout: Float = 0.12
    private static let maxAXDepth = 12
    private static let maxAXNodes = 512
    private static let maxAppsToInspect = 64
    private static let maxWindowsPerApp = 32
    private static let idlePollInterval: TimeInterval = 0.18
    private static let activeAnimPollInterval: TimeInterval = 0.05
    private static let activeSettledPollInterval: TimeInterval = 0.16

    @Published public private(set) var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published public private(set) var isMissionControlActive: Bool = false

    // Display settings updated on main thread, read during overlay rendering on main thread.
    public var placement: MissionControlBadgePlacement = .aboveTopLeft {
        didSet { refreshDisplayedBadgesOnMainIfActive() }
    }
    public var badgeSize: MissionControlBadgeSize = .standard {
        didSet { refreshDisplayedBadgesOnMainIfActive() }
    }
    public var showAppName: Bool = true {
        didSet { refreshDisplayedBadgesOnMainIfActive() }
    }
    public var showWindowTitle: Bool = false {
        didSet { refreshDisplayedBadgesOnMainIfActive() }
    }

    private let axQueue = DispatchQueue(label: "de.trst.yeoman.missioncontrol.ax", qos: .userInteractive)

    // State exclusively accessed on `axQueue`.
    private var moduleGeneration: UInt64 = 0
    private var sessionGeneration: UInt64 = 0
    private var isStarted = false
    private var pollTimer: DispatchSourceTimer?
    private var currentPollInterval: TimeInterval = 0
    private var dockPID: pid_t = 0
    private var dockElement: AXUIElement?
    private var wasMissionControlOpen = false
    private var cachedCandidates: [MissionControlWindowCandidate] = []
    private var cachedAppsByName: [String: MissionControlAppDescriptor] = [:]
    private var lastThumbnailCount = 0
    private var previousRects: [CGRect] = []

    // State exclusively accessed on main thread.
    private var panels: [MissionControlOverlayPanel] = []
    private var screenObserver: NSObjectProtocol?
    private var axObserver: AXObserver?
    private var observedDockPID: pid_t = 0
    private var latestBadges: [MissionControlResolvedBadge] = []
    private var latestSessionGeneration: UInt64 = 0
    private var lastRenderSignature: RenderSignature?

    private struct RenderSignature: Equatable {
        let badges: [MissionControlResolvedBadge]
        let placement: MissionControlBadgePlacement
        let badgeSize: MissionControlBadgeSize
        let showAppName: Bool
        let showWindowTitle: Bool
        let screenFrames: [CGRect]
    }

    private override init() {
        super.init()
    }

    // MARK: - Lifecycle

    public func start() {
        let trusted = AXIsProcessTrusted()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isAccessibilityTrusted = trusted
            self.registerScreenObserverIfNeeded()
        }

        axQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isStarted else { return }
            self.isStarted = true
            self.moduleGeneration &+= 1
            let gen = self.moduleGeneration
            self.schedulePollTimerLocked(interval: Self.idlePollInterval, moduleGen: gen)
            self.evaluateLocked(moduleGen: gen)
        }
    }

    public func stop() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.unregisterScreenObserver()
            self.detachDockAXObserver()
            self.tearDownPanels()
            self.isMissionControlActive = false
        }

        axQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = false
            self.moduleGeneration &+= 1
            self.sessionGeneration &+= 1
            self.pollTimer?.cancel()
            self.pollTimer = nil
            self.currentPollInterval = 0
            self.wasMissionControlOpen = false
            self.dockElement = nil
            self.dockPID = 0
            self.cachedCandidates.removeAll()
            self.cachedAppsByName.removeAll()
            self.previousRects.removeAll()
        }
    }

    @discardableResult
    public func checkAccessibility(prompt: Bool = false) -> Bool {
        let trusted: Bool
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
        } else {
            trusted = AXIsProcessTrusted()
        }
        DispatchQueue.main.async { [weak self] in
            self?.isAccessibilityTrusted = trusted
        }
        return trusted
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
           NSWorkspace.shared.open(url) {
            return
        }
        let appURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    // MARK: - AX Polling & Event Handling (axQueue)

    private func schedulePollTimerLocked(interval: TimeInterval, moduleGen: UInt64) {
        guard isStarted, self.moduleGeneration == moduleGen else { return }
        if pollTimer != nil, abs(currentPollInterval - interval) < 0.005 {
            return
        }
        currentPollInterval = interval
        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: axQueue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            self?.evaluateLocked(moduleGen: moduleGen)
        }
        pollTimer = timer
        timer.resume()
    }

    private func triggerImmediateEvaluateFromObserver() {
        axQueue.async { [weak self] in
            guard let self, self.isStarted else { return }
            self.evaluateLocked(moduleGen: self.moduleGeneration)
        }
    }

    private func evaluateLocked(moduleGen: UInt64) {
        guard isStarted, self.moduleGeneration == moduleGen else { return }

        let trusted = AXIsProcessTrusted()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isAccessibilityTrusted != trusted {
                self.isAccessibilityTrusted = trusted
            }
        }
        guard trusted else {
            if wasMissionControlOpen {
                handleMissionControlClosedLocked(moduleGen: moduleGen)
            }
            return
        }

        guard let dockEl = resolveDockElementLocked() else {
            if wasMissionControlOpen {
                handleMissionControlClosedLocked(moduleGen: moduleGen)
            }
            return
        }

        guard let mcGroup = findMissionControlGroup(in: dockEl) else {
            if wasMissionControlOpen {
                handleMissionControlClosedLocked(moduleGen: moduleGen)
            }
            return
        }

        // Mission Control is active.
        if !wasMissionControlOpen {
            wasMissionControlOpen = true
            sessionGeneration &+= 1
            previousRects.removeAll()
            lastThumbnailCount = 0
            schedulePollTimerLocked(interval: Self.activeAnimPollInterval, moduleGen: moduleGen)
            DispatchQueue.main.async { [weak self] in
                self?.isMissionControlActive = true
            }
        }

        let currentSessionGen = sessionGeneration
        let thumbnails = collectThumbnails(in: mcGroup)
        guard isStarted, self.moduleGeneration == moduleGen else { return }

        if cachedCandidates.isEmpty || thumbnails.count != lastThumbnailCount {
            let (candidates, appsByName) = snapshotVisibleAppWindows()
            cachedCandidates = candidates
            cachedAppsByName = appsByName
            lastThumbnailCount = thumbnails.count
        }

        let badges = MissionControlMatcher.match(
            thumbnails: thumbnails,
            candidates: cachedCandidates,
            runningAppsByName: cachedAppsByName
        )

        let currentRects = thumbnails.map(\.frameQuartz)
        let stabilized = MissionControlBadgeLayout.thumbnailsStabilized(previous: previousRects, current: currentRects)
        previousRects = currentRects
        schedulePollTimerLocked(
            interval: stabilized ? Self.activeSettledPollInterval : Self.activeAnimPollInterval,
            moduleGen: moduleGen
        )

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyBadgesOnMain(badges, sessionGeneration: currentSessionGen)
        }
    }

    private func handleMissionControlClosedLocked(moduleGen: UInt64) {
        wasMissionControlOpen = false
        sessionGeneration &+= 1
        let closedGen = sessionGeneration
        cachedCandidates.removeAll()
        cachedAppsByName.removeAll()
        lastThumbnailCount = 0
        previousRects.removeAll()
        schedulePollTimerLocked(interval: Self.idlePollInterval, moduleGen: moduleGen)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isMissionControlActive = false
            self.latestBadges = []
            self.latestSessionGeneration = closedGen
            self.hidePanels()
        }
    }

    private func resolveDockElementLocked() -> AXUIElement? {
        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleID).first else {
            dockPID = 0
            dockElement = nil
            DispatchQueue.main.async { [weak self] in
                self?.detachDockAXObserver()
            }
            return nil
        }

        let pid = dockApp.processIdentifier
        if pid != dockPID || dockElement == nil {
            let el = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(el, Self.dockMessagingTimeout)
            dockPID = pid
            dockElement = el
            DispatchQueue.main.async { [weak self] in
                self?.attachDockAXObserver(pid: pid, dockElement: el)
            }
        }
        return dockElement
    }

    private func findMissionControlGroup(in dockElement: AXUIElement) -> AXUIElement? {
        let children = axChildren(dockElement)
        if let byID = children.first(where: { axString($0, kAXIdentifierAttribute) == "mc" }) {
            return byID
        }
        return children.first {
            axString($0, kAXRoleAttribute) == (kAXGroupRole as String)
                && axString($0, kAXTitleAttribute) == "Mission Control"
        }
    }

    private func collectThumbnails(in mcGroup: AXUIElement) -> [MissionControlThumbnail] {
        var out: [MissionControlThumbnail] = []
        var visitedNodes = 0
        collectThumbnailsRecursive(
            mcGroup,
            depth: 0,
            parentGroupTitle: nil,
            visitedNodes: &visitedNodes,
            into: &out
        )
        out.sort { a, b in
            if abs(a.frameQuartz.minY - b.frameQuartz.minY) > 4 {
                return a.frameQuartz.minY < b.frameQuartz.minY
            }
            return a.frameQuartz.minX < b.frameQuartz.minX
        }
        return out
    }

    private func collectThumbnailsRecursive(
        _ element: AXUIElement,
        depth: Int,
        parentGroupTitle: String?,
        visitedNodes: inout Int,
        into out: inout [MissionControlThumbnail]
    ) {
        guard depth < Self.maxAXDepth,
              visitedNodes < Self.maxAXNodes,
              out.count < MissionControlMatcher.maxResolvedBadges else { return }
        visitedNodes += 1

        let identifier = axString(element, kAXIdentifierAttribute)
        if let identifier, identifier.hasPrefix("mc.spaces") {
            return
        }

        let role = axString(element, kAXRoleAttribute)
        if role == (kAXButtonRole as String),
           let frame = axFrame(element),
           frame.width >= 24,
           frame.height >= 24 {
            let title = axString(element, kAXTitleAttribute)
                ?? axString(element, kAXDescriptionAttribute)
                ?? ""
            out.append(MissionControlThumbnail(
                title: title,
                frameQuartz: frame,
                identifier: identifier,
                parentGroupTitle: parentGroupTitle
            ))
            return
        }

        var nextParentTitle = parentGroupTitle
        if role == (kAXGroupRole as String) {
            if let groupTitle = axString(element, kAXTitleAttribute) ?? axString(element, kAXDescriptionAttribute),
               !groupTitle.isEmpty,
               identifier != "mc",
               !(identifier?.hasPrefix("mc.display") ?? false) {
                nextParentTitle = groupTitle
            }
        }

        for child in axChildren(element) {
            if visitedNodes >= Self.maxAXNodes || out.count >= MissionControlMatcher.maxResolvedBadges {
                break
            }
            collectThumbnailsRecursive(
                child,
                depth: depth + 1,
                parentGroupTitle: nextParentTitle,
                visitedNodes: &visitedNodes,
                into: &out
            )
        }
    }

    private func snapshotVisibleAppWindows() -> ([MissionControlWindowCandidate], [String: MissionControlAppDescriptor]) {
        let running = NSWorkspace.shared.runningApplications
        var candidates: [MissionControlWindowCandidate] = []
        var appsByName: [String: MissionControlAppDescriptor] = [:]

        var inspectedApps = 0
        for app in running {
            guard inspectedApps < Self.maxAppsToInspect else { break }
            guard app.activationPolicy != .prohibited,
                  let appName = app.localizedName,
                  !appName.isEmpty,
                  app.bundleIdentifier != Self.dockBundleID else { continue }
            inspectedApps += 1

            let pid = app.processIdentifier
            let bundlePath = app.bundleURL?.path
            appsByName[appName] = MissionControlAppDescriptor(pid: pid, appName: appName, bundlePath: bundlePath)

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, Self.appMessagingTimeout)

            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else { continue }

            for win in windows.prefix(Self.maxWindowsPerApp) {
                // Skip minimized windows because Mission Control only shows unminimized workspace windows.
                if let minimized = axBool(win, kAXMinimizedAttribute), minimized {
                    continue
                }
                guard let frame = axFrame(win), frame.width >= 40, frame.height >= 40 else {
                    continue
                }
                let winTitle = axString(win, kAXTitleAttribute) ?? ""
                candidates.append(MissionControlWindowCandidate(
                    pid: pid,
                    appName: appName,
                    bundleIdentifier: app.bundleIdentifier,
                    bundlePath: bundlePath,
                    windowTitle: winTitle,
                    frameQuartz: frame
                ))
            }
        }

        return (candidates, appsByName)
    }

    // MARK: - AXObserver (Main Thread)

    private func attachDockAXObserver(pid: pid_t, dockElement: AXUIElement) {
        if observedDockPID == pid, axObserver != nil { return }
        detachDockAXObserver()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let controller = Unmanaged<MissionControlIconsController>.fromOpaque(refcon).takeUnretainedValue()
            controller.triggerImmediateEvaluateFromObserver()
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else {
            return
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let notifications = [
            kAXCreatedNotification,
            kAXUIElementDestroyedNotification,
            kAXLayoutChangedNotification,
            kAXFocusedUIElementChangedNotification,
        ]
        for notif in notifications {
            AXObserverAddNotification(observer, dockElement, notif as CFString, selfPtr)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        self.axObserver = observer
        self.observedDockPID = pid
    }

    private func detachDockAXObserver() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            axObserver = nil
        }
        observedDockPID = 0
    }

    // MARK: - Overlay Rendering (Main Thread)

    private func registerScreenObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.tearDownPanels()
        }
    }

    private func unregisterScreenObserver() {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
    }

    private func refreshDisplayedBadgesOnMainIfActive() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMissionControlActive else { return }
            self.applyBadgesOnMain(self.latestBadges, sessionGeneration: self.latestSessionGeneration)
        }
    }

    private func ensurePanelsMatchScreens() -> ([NSScreen], CGFloat) {
        let screens = NSScreen.screens
        let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
        let primaryHeight = primary?.frame.height ?? 0

        if panels.count != screens.count || zip(panels, screens).contains(where: { $0.frame != $1.frame }) {
            tearDownPanels()
            panels = screens.map { MissionControlOverlayPanel(screenFrame: $0.frame) }
        }
        return (screens, primaryHeight)
    }

    private func applyBadgesOnMain(_ badges: [MissionControlResolvedBadge], sessionGeneration: UInt64) {
        guard sessionGeneration >= latestSessionGeneration else { return }
        guard isMissionControlActive || !badges.isEmpty else {
            hidePanels()
            return
        }

        latestSessionGeneration = sessionGeneration
        latestBadges = badges

        let (screens, primaryHeight) = ensurePanelsMatchScreens()
        guard !screens.isEmpty, primaryHeight > 0 else { return }

        let screenFrames = screens.map(\.frame)
        let signature = RenderSignature(
            badges: badges,
            placement: placement,
            badgeSize: badgeSize,
            showAppName: showAppName,
            showWindowTitle: showWindowTitle,
            screenFrames: screenFrames
        )
        if lastRenderSignature == signature {
            for panel in panels { panel.orderFrontRegardless() }
            return
        }
        lastRenderSignature = signature

        for panel in panels {
            panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
        }

        for badge in badges {
            let thumbAppKit = MissionControlBadgeLayout.quartzToAppKit(badge.thumbnailFrameQuartz, primaryScreenHeight: primaryHeight)
            guard let screenIdx = MissionControlBadgeLayout.screenIndex(forAppKitRect: thumbAppKit, screenFrames: screenFrames),
                  screenIdx < panels.count else { continue }

            let screenFrame = screenFrames[screenIdx]
            let localThumb = CGRect(
                x: thumbAppKit.minX - screenFrame.minX,
                y: thumbAppKit.minY - screenFrame.minY,
                width: thumbAppKit.width,
                height: thumbAppKit.height
            )

            let icon = MissionControlAppIconCache.shared.icon(for: badge.pid, bundlePath: badge.bundlePath)
            let maxPillWidth = max(badgeSize.iconDimension, min(localThumb.width - 12, 220))
            let badgeView = MissionControlBadgeView(
                icon: icon,
                appName: badge.appName,
                windowTitle: badge.windowTitle,
                badgeSize: badgeSize,
                showAppName: showAppName,
                showWindowTitle: showWindowTitle,
                maxWidth: maxPillWidth
            )
            let targetFrame = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: localThumb,
                badgeSize: badgeView.frame.size,
                inScreenSize: screenFrame.size,
                placement: placement
            )
            badgeView.frame = targetFrame
            panels[screenIdx].contentView?.addSubview(badgeView)
        }

        for panel in panels {
            panel.orderFrontRegardless()
        }
    }

    private func hidePanels() {
        lastRenderSignature = nil
        for panel in panels {
            panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
            panel.orderOut(nil)
        }
        MissionControlAppIconCache.shared.clear()
    }

    private func tearDownPanels() {
        hidePanels()
        for panel in panels {
            panel.close()
        }
        panels.removeAll()
    }

    // MARK: - AX Attribute Helpers

    private func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else {
            return []
        }
        return value as? [AXUIElement] ?? []
    }

    private func axString(_ element: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func axBool(_ element: AXUIElement, _ attr: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else {
            return nil
        }
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    private func axFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = sizeRef, CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
