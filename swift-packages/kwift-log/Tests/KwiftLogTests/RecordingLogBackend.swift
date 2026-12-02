import Foundation
import KwiftLog

/// Shared storage behind the test backend.
final class LogEventRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var storedEvents: [LogEvent] = []

  var events: [LogEvent] {
    lock.lock()
    defer { lock.unlock() }
    return storedEvents
  }

  func append(_ event: LogEvent) {
    lock.lock()
    storedEvents.append(event)
    lock.unlock()
  }
}

/// Backend that records events in memory.
struct RecordingLogBackend: LogBackend {
  let recorder: LogEventRecorder

  func write(_ event: LogEvent) {
    recorder.append(event)
  }
}

/// Installs a recorder as the only backend and restores default logging afterward.
func withRecordingLog<T>(_ body: (LogEventRecorder) throws -> T) rethrows -> T {
  let recorder = LogEventRecorder()
  LogRuntime.configure { configuration in
    configuration.defaultMinimumLevel = .trace
    configuration.subsystemMinimumLevels = [:]
    configuration.backends = [RecordingLogBackend(recorder: recorder)]
  }
  defer { LogRuntime.resetToDefaults() }
  return try body(recorder)
}
