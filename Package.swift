// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Horizon",
    platforms: [.macOS(.v15)],
    targets: [
        // Thin wrapper over the private CGVirtualDisplay classes. Nothing else may touch them.
        .target(name: "CVirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation"), .linkedFramework("QuartzCore")]),
        // Pure logic: no AppKit, no Metal, no I/O. Everything here is unit tested.
        .target(name: "HorizonCore", swiftSettings: swift5),
        // Things shown around the screens: T3 Code agents and what is playing. No windows, no views.
        .target(name: "HorizonAmbient", swiftSettings: swift5),
        .target(name: "HorizonRender", dependencies: ["HorizonCore"], swiftSettings: swift5),
        .target(name: "HorizonSystem", dependencies: ["HorizonCore", "CVirtualDisplay"], swiftSettings: swift5),
        // Optional hands-free inputs. Nothing here prompts or touches a device until start().
        .target(name: "HorizonInputs", swiftSettings: swift5),
        // The way out when Horizon hangs, and the log of what it did. Knows nothing about monitors or glasses.
        .target(name: "HorizonGuard", swiftSettings: swift5, linkerSettings: [.linkedFramework("Carbon")]),
        .executableTarget(name: "Horizon", dependencies: ["HorizonGuard", "HorizonCore", "HorizonRender", "HorizonSystem", "HorizonAmbient", "HorizonInputs", "HorizonGlasses"], swiftSettings: swift5),
        // The glasses' own settings and buttons. Read-only unless the user turns the buttons on.
        .target(name: "HorizonGlasses", dependencies: ["HorizonCore"], swiftSettings: swift5, linkerSettings: [.linkedFramework("IOKit")]),
        // Glasses that are not there, for tests and for working on the app without them.
        .target(name: "HorizonGlassesSimulator", swiftSettings: swift5),
        // Gives the buttons back to the glasses if Horizon dies while it has them, and ends Horizon on ⌃⌥Escape if it hangs. Ships next to the app's executable.
        .executableTarget(name: "horizon-guardian", dependencies: ["HorizonGlasses", "HorizonGuard"], swiftSettings: swift5),
        .executableTarget(name: "horizon-probe", dependencies: ["HorizonGuard", "HorizonCore", "HorizonRender", "HorizonSystem", "HorizonGlasses", "HorizonGlassesSimulator", "CVirtualDisplay"], swiftSettings: swift5),
        .testTarget(name: "HorizonCoreTests", dependencies: ["HorizonCore"], resources: [.copy("Fixtures")], swiftSettings: swift5),
        .testTarget(name: "HorizonInputsTests", dependencies: ["HorizonInputs"], swiftSettings: swift5),
        .testTarget(name: "HorizonAmbientTests", dependencies: ["HorizonAmbient"], resources: [.copy("Payloads")], swiftSettings: swift5),
        .testTarget(name: "HorizonRenderTests", dependencies: ["HorizonRender", "HorizonCore"], swiftSettings: swift5),
        .executableTarget(name: "HorizonGuardTestHost", dependencies: ["HorizonGuard"], path: "Tests/HorizonGuardTestHost", swiftSettings: swift5),
        .testTarget(name: "HorizonGuardTests", dependencies: ["HorizonGuard", "horizon-guardian", "HorizonGuardTestHost"], swiftSettings: swift5),
        // A stand-in for the app that a test can kill.
        .executableTarget(name: "HorizonGlassesTestHost", dependencies: ["HorizonGlasses"], path: "Tests/HorizonGlassesTestHost", swiftSettings: swift5),
        .testTarget(name: "HorizonTests", dependencies: ["Horizon", "HorizonGlasses", "HorizonGlassesSimulator", "HorizonSystem", "HorizonRender", "CVirtualDisplay", "HorizonCore"], swiftSettings: swift5),
        // Whole sessions at random, on displays, glasses and a clock that are not there: docs/robot.md.
        .testTarget(name: "HorizonRobotTests", dependencies: ["Horizon", "HorizonGlasses", "HorizonGlassesSimulator", "HorizonSystem", "HorizonRender", "CVirtualDisplay", "HorizonCore"], swiftSettings: swift5),
        .testTarget(name: "HorizonGlassesTests", dependencies: ["HorizonGlasses", "HorizonGlassesSimulator", "horizon-guardian", "HorizonGlassesTestHost"], swiftSettings: swift5),
    ]
)
