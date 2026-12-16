import Foundation

/// The URL of `Tests/Fixtures/<name>`, found from this file's location. Only RexmdDocumentTests sees this
/// helper; another test target that needs fixtures needs its own copy.
func fixture(_ name: String) -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
    .appendingPathComponent(name)
}
