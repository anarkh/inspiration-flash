// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MenuBarHosts",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MenuBarHosts", targets: ["MenuBarHosts"]),
        .executable(name: "HostsWriter", targets: ["HostsWriter"])
    ],
    targets: [
        .target(name: "HostsCore"),
        .executableTarget(name: "MenuBarHosts", dependencies: ["HostsCore"]),
        .executableTarget(name: "HostsWriter", dependencies: ["HostsCore"]),
        .executableTarget(name: "HostSessionFixture", dependencies: ["HostsCore"], path: "Tests/Support/HostSessionFixture"),
        .testTarget(name: "HostsCoreTests", dependencies: ["HostsCore"]),
        .testTarget(name: "MenuBarHostsTests", dependencies: ["MenuBarHosts", "HostSessionFixture"])
    ]
)
