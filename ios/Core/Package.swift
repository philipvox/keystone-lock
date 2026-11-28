// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "KeystoneCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "KeystoneCore", targets: ["KeystoneCore"])
    ],
    targets: [
        .target(name: "KeystoneCore"),
        .testTarget(name: "KeystoneCoreTests", dependencies: ["KeystoneCore"])
    ]
)
