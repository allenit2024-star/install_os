// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacOSInstaller",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacOSInstaller", targets: ["MacOSInstaller"])
    ],
    targets: [
        .executableTarget(
            name: "MacOSInstaller",
            path: "Sources/MacOSInstaller",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "MacOSInstallerTests",
            dependencies: ["MacOSInstaller"],
            path: "Tests/MacOSInstallerTests"
        )
    ]
)
