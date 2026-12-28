// swift-tools-version: 6.0
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Horizon",
    platforms: [.macOS(.v15)],
    targets: [
        // Thin wrapper over the private CGVirtualDisplay classes. Nothing else may touch them.
        .target(name: "CVirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]),
        // Pure logic: no AppKit, no Metal, no I/O. Everything here is unit tested.
        .target(name: "HorizonCore", swiftSettings: swift5),
        .target(name: "HorizonRender", dependencies: ["HorizonCore"], swiftSettings: swift5),
        .target(name: "HorizonSystem", dependencies: ["HorizonCore", "CVirtualDisplay"], swiftSettings: swift5),
        // The glasses' own settings and buttons. Read-only unless the user turns the buttons on.
        .target(name: "HorizonGlasses", dependencies: ["HorizonCore"], swiftSettings: swift5, linkerSettings: [.linkedFramework("IOKit")]),
        // Gives the buttons back to the glasses if Horizon dies while it has them. Ships next to the app's executable.
        .executableTarget(name: "horizon-guardian", dependencies: ["HorizonGlasses"], swiftSettings: swift5),
        .executableTarget(name: "Horizon", dependencies: ["HorizonCore", "HorizonRender", "HorizonSystem"], swiftSettings: swift5),
        .executableTarget(name: "horizon-probe", dependencies: ["HorizonCore", "HorizonRender", "HorizonSystem"], swiftSettings: swift5),
        .testTarget(name: "HorizonCoreTests", dependencies: ["HorizonCore"], resources: [.copy("Fixtures")], swiftSettings: swift5),
        .testTarget(name: "HorizonRenderTests", dependencies: ["HorizonRender", "HorizonCore"], swiftSettings: swift5),
        // A stand-in for the app that a test can kill.
        .executableTarget(name: "HorizonGlassesTestHost", dependencies: ["HorizonGlasses"], path: "Tests/HorizonGlassesTestHost", swiftSettings: swift5),
        .testTarget(name: "HorizonGlassesTests", dependencies: ["HorizonGlasses", "horizon-guardian", "HorizonGlassesTestHost"], swiftSettings: swift5),
    ]
)
