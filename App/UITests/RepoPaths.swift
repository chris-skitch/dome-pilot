import Foundation

/// Folders inside this repo's ignored `build/` directory, where the UI tests save
/// screenshots. Worked out from this file's own location, so it works in any clone.
enum RepoPaths {
    static func build(_ subpath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // App/UITests
            .deletingLastPathComponent()   // App
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("build")
            .appendingPathComponent(subpath)
    }
}
