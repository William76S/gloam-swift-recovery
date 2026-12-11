// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Gloam",
    platforms: [.iOS("16.6"), .macOS(.v13)],
    products: [
        .library(name: "GloamKit", targets: ["GloamKit"]),
        .executable(name: "GloamStudio", targets: ["GloamStudio"])
    ],
    targets: [
        .target(name: "GloamKit", resources: [.copy("Resources")]),
        .executableTarget(name: "GloamStudio", dependencies: ["GloamKit"]),
        .executableTarget(name: "GloamCheck", dependencies: ["GloamKit"], path: "Tests/GloamKitTests")
    ]
)
