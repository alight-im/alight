import Foundation

/// Lock-protected line storage for sendable backend test closures.
final class LogLineRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }

  func append(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }
}
