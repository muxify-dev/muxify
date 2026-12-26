// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MuxifyPanes",
    platforms: [.macOS(.v14), .iOS("16.4")],
    products: [
        .library(name: "PaneCore", targets: ["PaneCore"]),
        .library(name: "TmuxPanes", targets: ["TmuxPanes"]),
    ],
    targets: [
        .target(name: "PaneCore"),
        .target(name: "TmuxPanes", dependencies: ["PaneCore"]),
        .testTarget(name: "TmuxPanesTests", dependencies: ["PaneCore", "TmuxPanes"],
                    resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
