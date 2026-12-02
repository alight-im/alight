/// Terminal evidence for one item of queued GPU work. `finished` means the
/// driver has positive evidence that exact work completed; `failed` means the
/// work is terminally complete without success. Queueing, dispatching or the
/// arrival of a deadline is never terminal evidence.
public enum GpuWorkTerminal: UInt8, Equatable {
  case finished = 1
  case failed = 2
}

/// One ordered terminal transition at the head of a timeline's work order.
/// The driver maps the outcome to its family completion or failure protocol;
/// this type never reinterprets failure as successful completion.
public struct GpuCompletionEvent: Equatable {
  public let sequence: UInt64
  public let signalValue: UInt64
  public let terminal: GpuWorkTerminal

  fileprivate init(sequence: UInt64, signalValue: UInt64, terminal: GpuWorkTerminal) {
    self.sequence = sequence
    self.signalValue = signalValue
    self.terminal = terminal
  }
}

/// Caller-owned fixed storage for one outstanding sequence position. Drivers
/// provision the buffer once for a queue generation; the sequencer never
/// allocates, copies it or retains completion history after publication.
public struct GpuCompletionRecord: Equatable {
  public var sequence: UInt64
  public var signalValue: UInt64
  public var terminal: UInt8

  public init() {
    sequence = 0
    signalValue = 0
    terminal = 0
  }
}

private let gpuCompletionEmpty: UInt8 = 0
private let gpuCompletionFinished = GpuWorkTerminal.finished.rawValue
private let gpuCompletionFailed = GpuWorkTerminal.failed.rawValue

/// How much completion ordering the hardware or firmware honestly exposes.
/// Exact-order evidence that arrives out of order is transport or device
/// corruption and faults the lane. Uncertain evidence may arrive out of order,
/// but publication is still held until every earlier submission is terminal.
public enum GpuCompletionOrderKind: Equatable {
  case exactExecution
  case uncertainExecution
}

public enum GpuCompletionAdmissionStatus: Equatable {
  case admitted
  case full
  case nonmonotonicSignal
  case sequenceSpaceExhausted
  case storageCorruption
  case faulted
  case retired
}

public struct GpuCompletionAdmission: Equatable {
  public let status: GpuCompletionAdmissionStatus
  public let sequence: UInt64

  fileprivate init(_ status: GpuCompletionAdmissionStatus, sequence: UInt64 = 0) {
    self.status = status
    self.sequence = sequence
  }
}

public enum GpuCompletionUpdateStatus: Equatable {
  /// One or more head-of-order events were published through the callback.
  case published
  /// The terminal evidence is valid but earlier work remains uncertain.
  case retained
  /// The completion does not name live pending work in this generation; the
  /// lane is now faulted and must drain rather than accepting more evidence.
  case invalid
  /// Completion evidence was already found corrupt or noncanonical.
  case faulted
  /// The queue generation has already been reset or retired.
  case retired
}

public struct GpuCompletionUpdate: Equatable {
  public let status: GpuCompletionUpdateStatus
  public let publishedCount: Int

  fileprivate init(_ status: GpuCompletionUpdateStatus, publishedCount: Int = 0) {
    self.status = status
    self.publishedCount = publishedCount
  }
}

/// Fixed-order completion sequencer for one queue generation and one timeline
/// order. It closes the gap between device completion evidence and fence
/// signaling: a later completion may be remembered, but no event is published
/// until the earliest uncertain earlier work is terminal. The sequencer does
/// not signal a fence itself; the serialized driver callback receives events
/// in exact submission order and performs the family-specific success or
/// failure transition.
///
/// Sequence numbers are nonzero, monotonically increasing and never wrap.
/// Exported signal values are monotonically increasing where present; an item
/// with no signal still participates in execution ordering. Sequence space
/// exhaustion, like a full fixed outstanding window, refuses new publication
/// rather than reusing authority. Reset drains
/// every remaining record once, preserving positive completion evidence for
/// work already known finished while failing work still uncertain.
public struct GpuCompletionOrder: ~Copyable {
  public let kind: GpuCompletionOrderKind
  private let records: UnsafeMutableBufferPointer<GpuCompletionRecord>
  private var oldestSequence: UInt64 = 1
  private var nextSequence: UInt64 = 1
  private var liveCount = 0
  private var highestSignalValue: UInt64
  public private(set) var retired = false
  public private(set) var faulted = false

  public var outstandingCount: Int { liveCount }
  public var nextSubmissionSequence: UInt64 { nextSequence }

  /// Empty storage is mandatory. Accepting dirty bytes as state could make a
  /// reused allocation resurrect completions from an older queue generation.
  public init?(
    storage: UnsafeMutableBufferPointer<GpuCompletionRecord>,
    kind: GpuCompletionOrderKind = .uncertainExecution,
    initialSignalValue: UInt64 = 0
  ) {
    guard !storage.isEmpty else { return nil }
    for record in storage where record != GpuCompletionRecord() { return nil }
    records = storage
    self.kind = kind
    highestSignalValue = initialSignalValue
  }

  private func slotIndex(_ sequence: UInt64) -> Int {
    Int(sequence % UInt64(records.count))
  }

  private func live(_ sequence: UInt64) -> Bool {
    liveCount != 0 && sequence >= oldestSequence
      && sequence - oldestSequence < UInt64(liveCount)
  }

  /// Admit work in submission order. The returned sequence is the exact item
  /// later completion evidence must name. `signalValue` is zero when this item
  /// carries no exported fence signal; nonzero values are strictly increasing
  /// on this queue's timeline. Gaps are allowed, regression and reuse are not.
  /// Even a nonsignalling item remains ordering evidence for later signals.
  public mutating func submit(signalValue: UInt64) -> GpuCompletionAdmission {
    guard !retired else { return GpuCompletionAdmission(.retired) }
    guard !faulted else { return GpuCompletionAdmission(.faulted) }
    guard nextSequence != .max else { return GpuCompletionAdmission(.sequenceSpaceExhausted) }
    if signalValue != 0 {
      guard signalValue > highestSignalValue
      else { return GpuCompletionAdmission(.nonmonotonicSignal) }
    }
    guard liveCount < records.count else { return GpuCompletionAdmission(.full) }
    let sequence = nextSequence
    let index = slotIndex(sequence)
    guard records[index] == GpuCompletionRecord()
    else {
      faulted = true
      return GpuCompletionAdmission(.storageCorruption)
    }
    records[index].sequence = sequence
    records[index].signalValue = signalValue
    records[index].terminal = gpuCompletionEmpty
    liveCount += 1
    nextSequence += 1
    if signalValue != 0 { highestSignalValue = signalValue }
    return GpuCompletionAdmission(.admitted, sequence: sequence)
  }

  private mutating func publishContiguous(
    _ publish: (GpuCompletionEvent) -> Void
  ) -> Int {
    var published = 0
    while liveCount != 0 {
      let index = slotIndex(oldestSequence)
      let record = records[index]
      guard record.sequence == oldestSequence,
        record.terminal == gpuCompletionFinished || record.terminal == gpuCompletionFailed
      else { break }
      let terminal: GpuWorkTerminal = record.terminal == gpuCompletionFinished ? .finished : .failed
      publish(GpuCompletionEvent(
        sequence: record.sequence, signalValue: record.signalValue, terminal: terminal))
      records[index] = GpuCompletionRecord()
      oldestSequence += 1
      liveCount -= 1
      published += 1
    }
    return published
  }

  /// Record terminal evidence for one live submission. In exact-order mode an
  /// out-of-order completion is invalid evidence and is not remembered; the
  /// driver must treat the device or transport as faulted. In uncertain mode
  /// valid out-of-order evidence is retained in its fixed slot until all
  /// earlier work is terminal. Duplicate, stale or future sequences are never
  /// completion evidence. Any noncanonical completion faults the lane; reset
  /// teardown still drains the exact outstanding records through `drainForReset`.
  public mutating func complete(
    sequence: UInt64, terminal: GpuWorkTerminal,
    publish: (GpuCompletionEvent) -> Void
  ) -> GpuCompletionUpdate {
    guard !retired else { return GpuCompletionUpdate(.retired) }
    guard !faulted else { return GpuCompletionUpdate(.faulted) }
    guard live(sequence) else {
      faulted = true
      return GpuCompletionUpdate(.invalid)
    }
    let index = slotIndex(sequence)
    guard records[index].sequence == sequence, records[index].terminal == gpuCompletionEmpty
    else {
      faulted = true
      return GpuCompletionUpdate(.invalid)
    }
    if kind == .exactExecution && sequence != oldestSequence {
      faulted = true
      return GpuCompletionUpdate(.invalid)
    }
    records[index].terminal = terminal == .finished ? gpuCompletionFinished : gpuCompletionFailed
    guard sequence == oldestSequence else { return GpuCompletionUpdate(.retained) }
    return GpuCompletionUpdate(.published, publishedCount: publishContiguous(publish))
  }

  /// Terminal reset or epoch teardown. Every outstanding item is published
  /// exactly once in submission order. Evidence already recorded as finished
  /// remains finished; still-pending work fails. The generation then retires:
  /// a replacement context must use fresh storage/state rather than reviving
  /// this sequence or accepting further submissions.
  @discardableResult
  public mutating func drainForReset(_ publish: (GpuCompletionEvent) -> Void) -> Int {
    guard !retired else { return 0 }
    retired = true
    var published = 0
    while liveCount != 0 {
      let index = slotIndex(oldestSequence)
      let record = records[index]
      guard record.sequence == oldestSequence else { break }
      let terminal: GpuWorkTerminal = record.terminal == gpuCompletionFinished ? .finished : .failed
      publish(GpuCompletionEvent(
        sequence: record.sequence, signalValue: record.signalValue, terminal: terminal))
      records[index] = GpuCompletionRecord()
      oldestSequence += 1
      liveCount -= 1
      published += 1
    }
    return published
  }
}
