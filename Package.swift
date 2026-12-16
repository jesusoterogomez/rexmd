// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "rexmd",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "rexmd", targets: ["rexmd"]),
    .executable(name: "RexmdHandler", targets: ["RexmdHandler"]),
  ],
  dependencies: [
    // Head of the `gfm` branch, pinned by revision.
    .package(url: "https://github.com/swiftlang/swift-cmark", revision: "437611671145d47e6d9679761b8a5987766f4ae5"),
  ],
  targets: [
    .target(name: "CShm"),
    .target(name: "RexmdTerminal"),
    .target(
      name: "RexmdDocument",
      dependencies: [
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
      ]
    ),
    .target(
      name: "RexmdLayout",
      dependencies: ["RexmdDocument", "RexmdTerminal"],
      // highlight.js and its licence, loaded through `Bundle.module`.
      resources: [.copy("Resources/highlight.min.js"), .copy("Resources/THIRD_PARTY_NOTICES")]
    ),
    .target(name: "RexmdScroll"),
    .target(name: "RexmdRender", dependencies: ["RexmdLayout", "RexmdScroll"]),
    .target(
      name: "RexmdViewer",
      dependencies: ["RexmdTerminal", "RexmdDocument", "RexmdLayout", "RexmdRender", "RexmdScroll", "CShm"]
    ),
    .target(name: "RexmdSetup"),
    .executableTarget(name: "rexmd", dependencies: ["RexmdViewer", "RexmdSetup"]),
    .executableTarget(name: "RexmdHandler", dependencies: ["RexmdSetup"]),
    .testTarget(name: "RexmdTerminalTests", dependencies: ["RexmdTerminal"]),
    .testTarget(name: "RexmdDocumentTests", dependencies: ["RexmdDocument"]),
    .testTarget(name: "RexmdLayoutTests", dependencies: ["RexmdLayout"]),
    .testTarget(name: "RexmdRenderTests", dependencies: ["RexmdRender"]),
    .testTarget(name: "RexmdScrollTests", dependencies: ["RexmdScroll"]),
    .testTarget(name: "RexmdViewerTests", dependencies: ["RexmdViewer"]),
    .testTarget(name: "RexmdSetupTests", dependencies: ["RexmdSetup"]),
  ]
)
