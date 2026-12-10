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
            let badgeSize = CGSize(width: 120, height: 36)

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

            // High thumbnail near Spaces bar -> tucks cleanly inside top-left
            let highThumb = CGRect(x: 300, y: 880, width: 400, height: 300) // maxY = 1180; 1186 + 36 > 1192
            let fallbackInside = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: highThumb,
                badgeSize: badgeSize,
                inScreenSize: screenSize,
                placement: .aboveTopLeft
            )
            assertEqual(fallbackInside.minX, 308)
            assertEqual(fallbackInside.minY, 1180 - 36 - 8)

            // Explicit insideTopLeft -> tucked inside top-left
            let explicitInside = MissionControlBadgeLayout.badgeFrame(
                forLocalThumbnail: midThumb,
                badgeSize: badgeSize,
                inScreenSize: screenSize,
                placement: .insideTopLeft
            )
            assertEqual(explicitInside.minX, 308)
            assertEqual(explicitInside.minY, 800 - 36 - 8)
        }

        harness.test("thumbnailsStabilized detects motion vs settled frames and localizations exist") {
            let r1 = [CGRect(x: 100, y: 100, width: 300, height: 200)]
            let rMoved = [CGRect(x: 112, y: 100, width: 300, height: 200)]
            let rSettled = [CGRect(x: 101, y: 100.5, width: 300, height: 200)]

            assertFalse(MissionControlBadgeLayout.thumbnailsStabilized(previous: [], current: r1))
            assertFalse(MissionControlBadgeLayout.thumbnailsStabilized(previous: r1, current: rMoved))
            assertTrue(MissionControlBadgeLayout.thumbnailsStabilized(previous: r1, current: rSettled))

            let manager = LocalizationManager(defaults: isolatedDefaults())
            for key in ["tab.missionControlIcons", "mission_control_icons.title", "mission_control_icons.placement_above_top_left"] {
                let de = manager.localized(key, for: .german)
                let en = manager.localized(key, for: .english)
                assertTrue(!de.isEmpty && de != key)
                assertTrue(!en.isEmpty && en != key)
            }
        }
    }
}
