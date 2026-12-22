// swift-tools-version: 6.2
// LightStore: the encrypted message store (ADR 0004, ADR 0008). Run
// build-sqlcipher.sh first; it writes Vendor/, which CSQLCipher compiles.
import PackageDescription

let package = Package(
    name: "LightStore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LightStore", targets: ["LightStore"]),
        .executable(name: "lightstore-probe", targets: ["lightstore-probe"]),
    ],
    targets: [
        .target(
            name: "CSQLCipher",
            // SQLite defines this itself without SQLITE_DEBUG, but too late for the assert
            // that the CoreFoundation module brings in, so a debug build would not compile.
            cSettings: [.define("NDEBUG")],
            linkerSettings: [
                // CommonCrypto's random source, and SQLCipher's version lookup of the provider.
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(name: "LightStore", dependencies: ["CSQLCipher"]),
        .executableTarget(name: "lightstore-probe", dependencies: ["LightStore"]),
        .testTarget(name: "LightStoreTests", dependencies: ["LightStore"], resources: [.copy("Fixtures")]),
    ]
)
