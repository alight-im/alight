import Foundation
import Kten

/// Writes events as Kten frames to a stream: a source frame first, then one
/// record frame per event (``LogFrame``), with this backend's own sequence
/// numbers. For a pipe, a socket or a file another program reads; a
/// process's spool is a ``LogSpool``.
public final class KtenLogBackend: LogBackend, @unchecked Sendable {
  /// The source the frames name.
  public let source: LogSource
  private let writeFrame: @Sendable (Data) -> Void
  private let lock = NSLock()
  private var nextSequence: UInt64 = 1
  private var wroteSource = false

  /// A backend writing frames for `source` through `writeFrame`; by default
  /// to standard output.
  public init(source: LogSource, writeFrame: @escaping @Sendable (Data) -> Void = KtenLogBackend.writeStandardOutput) {
    self.source = source
    self.writeFrame = writeFrame
  }

  /// Writes bytes to standard output.
  public static func writeStandardOutput(_ data: Data) {
    FileHandle.standardOutput.write(data)
  }

  public func write(_ event: LogEvent) {
    let encoded: Data
    do {
      encoded = try KtenEncoder().encode(event)
    } catch {
      TextLogBackend.writeStandardError("Kten log backend: an event could not be encoded: \(error)")
      return
    }
    lock.lock()
    defer { lock.unlock() }
    if !wroteSource {
      do {
        writeFrame(try LogFrame.source(source))
        wroteSource = true
      } catch {
        TextLogBackend.writeStandardError("Kten log backend: the source could not be encoded: \(error)")
        return
      }
    }
    writeFrame(LogFrame.record(kind: .event, sequence: nextSequence, event: encoded))
    nextSequence += 1
  }
}
