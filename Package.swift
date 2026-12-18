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
      // The vendored highlight.js and its licence. The script is compiled in through EmbeddedHighlightJS.swift,
      // written by scripts/embed-highlightjs.sh, so the binary needs no resource bundle. The vendored Mermaid library is
      // not compiled in: scripts/build-app.sh puts it in the handler app, where the viewer reads it when needed.
      exclude: ["Resources"]
    ),
    .target(name: "RexmdScroll"),
    .target(name: "RexmdRender", dependencies: ["RexmdLayout", "RexmdScroll"]),
    .target(
      name: "RexmdViewer",
      dependencies: ["RexmdTerminal", "RexmdDocument", "RexmdLayout", "RexmdRender", "RexmdScroll", "RexmdSetup", "CShm"]
    ),
    .target(name: "RexmdSetup"),
    .executableTarget(name: "rexmd", dependencies: ["RexmdViewer", "RexmdSetup", "RexmdLayout"]),
    .executableTarget(name: "RexmdHandler", dependencies: ["RexmdSetup"]),
    .testTarget(name: "RexmdTerminalTests", dependencies: ["RexmdTerminal"]),
    .testTarget(name: "RexmdDocumentTests", dependencies: ["RexmdDocument"]),
    .testTarget(name: "RexmdLayoutTests", dependencies: ["RexmdLayout"]),
    .testTarget(
      name: "RexmdRenderTests",
      dependencies: [
        "RexmdRender", "RexmdLayout", "RexmdDocument", "RexmdTerminal", "RexmdScroll",
        // For the compatibility harness's independent plain-text reading of each document.
        .product(name: "cmark-gfm", package: "swift-cmark"),
        .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
      ]),
    .testTarget(name: "RexmdScrollTests", dependencies: ["RexmdScroll"]),
    .testTarget(name: "RexmdViewerTests", dependencies: ["RexmdViewer"]),
    .testTarget(name: "RexmdSetupTests", dependencies: ["RexmdSetup"]),
  ]
)
