import Foundation
import XCTest

/// Removes a file or directory a test created, failing the test when the removal fails.
/// A path that was never created is left alone.
func removeTestItem(atPath path: String, file: StaticString = #filePath, line: UInt = #line) {
    guard FileManager.default.fileExists(atPath: path) else { return }
    do {
        try FileManager.default.removeItem(atPath: path)
    } catch {
        XCTFail("cannot remove \(path): \(error)", file: file, line: line)
    }
}
