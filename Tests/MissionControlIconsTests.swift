import CoreGraphics
import Foundation
import YeomanCore

func runMissionControlIconsTests() {
    let harness = TestHarness.shared

    harness.runSuite("Mission Control Icons: Window Matcher") {
        harness.test("matches exact window title and resolves duplicate titles via aspect ratio") {
            let wideThumb = MissionControlThumbnail(
                title: "Notes",
                frameQuartz: CGRect(x: 100, y: 200, width: 400, height: 200), // ratio 2.0
                identifier: "w1"
            )
            let tallThumb = MissionControlThumbnail(
                title: "Notes",
                frameQuartz: CGRect(x: 600, y: 200, width: 200, height: 400), // ratio 0.5
                identifier: "w2"
            )

            let wideCand = MissionControlWindowCandidate(
                pid: 10,
                appName: "Safari",
                bundleIdentifier: "com.apple.Safari",
                bundlePath: "/Applications/Safari.app",
                windowTitle: "Notes",
                frameQuartz: CGRect(x: 0, y: 0, width: 1200, height: 600) // ratio 2.0
            )
            let tallCand = MissionControlWindowCandidate(
                pid: 20,
                appName: "Notes",
                bundleIdentifier: "com.apple.Notes",
                bundlePath: "/System/Applications/Notes.app",
                windowTitle: "Notes",
                frameQuartz: CGRect(x: 0, y: 0, width: 500, height: 1000) // ratio 0.5
            )

            let badges = MissionControlMatcher.match(
                thumbnails: [wideThumb, tallThumb],
                candidates: [tallCand, wideCand],
                runningAppsByName: [:]
            )

            assertEqual(badges.count, 2)
            assertEqual(badges[0].appName, "Safari")
            assertEqual(badges[0].pid, 10)
            assertEqual(badges[1].appName, "Notes")
            assertEqual(badges[1].pid, 20)
        }

        harness.test("matches grouped parent title, app-name fallback, and untitled windows within aspect tolerance") {
            let groupedThumb = MissionControlThumbnail(
                title: "",
                frameQuartz: CGRect(x: 50, y: 150, width: 320, height: 240),
                identifier: "g1",
                parentGroupTitle: "Terminal"
            )
            let untitledThumb = MissionControlThumbnail(
                title: "",
                frameQuartz: CGRect(x: 450, y: 150, width: 300, height: 200), // ratio 1.5
                identifier: "u1"
            )
            let mismatchedThumb = MissionControlThumbnail(
                title: "",
                frameQuartz: CGRect(x: 800, y: 150, width: 300, height: 100), // ratio 3.0 -> far outside 0.04 tolerance
                identifier: "m1"
            )

            let termCand = MissionControlWindowCandidate(
                pid: 101,
                appName: "Terminal",
                bundleIdentifier: "com.apple.Terminal",
                bundlePath: "/System/Applications/Utilities/Terminal.app",
                windowTitle: "zsh",
                frameQuartz: CGRect(x: 0, y: 0, width: 800, height: 600)
            )
            let gameCand = MissionControlWindowCandidate(
                pid: 202,
                appName: "melonDS",
                bundleIdentifier: "net.kuribo64.melonDS",
                bundlePath: "/Applications/melonDS.app",
                windowTitle: "",
                frameQuartz: CGRect(x: 20, y: 40, width: 900, height: 600) // ratio 1.5
            )

            let badges = MissionControlMatcher.match(
                thumbnails: [groupedThumb, untitledThumb, mismatchedThumb],
                candidates: [termCand, gameCand],
                runningAppsByName: [
                    "Terminal": MissionControlAppDescriptor(pid: 101, appName: "Terminal", bundlePath: "/System/Applications/Utilities/Terminal.app"),
                ]
            )

            assertEqual(badges.count, 2)
            assertEqual(badges[0].appName, "Terminal")
            assertEqual(badges[1].appName, "melonDS")
        }

        harness.test("caps resolved badges at maxResolvedBadges") {
            var thumbs: [MissionControlThumbnail] = []
            var cands: [MissionControlWindowCandidate] = []
            for i in 0..<80 {
                thumbs.append(MissionControlThumbnail(title: "Win \(i)", frameQuartz: CGRect(x: 0, y: 0, width: 200, height: 150)))
                cands.append(MissionControlWindowCandidate(pid: pid_t(1000 + i), appName: "App \(i)", bundleIdentifier: nil, bundlePath: nil, windowTitle: "Win \(i)", frameQuartz: CGRect(x: 0, y: 0, width: 800, height: 600)))
            }
            let badges = MissionControlMatcher.match(thumbnails: thumbs, candidates: cands, runningAppsByName: [:])
            assertEqual(badges.count, MissionControlMatcher.maxResolvedBadges)
        }

        harness.test("resolves untitled CGWindowList fallback candidates alongside titled AX candidates") {
            let titledThumb = MissionControlThumbnail(
                title: "Yeoman.swift",
                frameQuartz: CGRect(x: 100, y: 150, width: 480, height: 300), // ratio 1.6
                identifier: "ax-1"
            )
            let fallbackThumb = MissionControlThumbnail(
                title: "",
                frameQuartz: CGRect(x: 640, y: 150, width: 320, height: 240), // ratio 1.3333
                identifier: "cg-1"
            )

            let axCand = MissionControlWindowCandidate(
                pid: 401,
                appName: "Xcode",
                bundleIdentifier: "com.apple.dt.Xcode",
                bundlePath: "/Applications/Xcode.app",
                windowTitle: "Yeoman.swift",
                frameQuartz: CGRect(x: 0, y: 0, width: 1600, height: 1000)
            )
            let cgFallbackCand = MissionControlWindowCandidate(
                pid: 402,
                appName: "Antigravity",
                bundleIdentifier: "com.google.antigravity",
                bundlePath: "/Applications/Antigravity.app",
                windowTitle: "",
                frameQuartz: CGRect(x: 40, y: 40, width: 1200, height: 900) // ratio 1.3333
            )

            let badges = MissionControlMatcher.match(
                thumbnails: [titledThumb, fallbackThumb],
                candidates: [cgFallbackCand, axCand],
                runningAppsByName: [:]
            )

            assertEqual(badges.count, 2)
            assertEqual(badges[0].appName, "Xcode")
            assertEqual(badges[0].pid, 401)
            assertEqual(badges[1].appName, "Antigravity")
            assertEqual(badges[1].pid, 402)
        }
    }

    harness.runSuite("Mission Control Icons: Session Gate & Race Protection") {
        harness.test("rejects idle, stale, and post-close late-arriving render generations") {
            var gate = MissionControlSessionGate()

            // Idle gate must reject any render attempt.
            assertFalse(gate.isActive)
            assertFalse(gate.shouldRender(generation: 0))
            assertFalse(gate.shouldRender(generation: 1))

            // Active session accepts only its exact generation.
            gate.beginSession(generation: 1)
            assertTrue(gate.isActive)
            assertTrue(gate.shouldRender(generation: 1))
            assertFalse(gate.shouldRender(generation: 0))
            assertFalse(gate.shouldRender(generation: 2))

            // Closing session invalidates late-arriving badges from generation 1.
            gate.endSession(generation: 2)
            assertFalse(gate.isActive)
            assertFalse(gate.shouldRender(generation: 1))
            assertFalse(gate.shouldRender(generation: 2))

            // Out-of-order stale beginSession must not revive a closed session.
            gate.beginSession(generation: 1)
            gate.beginSession(generation: 2)
            assertFalse(gate.isActive)
            assertFalse(gate.shouldRender(generation: 1))
            assertFalse(gate.shouldRender(generation: 2))

            // Newer generation opens cleanly and supersedes closed sessions.
            gate.beginSession(generation: 3)
            assertTrue(gate.isActive)
            assertTrue(gate.shouldRender(generation: 3))
            assertFalse(gate.shouldRender(generation: 1))
        }
    }

    harness.runSuite("Mission Control Icons: Layout & Coordinates") {
        harness.test("converts Quartz to AppKit coordinates and selects multi-monitor screens cleanly") {
            let primaryHeight: CGFloat = 1200
            let quartz = CGRect(x: 200, y: 100, width: 400, height: 300)
            let appKit = MissionControlBadgeLayout.quartzToAppKit(quartz, primaryScreenHeight: primaryHeight)
            assertEqual(appKit, CGRect(x: 200, y: 800, width: 400, height: 300))

            let primaryScreen = CGRect(x: 0, y: 0, width: 1920, height: 1200)
            let secondaryScreen = CGRect(x: 1920, y: -120, width: 2560, height: 1440)
            let secondThumb = CGRect(x: 2100, y: 300, width: 500, height: 300)
            let idx = MissionControlBadgeLayout.screenIndex(forAppKitRect: secondThumb, screenFrames: [primaryScreen, secondaryScreen])
            assertEqual(idx, 1)
        }

        harness.test("places badge above top-left in iOS style and falls back inside near top screen edge") {
            let screenSize = CGSize(width: 1920, height: 1200)
            let badgeSize = CGSize(width: 30, height: 30)

            // Square icon sizes must scale monotonically and remain valid across all presets.
            for preset in MissionControlBadgeSize.allCases {
                let dim = preset.iconDimension
                assertTrue(dim >= 24 && dim <= 40)
                let frame = MissionControlBadgeLayout.badgeFrame(
                    forLocalThumbnail: CGRect(x: 300, y: 500, width: 400, height: 300),
                    badgeSize: CGSize(width: dim, height: dim),
                    inScreenSize: screenSize,
                    placement: .aboveTopLeft
                )
                assertEqual(frame.width, dim)
                assertEqual(frame.height, dim)
            }

            // Mid-screen thumbnail -> floats 6pt above top-left corner
            let midThumb = CGRect(x: 300, y: 500, width: 400, height: 300)
            let above = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: midThumb,
                badgeSize: badgeSize,
                inScreenSize: screenSize,
                placement: .aboveTopLeft
            )
            assertEqual(above.minX, 304)
            assertEqual(above.minY, 806)
            assertEqual(above.size, badgeSize)

            // High thumbnail near Spaces bar -> tucks cleanly inside top-left with 6pt inset
            let highThumb = CGRect(x: 300, y: 880, width: 400, height: 300) // maxY = 1180; 1186 + 30 > 1192
            let fallbackInside = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: highThumb,
                badgeSize: badgeSize,
                inScreenSize: screenSize,
                placement: .aboveTopLeft
            )
            assertEqual(fallbackInside.minX, 306)
            assertEqual(fallbackInside.minY, 1180 - 30 - 6)
            assertEqual(fallbackInside.size, badgeSize)

            // Explicit insideTopLeft -> tucked inside top-left with 6pt inset
            let explicitInside = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: midThumb,
                badgeSize: badgeSize,
                inScreenSize: screenSize,
                placement: .insideTopLeft
            )
            assertEqual(explicitInside.minX, 306)
            assertEqual(explicitInside.minY, 800 - 30 - 6)
            assertEqual(explicitInside.size, badgeSize)

            // Tiny thumbnail clamps inset cleanly inside bounds
            let tinyThumb = CGRect(x: 100, y: 200, width: 34, height: 34)
            let tinyInside = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: tinyThumb,
                badgeSize: badgeSize,
                inScreenSize: screenSize,
                placement: .insideTopLeft
            )
            assertEqual(tinyInside.minX, 102)
            assertEqual(tinyInside.minY, 234 - 30 - 2)
        }

        harness.test("validates settled Mission Control thumbnail layout vs unscaled desktop windows") {
            let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1200)]

            // Empty thumbnails rejected
            assertFalse(MissionControlBadgeLayout.areThumbnailsInMissionControlLayout([], screenFrames: screens))

            // Unscaled full-screen window during early enter / late exit is rejected
            let fullscreenThumb = MissionControlThumbnail(
                title: "Safari",
                frameQuartz: CGRect(x: 0, y: 31, width: 1920, height: 1169)
            )
            assertFalse(MissionControlBadgeLayout.areThumbnailsInMissionControlLayout([fullscreenThumb], screenFrames: screens))

            // Scaled single or multi-window Mission Control thumbnails are accepted
            let scaledSingle = MissionControlThumbnail(
                title: "Safari",
                frameQuartz: CGRect(x: 160, y: 180, width: 1480, height: 900)
            )
            let scaledSecond = MissionControlThumbnail(
                title: "Terminal",
                frameQuartz: CGRect(x: 1100, y: 220, width: 640, height: 480)
            )
            assertTrue(MissionControlBadgeLayout.areThumbnailsInMissionControlLayout([scaledSingle], screenFrames: screens))
            assertTrue(MissionControlBadgeLayout.areThumbnailsInMissionControlLayout([scaledSingle, scaledSecond], screenFrames: screens))
        }

        harness.test("thumbnailsStabilized detects motion vs settled frames and localizations exist") {
            let r1 = [CGRect(x: 100, y: 100, width: 300, height: 200)]
            let rMoved = [CGRect(x: 112, y: 100, width: 300, height: 200)]
            let rSettled = [CGRect(x: 101, y: 100.5, width: 300, height: 200)]

            assertFalse(MissionControlBadgeLayout.thumbnailsStabilized(previous: [], current: r1))
            assertFalse(MissionControlBadgeLayout.thumbnailsStabilized(previous: r1, current: rMoved))
            assertTrue(MissionControlBadgeLayout.thumbnailsStabilized(previous: r1, current: rSettled))

            let manager = LocalizationManager(defaults: isolatedDefaults())
            for key in ["tab.missionControlIcons", "mission_control_icons.title", "mission_control_icons.placement_above_top_left", "mission_control_icons.placement_inside_top_left"] {
                let de = manager.localized(key, for: .german)
                let en = manager.localized(key, for: .english)
                assertTrue(!de.isEmpty && de != key)
                assertTrue(!en.isEmpty && en != key)
            }
        }
    }

    harness.runSuite("Mission Control Icons: Presentation State Machine") {
        harness.test("stays hidden while zooming/invalid layout/early delay and fades in only when settled") {
            var machine = MissionControlPresentationMachine()
            let rZoom1 = [CGRect(x: 20, y: 40, width: 1700, height: 1000)]
            let rZoom2 = [CGRect(x: 80, y: 100, width: 1400, height: 860)]
            let rSettled = [CGRect(x: 120, y: 140, width: 1200, height: 760)]

            // Enter MC -> hidden transitions to settling (never fades in immediately)
            assertEqual(machine.step(rects: rZoom1, hasValidLayout: false, hasBadges: true, at: 1.000), .none)
            assertEqual(machine.phase, .settling)

            // Moving frames reset streak
            assertEqual(machine.step(rects: rZoom2, hasValidLayout: true, hasBadges: true, at: 1.050), .none)
            assertEqual(machine.settledStreak, 0)

            // Stabilizing before minSettleDelay or without valid layout stays hidden
            assertEqual(machine.step(rects: rSettled, hasValidLayout: false, hasBadges: true, at: 1.100), .none)
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.120), .none)
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.150), .none)
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.180), .none)
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.200), .none)
            assertEqual(machine.phase, .settling) // still before minSettleDelay (1.220)

            // Past minSettleDelay with requiredSettledTicks met -> fades in
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.240), .fadeIn)
            assertEqual(machine.phase, .visible)
        }

        harness.test("fades out immediately on exit trigger, motion, layout collapse, or close and respects cooldown") {
            var machine = MissionControlPresentationMachine()
            let rSettled = [CGRect(x: 120, y: 140, width: 1200, height: 760)]

            _ = machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 10.0)
            for i in 1...4 {
                _ = machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 10.0 + Double(i) * 0.06)
            }
            assertEqual(machine.phase, .visible)

            // Instant click/key trigger fades out immediately
            assertEqual(machine.triggerExit(at: 11.0), .fadeOut)
            assertEqual(machine.phase, .exiting)

            // Remains exiting during cooldown even if rectangles stay still
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 11.15), .none)
            assertEqual(machine.phase, .exiting)

            // If MC remains open past cooldown (e.g., Space switch), cleanly re-settles and fades back in
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 11.30), .none)
            assertEqual(machine.phase, .settling)

            // Re-enter visible and test motion exit
            for i in 1...4 {
                _ = machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 11.30 + Double(i) * 0.06)
            }
            assertEqual(machine.phase, .visible)

            let rMoved = [CGRect(x: 125, y: 140, width: 1200, height: 760)] // moved 5pt > 2pt
            assertEqual(machine.step(rects: rMoved, hasValidLayout: true, hasBadges: true, at: 11.60), .fadeOut)
            assertEqual(machine.phase, .exiting)

            // Test close behavior from visible vs hidden/settling
            var machineClose = MissionControlPresentationMachine()
            _ = machineClose.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.0)
            assertEqual(machineClose.handleMissionControlClosed(), .hideImmediately)
            assertEqual(machineClose.phase, .hidden)

            _ = machineClose.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 2.0)
            for i in 1...4 {
                _ = machineClose.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 2.0 + Double(i) * 0.06)
            }
            assertEqual(machineClose.phase, .visible)
            assertEqual(machineClose.handleMissionControlClosed(), .fadeOut)
            assertEqual(machineClose.phase, .hidden)
        }

        harness.test("clears stuck active gesture after gestureSafetyTimeout") {
            var machine = MissionControlPresentationMachine()
            let rSettled = [CGRect(x: 120, y: 140, width: 1200, height: 760)]

            _ = machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 1.0)
            assertEqual(machine.handleGestureBegan(at: 1.05), .none)
            assertTrue(machine.isGestureActive)
            assertEqual(machine.phase, .exiting)

            // Blocked before safety timeout expires
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 2.0), .none)
            assertTrue(machine.isGestureActive)
            assertEqual(machine.phase, .exiting)

            // Safety timeout clears stuck gesture so normal settling can resume
            assertEqual(machine.step(rects: rSettled, hasValidLayout: true, hasBadges: true, at: 2.7), .none)
            assertFalse(machine.isGestureActive)
            assertEqual(machine.phase, .settling)
        }
    }
}
