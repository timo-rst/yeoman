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

// MARK: - Pure Icon Badge View (iPhone App Switcher Style)

private final class MissionControlBadgeView: NSView {
    init(icon: NSImage, iconDimension: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: iconDimension, height: iconDimension))
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.48
        layer?.shadowRadius = 4.5
        layer?.shadowOffset = CGSize(width: 0, height: -1.5)

        let imageView = NSImageView(frame: NSRect(x: 0, y: 0, width: iconDimension, height: iconDimension))
        imageView.image = icon
        imageView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - App Icon Cache (Main Thread Only)

private final class MissionControlAppIconCache {
    static let shared = MissionControlAppIconCache()
    private var cache: [String: NSImage] = [:]
    private let maxEntries = 128

    func icon(for pid: pid_t, bundlePath: String?) -> NSImage {
        let key = "\(pid):\(bundlePath ?? "")"
        if let existing = cache[key] {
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
        cache[key] = img
        return img
    }

    func clear() {
        cache.removeAll()
    }
}

// MARK: - Parallel Window Snapshot Collector

private final class SnapshotCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var candidates: [MissionControlWindowCandidate] = []
    private var axWindowPIDs: Set<pid_t> = []

    func record(pid: pid_t, appCandidates: [MissionControlWindowCandidate], hasAXWindows: Bool) {
        lock.lock()
        if !appCandidates.isEmpty {
            candidates.append(contentsOf: appCandidates)
        }
        if hasAXWindows {
            axWindowPIDs.insert(pid)
        }
        lock.unlock()
    }

    func drain() -> ([MissionControlWindowCandidate], Set<pid_t>) {
        lock.lock()
        let outCandidates = candidates
        let outPIDs = axWindowPIDs
        lock.unlock()
        return (outCandidates, outPIDs)
    }
}

// MARK: - Controller

public final class MissionControlIconsController: NSObject, ObservableObject {
    public static let shared = MissionControlIconsController()

    private static let dockBundleID = "com.apple.dock"
    private static let dockMessagingTimeout: Float = 0.10
    private static let appMessagingTimeout: Float = 0.05
    private static let snapshotDeadlineSeconds: TimeInterval = 0.10
    private static let maxAXDepth = 12
    private static let maxAXNodes = 512
    private static let maxAppsToInspect = 32
    private static let maxWindowsPerApp = 24
    private static let idlePollInterval: TimeInterval = 0.08
    private static let activeAnimPollInterval: TimeInterval = 0.033
    private static let activeSettledPollInterval: TimeInterval = 0.06

    private static let dockThumbnailAttributes: [String] = [
        kAXIdentifierAttribute,
        kAXRoleAttribute,
        kAXTitleAttribute,
        kAXDescriptionAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXChildrenAttribute,
    ]

    private static let appWindowAttributes: [String] = [
        kAXMinimizedAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXTitleAttribute,
    ]

    @Published public private(set) var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published public private(set) var isMissionControlActive: Bool = false

    // Display settings updated on main thread, read during overlay rendering on main thread.
    public var placement: MissionControlBadgePlacement = .aboveTopLeft {
        didSet { refreshDisplayedBadgesOnMainIfActive() }
    }
    public var badgeSize: MissionControlBadgeSize = .standard {
        didSet { refreshDisplayedBadgesOnMainIfActive() }
    }

    private let axQueue = DispatchQueue(label: "de.trst.yeoman.missioncontrol.ax", qos: .userInteractive)
    private let snapshotWorkerQueue = DispatchQueue(
        label: "de.trst.yeoman.missioncontrol.snapshot",
        qos: .userInteractive,
        attributes: .concurrent
    )
    private let observerCoalesceLock = NSLock()
    private var pendingObserverEvaluate = false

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
    private var sessionGate = MissionControlSessionGate()
    private var lastRenderSignature: RenderSignature?

    private struct RenderSignature: Equatable {
        let badges: [MissionControlResolvedBadge]
        let placement: MissionControlBadgePlacement
        let badgeSize: MissionControlBadgeSize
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
        observerCoalesceLock.lock()
        pendingObserverEvaluate = false
        observerCoalesceLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.unregisterScreenObserver()
            self.detachDockAXObserver()
            self.sessionGate.endSession(generation: self.sessionGate.activeGeneration)
            self.isMissionControlActive = false
            self.latestBadges = []
            self.tearDownPanels()
        }

        axQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = false
            self.moduleGeneration &+= 1
            self.sessionGeneration &+= 1
            let closedGen = self.sessionGeneration
            self.pollTimer?.cancel()
            self.pollTimer = nil
            self.currentPollInterval = 0
            self.wasMissionControlOpen = false
            self.dockElement = nil
            self.dockPID = 0
            self.cachedCandidates.removeAll()
            self.cachedAppsByName.removeAll()
            self.lastThumbnailCount = 0
            self.previousRects.removeAll()

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sessionGate.endSession(generation: closedGen)
                self.isMissionControlActive = false
                self.latestBadges = []
                self.tearDownPanels()
                MissionControlAppIconCache.shared.clear()
            }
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
        observerCoalesceLock.lock()
        guard !pendingObserverEvaluate else {
            observerCoalesceLock.unlock()
            return
        }
        pendingObserverEvaluate = true
        observerCoalesceLock.unlock()

        axQueue.async { [weak self] in
            guard let self else { return }
            self.observerCoalesceLock.lock()
            self.pendingObserverEvaluate = false
            self.observerCoalesceLock.unlock()

            guard self.isStarted else { return }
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
            let startedGen = sessionGeneration
            previousRects.removeAll()
            lastThumbnailCount = 0
            schedulePollTimerLocked(interval: Self.activeAnimPollInterval, moduleGen: moduleGen)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sessionGate.beginSession(generation: startedGen)
                self.isMissionControlActive = true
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

        // Re-verify Dock Mission Control state after window snapshotting so we never dispatch
        // stale badges onto the normal desktop if Mission Control closed during the scan.
        guard isStarted, self.moduleGeneration == moduleGen, findMissionControlGroup(in: dockEl) != nil else {
            if isStarted, self.moduleGeneration == moduleGen, wasMissionControlOpen {
                handleMissionControlClosedLocked(moduleGen: moduleGen)
            }
            return
        }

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
            self.sessionGate.endSession(generation: closedGen)
            self.isMissionControlActive = false
            self.latestBadges = []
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
        let queryAttrs = [kAXIdentifierAttribute, kAXRoleAttribute, kAXTitleAttribute]
        var titleFallback: AXUIElement?
        for child in children {
            let attrs = axMultipleAttributes(child, names: queryAttrs)
            if axStringValue(attrs[0]) == "mc" {
                return child
            }
            if titleFallback == nil,
               axStringValue(attrs[1]) == (kAXGroupRole as String),
               axStringValue(attrs[2]) == "Mission Control" {
                titleFallback = child
            }
        }
        return titleFallback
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

        let attrs = axMultipleAttributes(element, names: Self.dockThumbnailAttributes)
        let identifier = axStringValue(attrs[0])
        if let identifier, identifier.hasPrefix("mc.spaces") {
            return
        }

        let role = axStringValue(attrs[1])
        let titleAttr = axStringValue(attrs[2])
        let descAttr = axStringValue(attrs[3])

        if role == (kAXButtonRole as String),
           let frame = axFrameFromValues(posRaw: attrs[4], sizeRaw: attrs[5]),
           frame.width >= 24,
           frame.height >= 24 {
            let title = titleAttr ?? descAttr ?? ""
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
            if let groupTitle = titleAttr ?? descAttr,
               !groupTitle.isEmpty,
               identifier != "mc",
               !(identifier?.hasPrefix("mc.display") ?? false) {
                nextParentTitle = groupTitle
            }
        }

        let children = axElementArrayValue(attrs[6])
        for child in children {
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
        // Step 1: Collect live on-screen layer-0 window PIDs and bounds via CGWindowList (<2 ms warm).
        let cgList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var visibleLayer0PIDs: Set<pid_t> = []
        var cgBoundsByPID: [pid_t: [CGRect]] = [:]

        for entry in cgList {
            guard (entry[kCGWindowLayer as String] as? Int ?? -1) == 0 else { continue }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0 else { continue }
            guard let pidNum = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 40, bounds.height >= 40 else {
                continue
            }
            let pid = pid_t(pidNum.int32Value)
            visibleLayer0PIDs.insert(pid)
            cgBoundsByPID[pid, default: []].append(bounds)
        }

        // Step 2: Index running apps (excluding Dock) and filter down to apps worth inspecting.
        let running = NSWorkspace.shared.runningApplications
        var runningAppsByPID: [pid_t: NSRunningApplication] = [:]
        var appsByName: [String: MissionControlAppDescriptor] = [:]
        var prioritizedVisibleApps: [NSRunningApplication] = []
        var otherRegularApps: [NSRunningApplication] = []

        for app in running {
            guard app.bundleIdentifier != Self.dockBundleID,
                  let appName = app.localizedName,
                  !appName.isEmpty else {
                continue
            }
            let pid = app.processIdentifier
            let hasVisibleLayer0 = visibleLayer0PIDs.contains(pid)
            guard app.activationPolicy != .prohibited || hasVisibleLayer0 else {
                continue
            }

            runningAppsByPID[pid] = app
            appsByName[appName] = MissionControlAppDescriptor(
                pid: pid,
                appName: appName,
                bundlePath: app.bundleURL?.path
            )

            if hasVisibleLayer0 {
                prioritizedVisibleApps.append(app)
            } else if app.activationPolicy == .regular && !app.isHidden {
                otherRegularApps.append(app)
            }
        }

        let targetApps = Array((prioritizedVisibleApps + otherRegularApps).prefix(Self.maxAppsToInspect))

        // Step 3: Query AX windows concurrently across only target apps, bounded by hard deadline.
        let collector = SnapshotCollector()
        let group = DispatchGroup()

        for app in targetApps {
            let pid = app.processIdentifier
            let appName = app.localizedName ?? ""
            let bundleIdentifier = app.bundleIdentifier
            let bundlePath = app.bundleURL?.path

            group.enter()
            snapshotWorkerQueue.async {
                defer { group.leave() }

                let appElement = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(appElement, Self.appMessagingTimeout)

                var windowsRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                      let windows = windowsRef as? [AXUIElement] else {
                    return
                }

                var appCandidates: [MissionControlWindowCandidate] = []
                appCandidates.reserveCapacity(min(windows.count, Self.maxWindowsPerApp))

                for win in windows.prefix(Self.maxWindowsPerApp) {
                    let attrs = Self.axMultipleAttributes(win, names: Self.appWindowAttributes)
                    if let minimized = Self.axBoolValue(attrs[0]), minimized {
                        continue
                    }
                    guard let frame = Self.axFrameFromValues(posRaw: attrs[1], sizeRaw: attrs[2]),
                          frame.width >= 40, frame.height >= 40 else {
                        continue
                    }
                    let winTitle = Self.axStringValue(attrs[3]) ?? ""
                    appCandidates.append(MissionControlWindowCandidate(
                        pid: pid,
                        appName: appName,
                        bundleIdentifier: bundleIdentifier,
                        bundlePath: bundlePath,
                        windowTitle: winTitle,
                        frameQuartz: frame
                    ))
                }

                collector.record(pid: pid, appCandidates: appCandidates, hasAXWindows: !appCandidates.isEmpty)
            }
        }

        _ = group.wait(timeout: .now() + Self.snapshotDeadlineSeconds)
        var (candidates, axWindowPIDs) = collector.drain()

        // Step 4: Append untitled CGWindowList fallback candidates for visible layer-0 PIDs
        // that did not yield AX windows within the deadline.
        for pid in visibleLayer0PIDs where !axWindowPIDs.contains(pid) {
            guard let app = runningAppsByPID[pid],
                  let appName = app.localizedName,
                  !appName.isEmpty,
                  let rects = cgBoundsByPID[pid] else {
                continue
            }
            let bundlePath = app.bundleURL?.path
            for rect in rects.prefix(Self.maxWindowsPerApp) {
                candidates.append(MissionControlWindowCandidate(
                    pid: pid,
                    appName: appName,
                    bundleIdentifier: app.bundleIdentifier,
                    bundlePath: bundlePath,
                    windowTitle: "",
                    frameQuartz: rect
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
            guard let self, self.sessionGate.isActive else { return }
            self.applyBadgesOnMain(self.latestBadges, sessionGeneration: self.sessionGate.activeGeneration)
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
        guard sessionGate.shouldRender(generation: sessionGeneration) else {
            hidePanels()
            return
        }

        latestBadges = badges
        if badges.isEmpty {
            hidePanels()
            return
        }

        let (screens, primaryHeight) = ensurePanelsMatchScreens()
        guard !screens.isEmpty, primaryHeight > 0 else { return }

        let screenFrames = screens.map(\.frame)
        let signature = RenderSignature(
            badges: badges,
            placement: placement,
            badgeSize: badgeSize,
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

        let iconDim = badgeSize.iconDimension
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
            let badgeView = MissionControlBadgeView(icon: icon, iconDimension: iconDim)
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

    private static func axMultipleAttributes(_ element: AXUIElement, names: [String]) -> [AnyObject?] {
        let cfNames = names.map { $0 as CFString } as CFArray
        var valuesRef: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(
            element,
            cfNames,
            AXCopyMultipleAttributeOptions(rawValue: 0),
            &valuesRef
        )
        guard err == .success || err == .noValue, let array = valuesRef as? [AnyObject] else {
            return Array(repeating: nil, count: names.count)
        }
        var out: [AnyObject?] = []
        out.reserveCapacity(names.count)
        for idx in 0..<names.count {
            if idx < array.count {
                let raw = array[idx]
                if CFGetTypeID(raw) == AXValueGetTypeID() {
                    let axVal = raw as! AXValue
                    if AXValueGetType(axVal) == .axError {
                        out.append(nil)
                        continue
                    }
                }
                out.append(raw)
            } else {
                out.append(nil)
            }
        }
        return out
    }

    private func axMultipleAttributes(_ element: AXUIElement, names: [String]) -> [AnyObject?] {
        Self.axMultipleAttributes(element, names: names)
    }

    private static func axStringValue(_ raw: AnyObject?) -> String? {
        guard let raw, CFGetTypeID(raw) == CFStringGetTypeID() else { return nil }
        return raw as? String
    }

    private func axStringValue(_ raw: AnyObject?) -> String? {
        Self.axStringValue(raw)
    }

    private static func axBoolValue(_ raw: AnyObject?) -> Bool? {
        guard let raw else { return nil }
        if CFGetTypeID(raw) == CFBooleanGetTypeID() {
            return (raw as? Bool) ?? (raw as? NSNumber)?.boolValue
        }
        if CFGetTypeID(raw) == CFNumberGetTypeID() {
            return (raw as? NSNumber)?.boolValue
        }
        return nil
    }

    private func axElementArrayValue(_ raw: AnyObject?) -> [AXUIElement] {
        guard let raw, CFGetTypeID(raw) == CFArrayGetTypeID() else { return [] }
        return raw as? [AXUIElement] ?? []
    }

    private static func axFrameFromValues(posRaw: AnyObject?, sizeRaw: AnyObject?) -> CGRect? {
        guard let posRaw, let sizeRaw,
              CFGetTypeID(posRaw) == AXValueGetTypeID(),
              CFGetTypeID(sizeRaw) == AXValueGetTypeID() else {
            return nil
        }
        let posVal = posRaw as! AXValue
        let sizeVal = sizeRaw as! AXValue
        guard AXValueGetType(posVal) == .cgPoint,
              AXValueGetType(sizeVal) == .cgSize else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &point),
              AXValueGetValue(sizeVal, .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    private func axFrameFromValues(posRaw: AnyObject?, sizeRaw: AnyObject?) -> CGRect? {
        Self.axFrameFromValues(posRaw: posRaw, sizeRaw: sizeRaw)
    }
}
