// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RopyGlass",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "RopyGlass", targets: ["RopyGlass"])
    ],
    targets: [
        .executableTarget(
            name: "RopyGlass",
            path: "Sources/RopyGlass",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("Quartz"),
                .linkedFramework("Vision"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(name: "RopyGlassTests", dependencies: ["RopyGlass"], swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
