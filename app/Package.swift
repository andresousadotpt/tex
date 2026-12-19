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
    dependencies: [
        // In-app updates. bundle.sh embeds Sparkle.framework in Contents/Frameworks.
        .package(url: "https://github.com/sparkle-project/Sparkle", .upToNextMinor(from: "2.11.0")),
    ],
    targets: [
        .executableTarget(
            name: "TexApp",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/TexApp",
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Sparkle.framework is loaded from Tex.app/Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(
            name: "TexAppTests",
            dependencies: ["TexApp"],
            path: "Tests/TexAppTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
