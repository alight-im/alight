import Synchronization

/// One 64-byte ring record copied out of shared memory: thirty-two
/// little-endian words. Copying once before interpreting is what keeps a
/// malicious or racing peer from changing the operands mid-validation;
/// the record in hand is the operation, whatever the shared bytes do next.
public struct RingRecord {
  public var words = InlineArray<32, UInt32>(repeating: 0)
  public init() {}
}

/// The outcome of one step of a ring endpoint: a record transferred, the
/// peer not yet caught up, or a peer whose mapping fails the wire
/// contract. `notifyPeer` reports whether the transfer crossed the peer's
/// idle flag, which is the one condition a notification may be sent on.
public enum RingStep: Equatable {
  case transferred(notifyPeer: Bool)
  case wait, invalidPeer, wrongSide
  /// Never produced: a ring carries any number of entries over its life
  /// (A.4, TW-033). The case remains only until the packages that still
  /// name it in a switch stop doing so.
  case exhausted
}

/// Exactly one endpoint owns each local cursor (serialize concurrent
/// callers outside this type). The caller pins a little-endian shared
/// mapping of initialized atomic words until both endpoints detach.
@safe
public struct RingEndpoint: ~Copyable {
  private let words: UnsafeBufferPointer<Atomic<UInt32>>
  private let geometry: RingGeometry
  private let completion: Bool
  private let producer: Bool
  private let control: Int
  private var local: UInt32 = 0
  private var lastPeer: UInt32 = 0
  private var failed = false
  /// A.4: a side that polls the peer's cursor is busy and never declares
  /// itself idle, so the peer has no reason to send a notification.
  private var busy = false

  /// Attach while the new ring is quiescent, with every index at zero.
  /// Never reinterpret a reset mapping as a new channel with the same peer.
  public init?(fresh words: UnsafeBufferPointer<Atomic<UInt32>>, completion: Bool, producer: Bool) {
    unsafe self.init(words, completion: completion, producer: producer, at: 0)
  }

  /// Attach to a quiescent, empty ring whose two indices both stand at
  /// `start`. Indices are free-running, so any value is a valid position for
  /// an empty ring; `init(fresh:)` is the one a kernel-initialized mapping
  /// has.
  init?(
    _ words: UnsafeBufferPointer<Atomic<UInt32>>, completion: Bool, producer: Bool,
    at start: UInt32
  ) {
    guard words.count >= 1024, MemoryLayout<Atomic<UInt32>>.stride == 4,
      let base = words.baseAddress, UInt(bitPattern: base) & 63 == 0
    else { return nil }
    let magic = unsafe words[0].load(ordering: .acquiring)
    let info = unsafe words[1].load(ordering: .acquiring)
    let geometry = unsafe RingGeometry(
      count: words[2].load(ordering: .acquiring), stride: words[3].load(ordering: .acquiring))
    guard ringHeaderAllowed(magic, UInt16(truncatingIfNeeded: info), UInt16(info >> 16)),
      UInt64(words.count) <= UInt64.max / 4, geometry.fits(UInt64(words.count) * 4)
    else { return nil }
    let head = Int(completion ? RingFormat.completionProducer : RingFormat.requestProducer) / 4
    for line in 0..<4 {
      let expected = line < 2 ? start : 0
      if unsafe words[head + 16 * line].load(ordering: .acquiring) != expected { return nil }
    }
    local = start
    lastPeer = start
    unsafe self.words = words
    self.geometry = geometry
    self.completion = completion
    self.producer = producer
    control = head
  }

  private var cursor: Int { producer ? control : control + 16 }
  private var peerCursor: Int { producer ? control + 16 : control }
  private var idle: Int { cursor + 32 }
  private var peerIdle: Int { peerCursor + 32 }
  var isPortCompletionProducer: Bool { completion && producer && geometry.stride == 64 }
  public var isPortCompletionReader: Bool { completion && !producer && geometry.stride == 64 }
  fileprivate var geometryCount: UInt32 { geometry.count }
  var completionMapping: UInt { unsafe UInt(bitPattern: words.baseAddress) }
  var publishedThrough: UInt32 { local }

  /// Whether this side polls instead of waiting for notifications.
  public var isBusy: Bool { busy }

  /// Enter or leave the busy (polling) state. The caller must come back to
  /// the ring on its own for as long as it is busy: the peer is told nothing
  /// is waiting for it. Leaving does not declare idleness; the next attempt
  /// that finds nothing to do does, with its usual re-check.
  public mutating func setBusy(_ value: Bool) {
    busy = value
    if value { unsafe words[idle].store(0, ordering: .sequentiallyConsistent) }
  }

  /// Consumption may advance up to the last published index, but cannot
  /// move backwards or acknowledge future data.
  mutating func consumedThrough(armNotification: Bool) -> UInt32? {
    guard isPortCompletionProducer, !failed else { return nil }
    // Publish idle before sampling the peer. Either this read sees its
    // advance, or its post-publication idle check observes the request.
    if armNotification && !busy && lastPeer != local {
      unsafe words[idle].store(1, ordering: .sequentiallyConsistent)
    }
    let seen = unsafe words[peerCursor].load(ordering: .sequentiallyConsistent)
    guard ringConsumerValid(lastPeer, seen, local) else {
      failed = true
      unsafe words[idle].store(0, ordering: .releasing)
      return nil
    }
    lastPeer = seen
    if seen == local { unsafe words[idle].store(0, ordering: .releasing) }
    return seen
  }

  fileprivate mutating func peerReady() -> RingStep? {
    if failed { return .invalidPeer }
    // Pairs with the peer's publish-then-check-idle sequence. The SC
    // ordering rules out both sides observing their old values.
    for attempt in 0..<2 {
      let seen = unsafe words[peerCursor].load(ordering: .sequentiallyConsistent)
      let valid =
        producer
        ? ringConsumerValid(lastPeer, seen, local)
        : ringProducerValid(lastPeer, seen, local, geometry.count)
      guard valid else {
        failed = true
        unsafe words[idle].store(0, ordering: .releasing)
        return .invalidPeer
      }
      lastPeer = seen
      if producer ? local &- seen < geometry.count : seen != local {
        unsafe words[idle].store(0, ordering: .releasing)
        return nil
      }
      if busy { return .wait }
      if attempt == 0 { unsafe words[idle].store(1, ordering: .sequentiallyConsistent) }
    }
    // Wait on a latched Event: a signal before the caller sleeps persists.
    return .wait
  }

  fileprivate mutating func publish() -> RingStep {
    local &+= 1
    unsafe words[cursor].store(local, ordering: .sequentiallyConsistent)
    return .transferred(notifyPeer: unsafe words[peerIdle].load(ordering: .sequentiallyConsistent) != 0)
  }

  /// Write one record at the producer cursor and publish it. The record's
  /// words are stored before the cursor is released, so the consumer never
  /// observes a half-written record; the answer reports whether the peer was
  /// idle, which is the one condition a notification may be sent on.
  public mutating func push(_ record: borrowing RingRecord) -> RingStep {
    guard producer else { return .wrongSide }
    if let error = peerReady() { return error }
    let first = Int(geometry.offset(local, completion)) / 4
    for i in 0..<Int(geometry.stride / 4) {
      unsafe words[first + i].store(record.words[i], ordering: .relaxed)
    }
    return publish()
  }

  /// Returns a private copy. Validate every operand before acting on it;
  /// a hostile peer may modify any shared word at any time.
  public mutating func pop(into record: inout RingRecord) -> RingStep {
    guard !producer else { return .wrongSide }
    if let error = peerReady() { return error }
    copyAtCursor(into: &record)
    return publish()
  }

  fileprivate func copyAtCursor(into record: inout RingRecord) {
    let first = Int(geometry.offset(local, completion)) / 4
    record = RingRecord()
    for i in 0..<Int(geometry.stride / 4) {
      record.words[i] = unsafe words[first + i].load(ordering: .relaxed)
    }
  }
}

/// Why a kernel consumption pass over a submission ring stopped: the
/// producer went idle or caught up, a backend answered capacity and the
/// record stays in the ring, the pass spent its bounded budget, or the
/// peer's mapping is terminally invalid.
public enum SubmissionStop {
  case idle, capacity, budget, invalidPeer
  /// Never produced; see `RingStep.exhausted`.
  case exhausted
}

/// The tally of one consumption pass: how many records were carried out,
/// whether the peer must be notified and why the pass stopped. The caller
/// acts on the notification after the ring's locks are dropped.
public struct SubmissionBatch {
  public let count: UInt32
  public let notifyPeer: Bool
  public let stop: SubmissionStop
}

/// One kernel reader per fresh, pinned port mapping. On backend pressure,
/// hold the private copy without acknowledging the caller's submission.
public struct PortSubmissions: ~Copyable {
  private var endpoint: RingEndpoint
  private var held: RingRecord?
  public init?(fresh words: UnsafeBufferPointer<Atomic<UInt32>>) {
    unsafe self.init(words, at: 0)
  }

  /// See `RingEndpoint.init(_:completion:producer:at:)`.
  init?(_ words: UnsafeBufferPointer<Atomic<UInt32>>, at start: UInt32) {
    guard let ep = unsafe RingEndpoint(words, completion: false, producer: false, at: start),
      ep.isPortRequestReader
    else { return nil }
    endpoint = ep
  }

  /// Poll the submission cursor instead of asking the producer for a
  /// notification (see `RingEndpoint.setBusy`).
  public mutating func setBusy(_ value: Bool) { endpoint.setBusy(value) }
  public var isBusy: Bool { endpoint.isBusy }

  /// Both halves must have captured identical geometry before the mapping
  /// was published. A peer changing the header between attaches cannot make
  /// the submission area overlap the completion area.
  public func isPaired(with completion: borrowing RingEndpoint) -> Bool {
    completion.isPortCompletionProducer && completion.completionMapping == endpoint.completionMapping
      && completion.geometryCount == endpoint.geometryCount
  }

  /// Under the submission lock, stage bounded work for a trusted backend.
  /// Return true only after reserving its completion and assuming ownership
  /// of every operand, or committing a terminal error. A false return must
  /// have no side effects. Never re-enter the ring in this callback.
  /// On capacity, retry on backend progress; on budget, schedule another turn.
  public mutating func drain(
    budget: UInt32, capture: (borrowing RingRecord) -> Bool
  ) -> SubmissionBatch {
    var count: UInt32 = 0
    var wake = false
    while count < min(budget, 64) {
      if let step = endpoint.peerReady() {
        let stop: SubmissionStop
        switch step {
        case .wait: stop = .idle
        default: stop = .invalidPeer
        }
        return SubmissionBatch(count: count, notifyPeer: wake, stop: stop)
      }
      if held == nil {
        var copy = RingRecord()
        endpoint.copyAtCursor(into: &copy)
        held = copy
      }
      guard capture(held!) else {
        return SubmissionBatch(count: count, notifyPeer: wake, stop: .capacity)
      }
      held = nil
      if case .transferred(let notify) = endpoint.publish() { wake = wake || notify }
      count += 1
    }
    return SubmissionBatch(count: count, notifyPeer: wake, stop: .budget)
  }
}

extension RingEndpoint {
  fileprivate var isPortRequestReader: Bool { !completion && !producer && geometry.stride == 64 }
}
