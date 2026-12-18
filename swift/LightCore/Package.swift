// swift-tools-version: 6.2
// LightCore: the Swift face of core/ (ADR 0001). Run scripts/build-core.sh first;
// it writes Frameworks/CLightCore.xcframework, which this package links.
import PackageDescription

let package = Package(
    name: "LightCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LightCore", targets: ["LightCore"]),
        .executable(name: "lightcore-probe", targets: ["lightcore-probe"]),
    ],
    targets: [
        .binaryTarget(name: "CLightCore", path: "Frameworks/CLightCore.xcframework"),
        .target(
            name: "LightCore",
            dependencies: ["CLightCore"],
            linkerSettings: [
                // What the Go runtime and its resolver need on Darwin.
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security"),
                .linkedLibrary("resolv"),
            ]
        ),
        .executableTarget(name: "lightcore-probe", dependencies: ["LightCore"]),
        .testTarget(name: "LightCoreTests", dependencies: ["LightCore"]),
    ]
)
