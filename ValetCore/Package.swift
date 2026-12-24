// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ValetCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "ValetCore", targets: ["ValetCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "ValetCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "ValetCoreTests",
            dependencies: ["ValetCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
