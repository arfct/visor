// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Visor",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [
        .executable(name: "Visor", targets: ["Visor"]),
        .library(name: "VisorCore", targets: ["VisorCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.5"),
    ],
    targets: [
        .target(name: "VisorCore"),
        .executableTarget(
            name: "Visor",
            dependencies: ["VisorCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "VisorCoreTests", dependencies: ["VisorCore"], resources: [.copy("Fixtures")]),
    ]
)
