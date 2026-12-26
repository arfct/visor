// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Visor",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .executable(name: "Visor", targets: ["Visor"]),
        .library(name: "VisorCore", targets: ["VisorCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.5"),
        // The feedback sheet. ios/project.yml pins the same commit: both resolve it into one build.
        .package(url: "https://github.com/arfct/revision", revision: "ee7026281971bba27eac4129ef8bc3f9cd5365f8"),
    ],
    targets: [
        .target(name: "VisorCore"),
        .executableTarget(
            name: "Visor",
            dependencies: ["VisorCore", .product(name: "SwiftTerm", package: "SwiftTerm"),
                           .product(name: "Revision", package: "revision")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "VisorCoreTests", dependencies: ["VisorCore"], resources: [.copy("Fixtures")]),
    ]
)
