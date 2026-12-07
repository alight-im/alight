import TarwinDiagnosticsKernel

/// Result of one bounded step of the logger service's user-log fan-in.
public enum LoggerUserLogStepResult: Equatable, Sendable {
  /// Every per-CPU ring had no complete newer record.
  case empty
  /// One record was accepted by the output sink.
  case progress
  /// The output sink refused the complete record. Neither the ring position
  /// nor sequence-loss accounting advanced, so a retry sees the same evidence.
  case backpressure
  /// Ring sequence evidence went backwards. User log rings are kernel-backed
  /// transport, so this is input corruption rather than application behavior
  /// the logger may silently skip.
  case invalid
}

/// One fair consumer over every per-CPU `Log.write` ring published by the
/// kernel's diagnostics space.
///
/// A ring position is service state rather than shared consumer state because
/// the kernel's overwrite ring deliberately has no consumer tail: a full ring
/// must keep the newest records even before a logger is running. A newly
/// constructed reader therefore starts at each ring's current head. This is
/// the replacement-service rule: retained old records are not replayed as if
/// a predecessor had never logged them, while records published after attach
/// are drained exactly once. Sequence gaps caused by kernel overwrite are
/// counted monotonically as transport loss.
///
/// The step is fair across rings. It inspects each ring at most once, takes
/// at most one record, and resumes after the ring that made progress. Output
/// backpressure is exact: the trial position is committed only after the sink
/// accepts the stable copied record.
public struct LoggerUserLogFanIn {
  public let reader: UserLogReader
  private var positions: [UInt64]
  private var expectedSequences: [UInt64]
  private var haveSequences: [Bool]
  private var nextRing = 0
  /// Records known missing because a ring overwrite advanced the sequence
  /// before the service could read them. This is transport evidence and is
  /// never reset.
  public private(set) var lostRecords: UInt64 = 0

  /// Bind the canonical shared user-log region. Nil when its directory or
  /// geometry is not the version-1 kernel layout. The service must keep the
  /// mapping alive for as long as it uses this value.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let reader = UserLogReader(mapping: mapping) else { return nil }
    self.reader = reader
    positions = []
    positions.reserveCapacity(reader.rings)
    expectedSequences = [UInt64](repeating: 0, count: reader.rings)
    haveSequences = [Bool](repeating: false, count: reader.rings)
    for ring in 0..<reader.rings {
      positions.append(reader.head(ofRing: ring))
    }
  }

  /// The number of per-CPU rings in this fan-in.
  public var rings: Int { reader.rings }

  /// Publish the shared sleeping indication. The service performs this store
  /// before one final empty scan; publication after it wakes the service
  /// through the kernel diagnostics composition.
  public func announceWaiting() {
    reader.announceWaiting()
  }

  /// Read at most one copied record. `scratch` must be service-owned storage
  /// of at least the canonical maximum record size. The sink receives the
  /// ring number, validated record facts and the stable scratch bytes; those
  /// bytes remain valid only for the sink call. Returning false from the
  /// sink is output backpressure, never consumption.
  public mutating func step(
    scratch: UnsafeMutableRawBufferPointer,
    sink: (Int, UserLogRecord, UnsafeRawBufferPointer) -> Bool
  ) -> LoggerUserLogStepResult {
    guard scratch.count >= UserLogLayout.maximumRecordBytes else { return .invalid }
    var empty = 0
    var ring = nextRing
    while empty < reader.rings {
      var trial = positions[ring]
      if let record = reader.next(ring: ring, position: &trial, into: scratch) {
        let expected = expectedSequences[ring]
        if haveSequences[ring], record.sequence < expected { return .invalid }
        let newlyLost: UInt64
        if haveSequences[ring] {
          newlyLost = record.sequence - expected
        } else {
          // A sequence is the count of writes made on this ring before this
          // record. If the first readable record is not zero, overwrite
          // happened before this service attached or while it was absent.
          newlyLost = record.sequence
        }
        let raw = UnsafeRawBufferPointer(scratch)
        guard sink(ring, record, raw) else { return .backpressure }
        positions[ring] = trial
        expectedSequences[ring] = record.sequence &+ 1
        haveSequences[ring] = true
        if newlyLost != 0 {
          lostRecords = lostRecords > UInt64.max - newlyLost
            ? UInt64.max : lostRecords + newlyLost
        }
        nextRing = (ring + 1) % reader.rings
        return .progress
      }
      empty += 1
      ring = (ring + 1) % reader.rings
    }
    return .empty
  }
}
