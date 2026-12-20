// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Centroid",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CentroidMeasure", targets: ["CentroidMeasure"]),
        .library(name: "CentroidCore", targets: ["CentroidCore"]),
        .library(name: "CentroidStore", targets: ["CentroidStore"]),
        .library(name: "CentroidAppModel", targets: ["CentroidAppModel"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "4.0.0" ..< "5.0.0"),
    ],
    targets: [
        // Pure geometry, metrics and scoring. Foundation only, no I/O.
        .target(name: "CentroidMeasure"),
        // Domain records and rules: equipment history, usage ledger, care. No I/O.
        .target(name: "CentroidCore", dependencies: ["CentroidMeasure"]),
        // SQLite on Linux. Apple platforms use the SDK's SQLite3 module instead.
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite",
            providers: [.apt(["libsqlite3-dev"])]
        ),
        // Local database, media files, sealing of private fields, export and backup.
        .target(
            name: "CentroidStore",
            dependencies: [
                "CentroidCore",
                "CentroidMeasure",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
            ]
        ),
        // Screen state and intents for the SwiftUI app. Observable, UI-framework free,
        // so every screen's logic is tested on any platform.
        .target(name: "CentroidAppModel", dependencies: ["CentroidStore"]),
        // Synthetic target photos for the detection tests. Not in any product.
        .target(name: "CentroidTestSupport", dependencies: ["CentroidMeasure"], path: "Tests/CentroidTestSupport"),
        .testTarget(name: "CentroidMeasureTests", dependencies: ["CentroidMeasure", "CentroidTestSupport"]),
        .testTarget(name: "CentroidCoreTests", dependencies: ["CentroidCore"]),
        .testTarget(name: "CentroidStoreTests", dependencies: ["CentroidStore"]),
        .testTarget(name: "CentroidAppModelTests", dependencies: ["CentroidAppModel", "CentroidTestSupport"]),
    ]
)
