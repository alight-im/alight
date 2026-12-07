import TarwinTrace

// The service-side composition boundary between one canonical per-thread
// user trace ring and Perfetto packets (decision OB-115). As in the kernel
// ring compositions, the value owns the ring cursor and the thread's track
// declaration, emits that declaration exactly before the track's first
// accepted event, and propagates output backpressure into the ring sink so
// the shared tail moves only after the complete event packet is accepted.
// The ring's bytes never name the thread: the service labels the track from
// its own association state, because writable user memory cannot
// authenticate itself.

struct UserEventPacket {
  let packet: [UInt8]
  let counterKey: PerfettoCounterKey?
  let counterDeclaration: PerfettoTrackDeclaration?
}

/// One canonical per-thread user trace ring as a Perfetto track.
///
/// `step` borrows the service's one track allocator because counter tracks
/// are interned service-wide: the same `(category, name)` on any thread's
/// ring is the same track, and its descriptor enters the output exactly
/// once, before the first counter event that uses it. A record whose bytes
/// are not the exact shape of the LibTessera operation, whose category or
/// name is not valid UTF-8, whose counter cannot be interned, or whose
/// timestamp goes backwards on this thread's track is invalid evidence and
/// is neither exported nor consumed.
public struct PerfettoUserTraceRing: ~Copyable {
  private var ring: UserTraceServiceRing
  public let declaration: PerfettoTrackDeclaration
  public private(set) var declared = false
  private var lastTime: UInt64 = 0
  private var loss = PerfettoLossExportState()
  /// Numeric service-association annotations repeated on every event of this
  /// track. They describe service-owned identity (for example a thread KOID),
  /// never bytes read from writable user ring memory.
  private let annotations: [(String, UInt64)]

  public var consumed: UInt64 { ring.drain.consumed }
  public var dropped: UInt64 { ring.view.dropped }

  /// Take `mapping` as one user trace ring and allocate its thread track
  /// from the service's one allocator. `label` and `annotations` come from
  /// the service's association state, never from the ring. The annotations
  /// are repeated on every exported record of this thread track so consumers
  /// can join events back to the service identity even when the display label
  /// is localized or augmented. Nil when the mapping is not canonical or the
  /// allocator cannot declare the track.
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    allocator: inout PerfettoTrackAllocator,
    label: String,
    annotations: [(String, UInt64)] = []
  ) {
    guard let ring = UserTraceServiceRing(mapping: mapping),
      let declaration = allocator.declareTrack(label)
    else { return nil }
    self.ring = ring
    self.declaration = declaration
    self.annotations = annotations
  }

  /// The packet of one validated user record for `threadTrack`, or nil when
  /// the record is not exportable evidence: bad UTF-8 in the category or
  /// name, or a counter the allocator cannot intern. A counter carries its
  /// interning key and unaccepted descriptor with it so output acceptance,
  /// not interning or construction, retires the descriptor.
  static func packet(
    _ record: borrowing UserTraceRecord, threadTrack: UInt64,
    allocator: inout PerfettoTrackAllocator,
    annotations: [(String, UInt64)] = []
  ) -> UserEventPacket? {
    let header = record.header
    var categoryBytes: [UInt8] = []
    var nameBytes: [UInt8] = []
    var argBytes: [UInt8] = []
    var index: UInt64 = 0
    while index < header.categoryBytes {
      categoryBytes.append(record.byte(header.categoryOffset + index))
      index += 1
    }
    index = 0
    while index < header.nameBytes {
      nameBytes.append(record.byte(header.nameOffset + index))
      index += 1
    }
    index = 0
    while index < header.argsBytes {
      argBytes.append(record.byte(header.argsOffset + index))
      index += 1
    }
    guard validUTF8(categoryBytes), validUTF8(nameBytes) else { return nil }
    let category = String(decoding: categoryBytes, as: UTF8.self)
    let name = String(decoding: nameBytes, as: UTF8.self)
    var type: TrackType
    var track = threadTrack
    var flow: UInt64? = nil
    var terminate = false
    var counterKey: PerfettoCounterKey?
    var counterDeclaration: PerfettoTrackDeclaration?
    switch header.kind {
    case .begin: type = .begin
    case .end: type = .end
    case .instant: type = .instant
    case .flow:
      type = .instant
      flow = header.value
      terminate = header.phase == 2
    case .counter:
      guard let interned = allocator.counterTrack(category: category, name: name),
        interned.uuid != threadTrack
      else { return nil }
      counterKey = PerfettoCounterKey(category: category, name: name)
      counterDeclaration = interned.declaration
      type = .counter
      track = interned.uuid
    }
    return UserEventPacket(
      packet: perfettoEvent(
        track, header.monotonicNanos, type, category, name, header.value,
        flow: flow, terminateFlow: terminate,
        argsHex: argBytes.isEmpty ? nil : hexEncoded(argBytes),
        annotations: annotations),
      counterKey: counterKey,
      counterDeclaration: counterDeclaration)
  }

  /// Export at most one record, or one sequence-level marker for producer
  /// loss counted in the shared header and not yet present in output, under
  /// the same whole-packet backpressure contract as
  /// `PerfettoKernelTraceRing.step`: the thread declaration and any counter
  /// declaration precede the event that needs them, and the shared tail moves
  /// only after the complete event packet is accepted. The loss count is
  /// monotonic producer evidence; its regression is malformed user-ring input.
  public mutating func step(
    allocator: inout PerfettoTrackAllocator, sink: ([UInt8]) -> Bool
  ) -> DrainResult {
    let lossResult = loss.step(current: ring.view.dropped, sink: sink)
    if lossResult != .empty { return lossResult }
    var emittedDeclaration = declared
    var malformed = false
    var acceptedTime: UInt64?
    let declarationPacket = declaration.packet
    let threadTrack = declaration.uuid
    let previousTime = lastTime
    let annotations = self.annotations
    let ringResult = ring.step { _, record in
      guard record.header.monotonicNanos >= previousTime else {
        malformed = true
        return false
      }
      guard let event = Self.packet(
        record, threadTrack: threadTrack, allocator: &allocator, annotations: annotations)
      else {
        malformed = true
        return false
      }
      if !emittedDeclaration {
        guard sink(declarationPacket) else { return false }
        emittedDeclaration = true
      }
      if let counterDeclaration = event.counterDeclaration, let counterKey = event.counterKey {
        guard sink(counterDeclaration.packet) else { return false }
        guard allocator.acceptCounterDeclaration(
          category: counterKey.category, name: counterKey.name)
        else {
          malformed = true
          return false
        }
      }
      guard sink(event.packet) else { return false }
      acceptedTime = record.header.monotonicNanos
      return true
    }
    declared = emittedDeclaration
    if malformed { return .invalid }
    if let acceptedTime { lastTime = acceptedTime }
    switch ringResult {
    case .empty: return .empty
    case .progress: return .progress
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }
}
