import CoreGraphics
import Foundation

public enum MissionControlBadgePlacement: String, CaseIterable, Codable, Identifiable {
    case insideTopLeft = "inside_top_left"
    case aboveTopLeft = "above_top_left"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .insideTopLeft: return l10n("mission_control_icons.placement_inside_top_left")
        case .aboveTopLeft: return l10n("mission_control_icons.placement_above_top_left")
        }
    }
}

public enum MissionControlBadgeSize: String, CaseIterable, Codable, Identifiable {
    case compact = "compact"
    case standard = "standard"
    case large = "large"

    public var id: String { rawValue }

    public var iconDimension: CGFloat {
        switch self {
        case .compact: return 24
        case .standard: return 30
        case .large: return 38
        }
    }

    public var localizedTitle: String {
        switch self {
        case .compact: return l10n("mission_control_icons.size_compact")
        case .standard: return l10n("mission_control_icons.size_standard")
        case .large: return l10n("mission_control_icons.size_large")
        }
    }
}

public struct MissionControlThumbnail: Equatable {
    public let title: String
    public let frameQuartz: CGRect
    public let identifier: String?
    public let parentGroupTitle: String?

    public init(
        title: String,
        frameQuartz: CGRect,
        identifier: String? = nil,
        parentGroupTitle: String? = nil
    ) {
        self.title = String(title.prefix(512))
        self.frameQuartz = frameQuartz
        self.identifier = identifier
        self.parentGroupTitle = parentGroupTitle.map { String($0.prefix(256)) }
    }
}

public struct MissionControlWindowCandidate: Equatable {
    public let pid: pid_t
    public let appName: String
    public let bundleIdentifier: String?
    public let bundlePath: String?
    public let windowTitle: String
    public let frameQuartz: CGRect

    public init(
        pid: pid_t,
        appName: String,
        bundleIdentifier: String?,
        bundlePath: String?,
        windowTitle: String,
        frameQuartz: CGRect
    ) {
        self.pid = pid
        self.appName = String(appName.prefix(256))
        self.bundleIdentifier = bundleIdentifier
        self.bundlePath = bundlePath
        self.windowTitle = String(windowTitle.prefix(512))
        self.frameQuartz = frameQuartz
    }
}

public struct MissionControlAppDescriptor: Equatable {
    public let pid: pid_t
    public let appName: String
    public let bundlePath: String?

    public init(pid: pid_t, appName: String, bundlePath: String?) {
        self.pid = pid
        self.appName = appName
        self.bundlePath = bundlePath
    }
}

public struct MissionControlResolvedBadge: Equatable, Identifiable {
    public let id: String
    public let pid: pid_t
    public let appName: String
    public let bundlePath: String?
    public let windowTitle: String
    public let thumbnailFrameQuartz: CGRect

    public init(
        id: String,
        pid: pid_t,
        appName: String,
        bundlePath: String?,
        windowTitle: String,
        thumbnailFrameQuartz: CGRect
    ) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.bundlePath = bundlePath
        self.windowTitle = windowTitle
        self.thumbnailFrameQuartz = thumbnailFrameQuartz
    }
}

// MARK: - Window-to-App Attribution Matcher

public enum MissionControlMatcher {
    public static let maxResolvedBadges = 64
    public static let aspectRatioTolerance: CGFloat = 0.04

    public static func match(
        thumbnails: [MissionControlThumbnail],
        candidates: [MissionControlWindowCandidate],
        runningAppsByName: [String: MissionControlAppDescriptor]
    ) -> [MissionControlResolvedBadge] {
        let cappedThumbs = Array(thumbnails.prefix(maxResolvedBadges))
        guard !cappedThumbs.isEmpty else { return [] }

        var remaining = candidates
        var results: [MissionControlResolvedBadge] = []
        results.reserveCapacity(cappedThumbs.count)

        let normalizedAppLookup: [String: MissionControlAppDescriptor] = {
            var dict: [String: MissionControlAppDescriptor] = [:]
            dict.reserveCapacity(runningAppsByName.count)
            for (k, v) in runningAppsByName {
                let norm = normalize(k)
                if !norm.isEmpty {
                    dict[norm] = v
                }
                let normApp = normalize(v.appName)
                if !normApp.isEmpty {
                    dict[normApp] = v
                }
            }
            return dict
        }()

        for (index, thumb) in cappedThumbs.enumerated() {
            let normThumbTitle = normalize(thumb.title)
            let thumbRatio = aspectRatio(of: thumb.frameQuartz)

            // 1. Exact normalized window title match (consume best aspect-ratio match 1-to-1)
            if !normThumbTitle.isEmpty {
                let exactIndices = remaining.indices.filter { idx in
                    normalize(remaining[idx].windowTitle) == normThumbTitle
                }
                if let bestIdx = pickBestAspectRatioIndex(from: exactIndices, in: remaining, targetRatio: thumbRatio) {
                    let match = remaining.remove(at: bestIdx)
                    results.append(makeBadge(index: index, thumb: thumb, appName: match.appName, pid: match.pid, bundlePath: match.bundlePath))
                    continue
                }
            }

            // 2. Prefix / substring window title match (or Dock group parent title)
            if !normThumbTitle.isEmpty {
                let partialIndices = remaining.indices.filter { idx in
                    let candTitle = normalize(remaining[idx].windowTitle)
                    guard !candTitle.isEmpty else { return false }
                    if candTitle.hasPrefix(normThumbTitle) || normThumbTitle.hasPrefix(candTitle) {
                        return true
                    }
                    // Handles Dock thumbnails formatted as "<WindowTitle> — <AppName>" or "<AppName>: <WindowTitle>"
                    return normThumbTitle.contains(candTitle) && candTitle.count >= 4
                }
                if let bestIdx = pickBestAspectRatioIndex(from: partialIndices, in: remaining, targetRatio: thumbRatio) {
                    let match = remaining.remove(at: bestIdx)
                    results.append(makeBadge(index: index, thumb: thumb, appName: match.appName, pid: match.pid, bundlePath: match.bundlePath))
                    continue
                }
            }

            // Check Dock grouped-windows parent group title or thumbnail title matching an app name directly
            let groupKey = thumb.parentGroupTitle.map(normalize) ?? ""
            if !groupKey.isEmpty {
                let groupIndices = remaining.indices.filter { normalize(remaining[$0].appName) == groupKey }
                if let bestIdx = pickBestAspectRatioIndex(from: groupIndices, in: remaining, targetRatio: thumbRatio) {
                    let match = remaining.remove(at: bestIdx)
                    results.append(makeBadge(index: index, thumb: thumb, appName: match.appName, pid: match.pid, bundlePath: match.bundlePath))
                    continue
                }
                if let app = normalizedAppLookup[groupKey] {
                    results.append(makeBadge(index: index, thumb: thumb, appName: app.appName, pid: app.pid, bundlePath: app.bundlePath))
                    continue
                }
            }

            if !normThumbTitle.isEmpty, let app = normalizedAppLookup[normThumbTitle] {
                // Also consume matching app candidate if present so later windows don't duplicate it
                if let candIdx = remaining.firstIndex(where: { $0.pid == app.pid }) {
                    _ = remaining.remove(at: candIdx)
                }
                results.append(makeBadge(index: index, thumb: thumb, appName: app.appName, pid: app.pid, bundlePath: app.bundlePath))
                continue
            }

            // Also support "<AppName> — <Title>" or "<Title> - <AppName>" suffix/prefix matching running app names
            if !normThumbTitle.isEmpty,
               let matchedApp = matchAppNameInsideTitle(normThumbTitle, lookup: normalizedAppLookup) {
                let appIndices = remaining.indices.filter { remaining[$0].pid == matchedApp.pid }
                if let bestIdx = pickBestAspectRatioIndex(from: appIndices, in: remaining, targetRatio: thumbRatio) {
                    let match = remaining.remove(at: bestIdx)
                    results.append(makeBadge(index: index, thumb: thumb, appName: match.appName, pid: match.pid, bundlePath: match.bundlePath))
                    continue
                }
                results.append(makeBadge(index: index, thumb: thumb, appName: matchedApp.appName, pid: matchedApp.pid, bundlePath: matchedApp.bundlePath))
                continue
            }

            // 3. Aspect-ratio fallback for untitled or custom-chrome windows (within strict 0.04 tolerance)
            if let thumbRatio {
                var bestIdx: Int?
                var bestDiff: CGFloat = aspectRatioTolerance
                for idx in remaining.indices {
                    guard let candRatio = aspectRatio(of: remaining[idx].frameQuartz) else { continue }
                    let diff = abs(candRatio - thumbRatio)
                    if diff <= bestDiff {
                        bestDiff = diff
                        bestIdx = idx
                    }
                }
                if let bestIdx {
                    let match = remaining.remove(at: bestIdx)
                    results.append(makeBadge(index: index, thumb: thumb, appName: match.appName, pid: match.pid, bundlePath: match.bundlePath))
                    continue
                }
            }
        }

        return results
    }

    private static func makeBadge(
        index: Int,
        thumb: MissionControlThumbnail,
        appName: String,
        pid: pid_t,
        bundlePath: String?
    ) -> MissionControlResolvedBadge {
        let key = thumb.identifier ?? "\(index):\(Int(thumb.frameQuartz.minX))x\(Int(thumb.frameQuartz.minY))"
        return MissionControlResolvedBadge(
            id: "\(pid):\(key)",
            pid: pid,
            appName: appName,
            bundlePath: bundlePath,
            windowTitle: thumb.title,
            thumbnailFrameQuartz: thumb.frameQuartz
        )
    }

    private static func pickBestAspectRatioIndex(
        from indices: [Int],
        in candidates: [MissionControlWindowCandidate],
        targetRatio: CGFloat?
    ) -> Int? {
        guard !indices.isEmpty else { return nil }
        guard indices.count > 1, let targetRatio else { return indices.first }
        return indices.min { lhsIdx, rhsIdx in
            let lhsDiff = aspectRatio(of: candidates[lhsIdx].frameQuartz).map { abs($0 - targetRatio) } ?? .greatestFiniteMagnitude
            let rhsDiff = aspectRatio(of: candidates[rhsIdx].frameQuartz).map { abs($0 - targetRatio) } ?? .greatestFiniteMagnitude
            return lhsDiff < rhsDiff
        }
    }

    private static func matchAppNameInsideTitle(
        _ normTitle: String,
        lookup: [String: MissionControlAppDescriptor]
    ) -> MissionControlAppDescriptor? {
        // Longest app name wins to avoid short accidental matches.
        let sorted = lookup.sorted { $0.key.count > $1.key.count }
        for (normName, desc) in sorted where normName.count >= 3 {
            if normTitle.hasPrefix(normName + " ") || normTitle.hasSuffix(" " + normName) || normTitle.contains(" — " + normName) || normTitle.contains(" - " + normName) {
                return desc
            }
        }
        return nil
    }

    private static func aspectRatio(of rect: CGRect) -> CGFloat? {
        guard rect.width > 8, rect.height > 8 else { return nil }
        let ratio = rect.width / rect.height
        return ratio.isFinite ? ratio : nil
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Geometry & Positioning

public enum MissionControlBadgeLayout {
    public static func quartzToAppKit(_ quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: quartzRect.minX,
            y: primaryScreenHeight - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    public static func screenIndex(forAppKitRect rect: CGRect, screenFrames: [CGRect]) -> Int? {
        guard !screenFrames.isEmpty else { return nil }
        var bestIdx: Int?
        var bestArea: CGFloat = 0
        for (idx, frame) in screenFrames.enumerated() {
            let inter = rect.intersection(frame)
            if !inter.isNull && !inter.isEmpty {
                let area = inter.width * inter.height
                if area > bestArea {
                    bestArea = area
                    bestIdx = idx
                }
            }
        }
        if let bestIdx { return bestIdx }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screenFrames.firstIndex(where: { $0.contains(center) })
    }

    public static func badgeFrame(
        forLocalThumbnail thumb: CGRect,
        badgeSize: CGSize,
        inScreenSize screenSize: CGSize,
        placement: MissionControlBadgePlacement
    ) -> CGRect {
        let clampedW = min(badgeSize.width, max(20, min(screenSize.width - 8, thumb.width > 40 ? max(badgeSize.width, thumb.width) : badgeSize.width)))
        let clampedH = min(badgeSize.height, max(20, screenSize.height - 8))

        let insetX: CGFloat = thumb.width >= clampedW + 12
            ? 6
            : max(2, (thumb.width - clampedW) * 0.25)
        let insetY: CGFloat = thumb.height >= clampedH + 12
            ? 6
            : max(2, (thumb.height - clampedH) * 0.25)

        let originX: CGFloat
        let originY: CGFloat

        switch placement {
        case .insideTopLeft:
            originX = thumb.minX + insetX
            originY = thumb.maxY - clampedH - insetY

        case .aboveTopLeft:
            let aboveY = thumb.maxY + 6
            if aboveY + clampedH <= screenSize.height - 8 {
                originX = thumb.minX + 4
                originY = aboveY
            } else {
                // Automatic inside top-left fallback when near top Spaces bar / screen edge
                originX = thumb.minX + insetX
                originY = thumb.maxY - clampedH - insetY
            }
        }

        let maxX = max(4, screenSize.width - clampedW - 4)
        let maxY = max(4, screenSize.height - clampedH - 4)
        let finalX = min(maxX, max(4, originX))
        let finalY = min(maxY, max(4, originY))

        return CGRect(x: finalX, y: finalY, width: clampedW, height: clampedH)
    }

    public static func areThumbnailsInMissionControlLayout(
        _ thumbnails: [MissionControlThumbnail],
        screenFrames: [CGRect]
    ) -> Bool {
        guard !thumbnails.isEmpty else { return false }
        guard !screenFrames.isEmpty else { return true }

        let primary = screenFrames.first(where: { $0.origin == .zero }) ?? screenFrames[0]
        let primaryHeight = primary.height
        guard primaryHeight > 0 else { return true }

        for thumb in thumbnails {
            let appKitRect = quartzToAppKit(thumb.frameQuartz, primaryScreenHeight: primaryHeight)
            guard let screenIdx = screenIndex(forAppKitRect: appKitRect, screenFrames: screenFrames) else {
                continue
            }
            let screen = screenFrames[screenIdx]
            if thumb.frameQuartz.width >= screen.width * 0.94 &&
                thumb.frameQuartz.height >= screen.height * 0.88 {
                return false
            }
        }
        return true
    }

    public static func thumbnailsStabilized(
        previous: [CGRect],
        current: [CGRect],
        tolerance: CGFloat = 2.5
    ) -> Bool {
        guard !previous.isEmpty, previous.count == current.count else { return false }
        for (a, b) in zip(previous, current) {
            if abs(a.minX - b.minX) > tolerance ||
                abs(a.minY - b.minY) > tolerance ||
                abs(a.width - b.width) > tolerance ||
                abs(a.height - b.height) > tolerance {
                return false
            }
        }
        return true
    }
}

// MARK: - Session Gate

/// Tracks active Mission Control overlay sessions and rejects late-arriving
/// render batches from closed or superseded sessions.
public struct MissionControlSessionGate: Equatable {
    public private(set) var isActive: Bool = false
    public private(set) var activeGeneration: UInt64 = 0
    public private(set) var lastClosedGeneration: UInt64 = 0

    public init() {}

    public mutating func beginSession(generation: UInt64) {
        guard generation > lastClosedGeneration else { return }
        isActive = true
        activeGeneration = generation
    }

    public mutating func endSession(generation: UInt64) {
        isActive = false
        if generation > lastClosedGeneration {
            lastClosedGeneration = generation
        }
    }

    public func shouldRender(generation: UInt64) -> Bool {
        isActive && generation == activeGeneration && generation > lastClosedGeneration
    }
}

// MARK: - Presentation Transition State Machine

public enum MissionControlPresentationPhase: Equatable {
    case hidden
    case settling
    case visible
    case exiting
}

public enum MissionControlPresentationAction: Equatable {
    case none
    case fadeIn
    case fadeOut
    case hideImmediately
}

/// Controls settled fade-in and immediate exit fade-out so Mission Control icons
/// never slide during zoom transitions or linger while exiting Mission Control.
public struct MissionControlPresentationMachine: Equatable {
    public static let minSettleDelay: TimeInterval = 0.22
    public static let requiredSettledTicks: Int = 4
    public static let settleTolerance: CGFloat = 1.5
    public static let motionExitTolerance: CGFloat = 2.0
    public static let exitCooldown: TimeInterval = 0.28
    public static let gestureSafetyTimeout: TimeInterval = 1.5

    public private(set) var phase: MissionControlPresentationPhase = .hidden
    public private(set) var enteredAt: TimeInterval = 0
    public private(set) var exitTriggeredAt: TimeInterval = 0
    public private(set) var settledStreak: Int = 0
    public private(set) var lastRects: [CGRect] = []
    public private(set) var isGestureActive: Bool = false
    public private(set) var gestureStartedAt: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        phase = .hidden
        enteredAt = 0
        exitTriggeredAt = 0
        settledStreak = 0
        lastRects = []
        isGestureActive = false
        gestureStartedAt = 0
    }

    public mutating func handleGestureBegan(at now: TimeInterval) -> MissionControlPresentationAction {
        isGestureActive = true
        gestureStartedAt = now
        return triggerExit(at: now)
    }

    public mutating func handleGestureEnded() {
        isGestureActive = false
    }

    public mutating func triggerExit(at now: TimeInterval) -> MissionControlPresentationAction {
        settledStreak = 0
        lastRects = []
        switch phase {
        case .visible:
            phase = .exiting
            exitTriggeredAt = now
            return .fadeOut
        case .settling:
            phase = .exiting
            exitTriggeredAt = now
            return .none
        case .exiting:
            exitTriggeredAt = now
            return .none
        case .hidden:
            return .none
        }
    }

    public mutating func handleMissionControlClosed() -> MissionControlPresentationAction {
        let wasVisible = (phase == .visible)
        reset()
        return wasVisible ? .fadeOut : .hideImmediately
    }

    public mutating func step(
        rects: [CGRect],
        hasValidLayout: Bool,
        hasBadges: Bool,
        at now: TimeInterval
    ) -> MissionControlPresentationAction {
        if isGestureActive && (now - gestureStartedAt) > Self.gestureSafetyTimeout {
            isGestureActive = false
        }

        switch phase {
        case .hidden:
            phase = .settling
            enteredAt = now
            settledStreak = 0
            lastRects = rects
            return .none

        case .exiting:
            if !isGestureActive && (now - exitTriggeredAt) >= Self.exitCooldown {
                phase = .settling
                enteredAt = now
                settledStreak = 0
                lastRects = rects
            }
            return .none

        case .settling:
            guard !rects.isEmpty, hasValidLayout, !isGestureActive else {
                settledStreak = 0
                lastRects = rects
                return .none
            }
            if MissionControlBadgeLayout.thumbnailsStabilized(
                previous: lastRects,
                current: rects,
                tolerance: Self.settleTolerance
            ) {
                settledStreak += 1
            } else {
                settledStreak = 0
                lastRects = rects
            }
            if settledStreak >= Self.requiredSettledTicks,
               (now - enteredAt) >= Self.minSettleDelay,
               hasBadges {
                phase = .visible
                lastRects = rects
                return .fadeIn
            }
            return .none

        case .visible:
            let moved = rects.isEmpty
                || !hasValidLayout
                || isGestureActive
                || !MissionControlBadgeLayout.thumbnailsStabilized(
                    previous: lastRects,
                    current: rects,
                    tolerance: Self.motionExitTolerance
                )
            if moved {
                phase = .exiting
                exitTriggeredAt = now
                settledStreak = 0
                lastRects = []
                return .fadeOut
            }
            return .none
        }
    }
}
