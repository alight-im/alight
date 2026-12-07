import Synchronization

/// The wire constants of the shared-memory ring-pair layout (Tarwin
/// Appendix A.4). The header fields are captured once when an endpoint
/// attaches; a peer that rewrites them later cannot change the geometry of
/// the object or make its two rings overlap.
public enum ObjectRingFormat {
  public static let magic: UInt32 = 0x474e_5254  // "TRNG" little-endian
  public static let version: UInt16 = 1
  public static let requestProducer: UInt64 = 64
  public static let requestConsumer: UInt64 = 128
  public static let requestProducerIdle: UInt64 = 192
  public static let requestConsumerIdle: UInt64 = 256
  public static let completionProducer: UInt64 = 320
  public static let completionConsumer: UInt64 = 384
  public static let completionProducerIdle: UInt64 = 448
  public static let completionConsumerIdle: UInt64 = 512
  public static let records: UInt64 = 4096
}

/// The validated shape of both rings of one pair: a power-of-two entry
/// count between 64 and 65,536 and a record stride of 64 or 128 bytes.
/// Indices are free-running 32-bit counters, never entry offsets stored in
/// the wire words, so reducing one to an entry is a mask rather than a
/// division and the exact in-use count is a wrapping difference.
public struct ObjectRingGeometry: Equatable, Sendable {
  public let count: UInt32
  public let stride: UInt32

  @_semantics("tarwin.context.any")
  public init(count: UInt32, stride: UInt32) {
    self.count = count
    self.stride = stride
  }

  @_semantics("tarwin.context.any")
  public func valid() -> Bool {
    count >= 64 && count <= 65_536 && (count & (count - 1)) == 0
      && (stride == 64 || stride == 128)
  }

  /// The exact byte count of the header, both index blocks and all entries.
  /// Zero means the geometry is invalid; callers must test that case rather
  /// than accidentally accepting a zero-length mapping.
  @_semantics("tarwin.context.any")
  public func byteCount() -> UInt64 {
    guard valid() else { return 0 }
    return ObjectRingFormat.records + 2 * UInt64(count) * UInt64(stride)
  }

  @_semantics("tarwin.context.any")
  public func fits(_ mappingBytes: UInt64) -> Bool {
    let bytes = byteCount()
    return bytes != 0 && bytes <= mappingBytes
  }

  /// Call only after `fits` succeeded. `completion` selects which ring of
  /// the pair the free-running index belongs to.
  @_semantics("tarwin.context.any")
  public func offset(_ index: UInt32, completion: Bool) -> UInt64 {
    let slot = index & (count - 1)
    var base = ObjectRingFormat.records
    if completion { base += UInt64(count) * UInt64(stride) }
    return base + UInt64(slot) * UInt64(stride)
  }
}

@_semantics("tarwin.context.any")
public func objectRingHeaderAllowed(_ magic: UInt32, _ version: UInt16, _ flags: UInt16) -> Bool {
  magic == ObjectRingFormat.magic && version == ObjectRingFormat.version && flags == 0
}

/// Whether a producer index read from the peer is acceptable to a consumer
/// that has consumed through `consumed` and last accepted `last`. Appendix
/// A.4's exactness rule is a 32-bit wrapping difference: the peer may wrap
/// but may neither move backwards nor get more than `count` entries ahead.
@_semantics("tarwin.context.any")
public func objectRingProducerValid(
  _ last: UInt32, _ producer: UInt32, _ consumed: UInt32, _ count: UInt32
) -> Bool {
  let used = producer &- consumed
  return used <= count && last &- consumed <= used
}

/// Whether a consumer index read from the peer is acceptable to a producer
/// that has produced through `produced` and last accepted `last`: it lies
/// between the two, neither moving backwards nor acknowledging future data.
@_semantics("tarwin.context.any")
public func objectRingConsumerValid(_ last: UInt32, _ consumer: UInt32, _ produced: UInt32) -> Bool {
  consumer &- last <= produced &- last
}

/// Shared-memory publication of a fresh ring pair. The memory object itself
/// owns the backing storage and its sharing; this type owns only the exact
/// Appendix A.4 wire publication edge.
public enum ObjectRingWire {
  /// Validate the representation of the shared atomic-word view. The base
  /// must be cache-line aligned because every cursor and idle flag occupies
  /// its own cache line in the wire format.
  // Invariant: `memory` is the caller's pinned shared mapping, read only
  // inside its bounds.
  @_semantics("tarwin.context.any")
  private static func memoryShape(
    _ memory: UnsafeBufferPointer<Atomic<UInt32>>
  ) -> Bool {
    guard memory.count >= 1024, MemoryLayout<Atomic<UInt32>>.stride == 4,
      let base = memory.baseAddress, UInt(bitPattern: base) & 63 == 0,
      UInt64(memory.count) <= UInt64.max / 4
    else { return false }
    return true
  }

  /// Publish a fresh empty ring pair in pinned shared memory. Only the
  /// fixed header and the index/idle cache lines are written: entries are
  /// not meaningful until their producer index covers them, so this edge is
  /// constant in the memory shape rather than proportional to ring capacity.
  /// The memory backing is still the zero-filled fresh Memory object the
  /// composition must supply; reused memory with nonzero cursors is not a
  /// fresh ring and must be refused by the caller before invoking this edge.
  // Invariant: `memory` is the caller's pinned shared mapping, written only
  // inside its bounds, and no peer can observe it until this function has
  // returned successfully.
  @discardableResult
  @_semantics("tarwin.context.any")
  public static func initialize(
    memory: UnsafeMutableBufferPointer<Atomic<UInt32>>, count: UInt32, stride: UInt32
  ) -> ObjectRingGeometry? {
    let geometry = ObjectRingGeometry(count: count, stride: stride)
    guard unsafe memoryShape(UnsafeBufferPointer(memory)),
      geometry.fits(UInt64(memory.count) * 4)
    else { return nil }
    // Initialization is a creation edge, never a reset of a live or partially
    // published pair. Entries may be arbitrary reusable memory because no
    // cursor covers them yet; the fixed header and control words must all be
    // zero so this store sequence cannot overwrite protocol state.
    for word in 0..<4 {
      if unsafe memory[word].load(ordering: .acquiring) != 0 { return nil }
    }
    for ring in 0..<2 {
      let ringBase = Int(
        (ring == 0 ? ObjectRingFormat.requestProducer : ObjectRingFormat.completionProducer) / 4)
      for line in 0..<4 {
        if unsafe memory[ringBase + 16 * line].load(ordering: .acquiring) != 0 { return nil }
      }
    }
    unsafe memory[0].store(ObjectRingFormat.magic, ordering: .relaxed)
    unsafe memory[1].store(UInt32(ObjectRingFormat.version), ordering: .relaxed)
    unsafe memory[2].store(count, ordering: .relaxed)
    unsafe memory[3].store(stride, ordering: .relaxed)
    for ring in 0..<2 {
      let ringBase = Int(
        (ring == 0 ? ObjectRingFormat.requestProducer : ObjectRingFormat.completionProducer) / 4)
      for line in 0..<4 {
        unsafe memory[ringBase + 16 * line].store(0, ordering: .relaxed)
      }
    }
    return geometry
  }

  /// Capture the immutable geometry of a published pair. This validates the
  /// wire magic, version, flags and geometry once. A malicious peer may
  /// rewrite the shared header afterwards; every endpoint keeps the captured
  /// value and never reinterprets the mapping.
  // Invariant: `memory` is the caller's pinned shared mapping, read only
  // inside its bounds.
  @_semantics("tarwin.context.any")
  public static func attachGeometry(
    _ memory: UnsafeBufferPointer<Atomic<UInt32>>
  ) -> ObjectRingGeometry? {
    guard unsafe memoryShape(memory) else { return nil }
    let magic = unsafe memory[0].load(ordering: .acquiring)
    let info = unsafe memory[1].load(ordering: .acquiring)
    let geometry = unsafe ObjectRingGeometry(
      count: memory[2].load(ordering: .acquiring),
      stride: memory[3].load(ordering: .acquiring))
    guard objectRingHeaderAllowed(
      magic, UInt16(truncatingIfNeeded: info), UInt16(info >> 16)),
      geometry.fits(UInt64(memory.count) * 4)
    else { return nil }
    return geometry
  }
}

/// One ring record copied privately before validation or written as one
/// complete entry before the producer cursor is published. Thirty-two words
/// is the maximum 128-byte record; a 64-byte ring uses the first sixteen.
public struct ObjectRingRecord: Sendable {
  public var words = InlineArray<32, UInt32>(repeating: 0)
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The outcome of one endpoint step. `notifyPeer` is true exactly when the
/// transfer crossed the peer's idle flag, the only condition under which
/// Appendix A.4 permits an Event signal; routing that signal is the object
/// owner's composition, not a hidden side effect of the wire endpoint.
public enum ObjectRingStep: Equatable, Sendable {
  case transferred(notifyPeer: Bool)
  case wait
  case invalidPeer
  case wrongSide
}

/// Exactly one endpoint owns each local cursor; concurrent callers of the
/// same role are serialized by the composition. The caller pins a
/// cache-line-aligned little-endian shared mapping of initialized atomic
/// words until both endpoints detach. Every peer-controlled cursor is
/// validated as a wrapping 32-bit value before use and a peer violation is
/// terminal for the endpoint rather than a recoverable data error.
@safe
public struct ObjectRingEndpoint: ~Copyable {
  private let words: UnsafeBufferPointer<Atomic<UInt32>>
  private let geometry: ObjectRingGeometry
  private let completion: Bool
  private let producer: Bool
  private let control: Int
  private var local: UInt32 = 0
  private var lastPeer: UInt32 = 0
  private var failed = false
  /// A side that polls the peer's cursor is busy and never declares itself
  /// idle, so the peer has no reason to send it a notification.
  private var busy = false

  /// Attach while the new pair is quiescent, with both indices of this ring
  /// at zero. Never reinterpret a reset mapping as a new pair with the same
  /// peer: endpoint teardown and creation of a fresh Ring object is the only
  /// correct reuse edge.
  // Invariant: `words` is the caller's pinned shared mapping, read or
  // written only inside its bounds.
  @_semantics("tarwin.context.any")
  public init?(
    fresh words: UnsafeBufferPointer<Atomic<UInt32>>, completion: Bool, producer: Bool
  ) {
    unsafe self.init(words, completion: completion, producer: producer, at: 0)
  }

  /// Attach to a quiescent empty ring whose two indices both stand at
  /// `start`. Free-running indices make every value a valid empty position;
  /// this form exists for machine construction that starts cursors away from
  /// zero to exercise wrap behaviour from the first operation.
  // Invariant: `words` is the caller's pinned shared mapping, read or
  // written only inside its bounds.
  @_semantics("tarwin.context.any")
  init?(
    _ words: UnsafeBufferPointer<Atomic<UInt32>>, completion: Bool, producer: Bool,
    at start: UInt32
  ) {
    guard let geometry = unsafe ObjectRingWire.attachGeometry(words) else { return nil }
    let head = Int(completion ? ObjectRingFormat.completionProducer : ObjectRingFormat.requestProducer) / 4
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

  public var count: UInt32 {
    @_semantics("tarwin.context.any") get { geometry.count }
  }
  public var stride: UInt32 {
    @_semantics("tarwin.context.any") get { geometry.stride }
  }
  public var isProducer: Bool {
    @_semantics("tarwin.context.any") get { producer }
  }
  public var isCompletionRing: Bool {
    @_semantics("tarwin.context.any") get { completion }
  }
  public var isBusy: Bool {
    @_semantics("tarwin.context.any") get { busy }
  }
  public var publishedThrough: UInt32 {
    @_semantics("tarwin.context.any") get { local }
  }

  /// Enter or leave the busy polling state. The caller must return to the
  /// ring on its own for as long as it is busy. Leaving does not declare
  /// idleness; the next attempt that finds no work does so with the required
  /// publish-then-recheck sequence.
  @_semantics("tarwin.context.any")
  public mutating func setBusy(_ value: Bool) {
    busy = value
    if value { unsafe words[idle].store(0, ordering: .sequentiallyConsistent) }
  }

  /// Validate the peer cursor and, when there is no work available for this
  /// endpoint, publish the idle flag with the exact race-free sequence of
  /// Appendix A.4. Nil means work or space is available; `.wait` means the
  /// endpoint is genuinely idle after a second peer-cursor read.
  // Invariant: `words` is pinned shared memory; every index here came from
  // the fixed wire layout and is inside it.
  @_semantics("tarwin.context.any")
  private mutating func peerReady() -> ObjectRingStep? {
    if failed { return .invalidPeer }
    // Pairs with the peer's publish-then-check-idle sequence. The SC
    // ordering rules out both sides observing only each other's old values.
    for attempt in 0..<2 {
      let seen = unsafe words[peerCursor].load(ordering: .sequentiallyConsistent)
      let valid =
        producer
        ? objectRingConsumerValid(lastPeer, seen, local)
        : objectRingProducerValid(lastPeer, seen, local, geometry.count)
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
    return .wait
  }

  // Invariant: `words` is pinned shared memory; `cursor` is a fixed valid
  // wire word and publication follows complete entry stores.
  @_semantics("tarwin.context.any")
  fileprivate mutating func publish() -> ObjectRingStep {
    local &+= 1
    unsafe words[cursor].store(local, ordering: .sequentiallyConsistent)
    return .transferred(
      notifyPeer: unsafe words[peerIdle].load(ordering: .sequentiallyConsistent) != 0)
  }

  /// Produce one complete record. The entry words are relaxed because the
  /// release-like cursor publication is the single edge that makes them
  /// visible; copying the record privately first keeps a racing peer from
  /// mutating operands during validation in the caller.
  // Invariant: the computed first entry word is inside the validated
  // geometry and `stride` is 64 or 128, so the loop stays inside `words`.
  @_semantics("tarwin.context.any")
  public mutating func push(_ record: borrowing ObjectRingRecord) -> ObjectRingStep {
    guard producer else { return .wrongSide }
    if let error = peerReady() { return error }
    let first = Int(geometry.offset(local, completion: completion)) / 4
    for i in 0..<Int(geometry.stride / 4) {
      unsafe words[first + i].store(record.words[i], ordering: .relaxed)
    }
    return publish()
  }

  /// Consume one record into private storage. The copy is deliberately
  /// completed before the consumer cursor is published, so the producer may
  /// reuse the slot only after every byte of this operation's evidence has
  /// left shared memory.
  // Invariant: the computed first entry word is inside the validated
  // geometry and `stride` is 64 or 128, so the loop stays inside `words`.
  @_semantics("tarwin.context.any")
  public mutating func pop(into record: inout ObjectRingRecord) -> ObjectRingStep {
    guard !producer else { return .wrongSide }
    if let error = peerReady() { return error }
    copyAtCursor(into: &record)
    return publish()
  }

  // Invariant: the computed first entry word is inside the validated
  // geometry and `stride` is 64 or 128, so the loop stays inside `words`.
  @_semantics("tarwin.context.any")
  fileprivate func copyAtCursor(into record: inout ObjectRingRecord) {
    let first = Int(geometry.offset(local, completion: completion)) / 4
    record = ObjectRingRecord()
    for i in 0..<Int(geometry.stride / 4) {
      record.words[i] = unsafe words[first + i].load(ordering: .relaxed)
    }
  }
}

/// The object-bound kernel half of one Ring object (Tarwin §9.2 row 29).
/// The header supplies kernel-object identity, rights and signal lifetime;
/// this value binds that identity to exactly one validated shared-memory
/// pair and owns the kernel endpoint of each direction. It never allocates
/// and never re-resolves the memory object: the composition pins the shared
/// mapping for the ring object's lifetime before construction.
///
/// `kernelProducesRequests` selects the protocol orientation. Port rings
/// use `false`: the process produces requests and the kernel produces
/// completions. Driver rings use `true`: the kernel produces requests and
/// the driver produces completions. In both orientations `produce` is the
/// kernel's outgoing ring and `consume` its incoming ring, so subsystems do
/// not encode the wire direction independently and cannot accidentally
/// attach two producers or two consumers.
@safe
public struct KernelRingObject: ~Copyable {
  /// The object identity. The composition owns and pins this header; the
  /// ring object neither follows it for authority nor releases it.
  public let header: UnsafePointer<ObjectHeader>
  private let producesRequests: Bool
  private var requests: ObjectRingEndpoint
  private var completions: ObjectRingEndpoint

  /// Construct an object header suitable for a Ring. The immutable maximum
  /// rights remain the creating subsystem's because port, driver and
  /// file-system rings expose different operations through their handles;
  /// the object kind itself is fixed here so no subsystem can accidentally
  /// publish the pair under another type.
  @_semantics("tarwin.context.any")
  public static func createHeader(
    source: borrowing KoidSource, ownerJob: UInt64, maximumRights: UInt64
  ) -> ObjectHeader? {
    ObjectHeader(
      source: source, ownerJob: ownerJob, kind: TarwinKind.ring,
      maximumRights: maximumRights)
  }

  /// Erase the fixed publication words of a pair that is still invisible to
  /// its peer. This is exclusively a creation rollback edge: once any endpoint
  /// or peer can observe the mapping, resetting these words would be protocol
  /// corruption rather than teardown.
  // Invariant: `memory` is the pinned mapping of `create`, still private to
  // that creation edge, and every index written here is inside its fixed
  // Appendix A.4 control extent.
  @_semantics("tarwin.context.any")
  private static func eraseFreshPublication(
    _ memory: UnsafeMutableBufferPointer<Atomic<UInt32>>
  ) {
    for word in 0..<4 { unsafe memory[word].store(0, ordering: .relaxed) }
    for ring in 0..<2 {
      let ringBase = Int(
        (ring == 0 ? ObjectRingFormat.requestProducer : ObjectRingFormat.completionProducer) / 4)
      for line in 0..<4 {
        unsafe memory[ringBase + 16 * line].store(0, ordering: .relaxed)
      }
    }
  }

  /// Construct the header, fresh wire publication and object binding as one
  /// pre-publication creation edge in caller-pinned header storage. The edge
  /// is atomic to every later observer: memory is not shared with the peer
  /// and `headerStorage` is not indexed until the call returns successfully.
  /// Invalid memory or geometry touches neither half; identity exhaustion or
  /// the logically impossible endpoint revalidation failure rewinds the fixed
  /// wire words and, when present, destroys the unpublished header rather
  /// than leaving a half-created object.
  // Invariant: `headerStorage` is pinned uninitialized storage the caller
  // keeps for the object lifetime after success; `memory` is the caller's
  // pinned shared mapping, read or written only inside its bounds, and is
  // invisible to the peer until success.
  @_semantics("tarwin.context.any")
  public static func create(
    into headerStorage: UnsafeMutablePointer<ObjectHeader>,
    source: borrowing KoidSource, ownerJob: UInt64, maximumRights: UInt64,
    memory: UnsafeMutableBufferPointer<Atomic<UInt32>>, count: UInt32, stride: UInt32,
    kernelProducesRequests: Bool
  ) -> KernelRingObject? {
    guard unsafe ObjectRingWire.initialize(memory: memory, count: count, stride: stride) != nil
    else { return nil }
    guard let header = createHeader(
      source: source, ownerJob: ownerJob, maximumRights: maximumRights)
    else {
      unsafe eraseFreshPublication(memory)
      return nil
    }
    unsafe headerStorage.initialize(to: header)
    if let object = unsafe KernelRingObject(
      header: UnsafePointer(headerStorage), memory: UnsafeBufferPointer(memory),
      kernelProducesRequests: kernelProducesRequests)
    {
      return object
    }
    unsafe headerStorage.deinitialize(count: 1)
    unsafe eraseFreshPublication(memory)
    return nil
  }

  /// The job-accounted form of `create`. The charge is the immutable object
  /// header plus the fixed kernel endpoint state of this value; it explicitly
  /// excludes the shared ring mapping, whose Memory object has its own owner,
  /// lifetime and accounting. As with the unaccounted form, success has
  /// already initialized `headerStorage`; failure publishes neither wire nor
  /// object state and leaves no memory charge behind.
  // Invariant: `headerStorage` and `memory` obey the `create` contract, and
  // the caller serializes the job tree for the creation and rollback edges.
  @_semantics("tarwin.context.any")
  public static func createAccounted(
    into headerStorage: UnsafeMutablePointer<ObjectHeader>,
    source: borrowing KoidSource, tree: borrowing JobTree, ownerJob: UInt64,
    maximumRights: UInt64,
    memory: UnsafeMutableBufferPointer<Atomic<UInt32>>, count: UInt32, stride: UInt32,
    kernelProducesRequests: Bool
  ) -> KernelRingObject? {
    guard unsafe ObjectRingWire.initialize(memory: memory, count: count, stride: stride) != nil
    else { return nil }
    guard
      let header = ObjectLifetime.createAccountedHeader(
        source: source, tree: tree, ownerJob: ownerJob, kind: TarwinKind.ring,
        maximumRights: maximumRights,
        additionalBytes: UInt64(MemoryLayout<KernelRingObject>.stride))
    else {
      unsafe eraseFreshPublication(memory)
      return nil
    }
    unsafe headerStorage.initialize(to: header)
    if let object = unsafe KernelRingObject(
      header: UnsafePointer(headerStorage), memory: UnsafeBufferPointer(memory),
      kernelProducesRequests: kernelProducesRequests)
    {
      return object
    }
    // Endpoint revalidation is logically impossible on a mapping that this
    // edge initialized and has never shared. If corruption makes it possible
    // anyway, unwind the unpublished object through the same terminal memory
    // edge rather than leaking the charge with the header bytes.
    precondition(unsafe headerStorage.pointee.release() == .destroy)
    guard case .released = unsafe ObjectLifetime.reclaimMemory(
      of: headerStorage.pointee, in: tree)
    else { preconditionFailure("accounted ring rollback could not reverse its own charge") }
    unsafe headerStorage.deinitialize(count: 1)
    unsafe eraseFreshPublication(memory)
    return nil
  }

  /// Attach the kernel endpoints of one fresh, quiescent shared-memory pair
  /// to an existing Ring object header. Both endpoint attachments capture
  /// identical geometry because they read the same immutable wire header;
  /// after construction the peer cannot mutate count or stride for either
  /// direction.
  // Invariant: `header` and `memory` are pinned by the composition for the
  // object lifetime; memory is read or written only inside its bounds.
  @_semantics("tarwin.context.any")
  public init?(
    header: UnsafePointer<ObjectHeader>,
    memory: UnsafeBufferPointer<Atomic<UInt32>>,
    kernelProducesRequests: Bool
  ) {
    guard unsafe header.pointee.kind == TarwinKind.ring,
      let requests = unsafe ObjectRingEndpoint(
        fresh: memory, completion: false, producer: kernelProducesRequests),
      let completions = unsafe ObjectRingEndpoint(
        fresh: memory, completion: true, producer: !kernelProducesRequests),
      requests.count == completions.count, requests.stride == completions.stride
    else { return nil }
    unsafe self.header = header
    producesRequests = kernelProducesRequests
    self.requests = consume requests
    self.completions = consume completions
  }

  public var geometry: ObjectRingGeometry {
    @_semantics("tarwin.context.any")
    get { ObjectRingGeometry(count: requests.count, stride: requests.stride) }
  }

  public var kernelObjectIdentifier: UInt64 {
    // Invariant: the initializer's pinned-header contract.
    @_semantics("tarwin.context.any")
    get { unsafe header.pointee.koid }
  }

  /// Set the busy/polling state of the kernel's outgoing endpoint. A busy
  /// producer polls for free space instead of asking the consumer for an
  /// Event signal.
  @_semantics("tarwin.context.any")
  public mutating func setProducerBusy(_ value: Bool) {
    if producesRequests {
      requests.setBusy(value)
    } else {
      completions.setBusy(value)
    }
  }

  /// Set the busy/polling state of the kernel's incoming endpoint. A busy
  /// consumer polls for records instead of asking the producer for an Event
  /// signal.
  @_semantics("tarwin.context.any")
  public mutating func setConsumerBusy(_ value: Bool) {
    if producesRequests {
      completions.setBusy(value)
    } else {
      requests.setBusy(value)
    }
  }

  /// Produce one kernel-outgoing record: a request for a driver ring or a
  /// completion for a port/service ring. The result's notification bit is
  /// evidence for the composition's Event edge, never a hidden signal.
  @_semantics("tarwin.context.any")
  public mutating func produce(_ record: borrowing ObjectRingRecord) -> ObjectRingStep {
    if producesRequests {
      requests.push(record)
    } else {
      completions.push(record)
    }
  }

  /// Consume one kernel-incoming record into private memory: a completion
  /// for a driver ring or a request for a port/service ring. The returned
  /// copy is the only bytes the subsystem may validate or interpret.
  @_semantics("tarwin.context.any")
  public mutating func consume(into record: inout ObjectRingRecord) -> ObjectRingStep {
    if producesRequests {
      completions.pop(into: &record)
    } else {
      requests.pop(into: &record)
    }
  }
}
