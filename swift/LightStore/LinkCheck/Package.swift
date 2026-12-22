// swift-tools-version: 6.2
// Proves that LightCore and LightStore can live in one binary (docs/findings/storage.md).
// A package of its own, so that LightStore does not depend on LightCore. Run
// scripts/build-core.sh and swift/LightStore/build-sqlcipher.sh first.
import PackageDescription

let package = Package(
    name: "LinkCheck",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "../../LightCore"),
        .package(path: ".."),
    ],
    targets: [
        .target(name: "CGoSQLite"),
        .executableTarget(
            name: "store-link-check",
            dependencies: [
                "CGoSQLite",
                .product(name: "LightCore", package: "LightCore"),
                .product(name: "LightStore", package: "LightStore"),
            ]
        ),
    ]
)
