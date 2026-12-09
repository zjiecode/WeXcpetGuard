// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WeXcpetGuard",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "WeXcpetGuard", targets: ["WeXcpetGuard"])],
    targets: [
        .target(name: "MacSensors", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "ThermalCore", dependencies: ["MacSensors"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "WeXcpetGuard", dependencies: ["ThermalCore"]),
        .testTarget(name: "ThermalCoreTests", dependencies: ["ThermalCore"]),
    ]
)
