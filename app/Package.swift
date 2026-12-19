// swift-tools-version: 6.0
import PackageDescription

// The product is deliberately NOT named "Tex"/"tex": macOS filesystems are case-insensitive,
// so a build output called `Tex` would also answer to `tex` (the daemon CLI's name).
// bundle.sh copies the TexApp binary to Tex.app/Contents/MacOS/Tex.
let package = Package(
    name: "TexApp",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "TexApp", targets: ["TexApp"]),
    ],
    targets: [
        .executableTarget(
            name: "TexApp",
            path: "Sources/TexApp",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TexAppTests",
            dependencies: ["TexApp"],
            path: "Tests/TexAppTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
