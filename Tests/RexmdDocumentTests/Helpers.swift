import Foundation

/// The URL of `Tests/Fixtures/<name>`, found from this file's location so every test target can use it.
func fixture(_ name: String) -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures")
    .appendingPathComponent(name)
}
