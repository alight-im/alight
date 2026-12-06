import Synchronization

private func submissionWord(_ r: borrowing RingRecord, _ index: Int) -> UInt64 {
  UInt64(r.words[index]) | UInt64(r.words[index + 1]) << 32
}

private func submissionWord(_ r: inout RingRecord, _ index: Int, _ value: UInt64) {
  r.words[index] = UInt32(truncatingIfNeeded: value)
  r.words[index + 1] = UInt32(value >> 32)
}

/// The fixed 64-byte header shared by every operation submitted through a
/// port ring. Operations whose public call needs more than four argument
/// words put a pointer to a typed parameter block in those words; variable
/// user memory never overlaps this record.
///
/// The ring is writable by an untrusted process. Parsing is therefore total:
/// every malformed or reserved field is rejected before a backend interprets
/// an operand. Words 16...31 are outside a 64-byte port record and must be
/// zero in the private copy made by RingEndpoint.
public struct PortSubmissionFrame {
  public let key: UInt64
  public let opcode: UInt32
  public let object: UInt64
  public let deadline: UInt64
  public let argument0: UInt64
  public let argument1: UInt64
  public let argument2: UInt64
  public let argument3: UInt64

  public init(
    key: UInt64, opcode: UInt32, object: UInt64, deadline: UInt64,
    argument0: UInt64 = 0, argument1: UInt64 = 0, argument2: UInt64 = 0,
    argument3: UInt64 = 0
  ) {
    self.key = key
    self.opcode = opcode
    self.object = object
    self.deadline = deadline
    self.argument0 = argument0
    self.argument1 = argument1
    self.argument2 = argument2
    self.argument3 = argument3
  }

  public init?(record r: borrowing RingRecord) {
    // Opcode zero is not malformed framing: it is an unknown core operation
    // and must reach the dispatcher so it can complete Unsupported. Only the
    // reserved flags word and words outside a fixed 64-byte record are part
    // of frame validation.
    guard r.words[3] == 0 else { return nil }
    for i in 16..<32 where r.words[i] != 0 { return nil }
    self.init(
      key: submissionWord(r, 0), opcode: r.words[2], object: submissionWord(r, 4),
      deadline: submissionWord(r, 6), argument0: submissionWord(r, 8),
      argument1: submissionWord(r, 10), argument2: submissionWord(r, 12),
      argument3: submissionWord(r, 14))
  }

  /// Encode the submission as its 64-byte wire record, the exact inverse of
  /// the parsing initializer: reserved lanes are zero and every operand is
  /// in its lane, so a record re-parsed from this encoding is the same
  /// submission.
  public func record() -> RingRecord {
    var r = RingRecord()
    submissionWord(&r, 0, key)
    r.words[2] = opcode
    submissionWord(&r, 4, object)
    submissionWord(&r, 6, deadline)
    submissionWord(&r, 8, argument0)
    submissionWord(&r, 10, argument1)
    submissionWord(&r, 12, argument2)
    submissionWord(&r, 14, argument3)
    return r
  }
}

/// Bits 24...31 namespace the operation and bits 0...23 are the operation
/// within that namespace. Namespace zero is the core object set below;
/// namespace one is every other asynchronous system call, by its call
/// number (`PortCallSubmission`). The other namespaces are unassigned.
public enum PortSubmissionOpcode: UInt32 {
  case signalWait = 1
  case timerSet = 2
  case timerSetPeriodic = 3
  case channelWrite = 4
  case channelRead = 5
  case channelCall = 6

  public static func namespace(_ opcode: UInt32) -> UInt32 { opcode >> 24 }
  public static func operation(_ opcode: UInt32) -> UInt32 { opcode & 0x00ff_ffff }
}

/// The firing mode of a signal wait submitted through a ring: fire once,
/// repeat, or report only edges. The values are the wire encoding of the
/// submission record's option bits, shared with `Object.waitAsync`.
public enum WaitOptions: UInt64, Equatable {
  case once = 0
  case `repeat` = 1
  case edge = 2
}

/// The decoded operands of a wait-signal submission record: the signal
/// mask, which must be nonzero because a wait on nothing could never
/// complete, and its firing mode.
public struct SignalWaitSubmission {
  public let mask: UInt32
  public let options: WaitOptions
  public init?(mask: UInt32, options: WaitOptions) {
    guard mask != 0 else { return nil }
    self.mask = mask
    self.options = options
  }
}

/// The decoded operands of a timer submission record: the first deadline,
/// the period of a periodic arming (zero for one-shot), the coalescing
/// slack and whether the timer is a wake source, which the backend admits
/// only for a process holding `tessera.power.wake`.
public struct TimerSubmission {
  public let first: UInt64
  public let period: UInt64
  public let slack: UInt64
  public let wake: Bool
  public init(first: UInt64, period: UInt64, slack: UInt64, wake: Bool) {
    self.first = first
    self.period = period
    self.slack = slack
    self.wake = wake
  }
}

/// The decoded operands of a channel write or read submission record: the
/// user ranges of the message bytes and handle array. For a write they are
/// input dimensions and oversize is malformed; for a read they are output
/// capacities the drain narrows to one maximum legal message before
/// pinning.
public struct ChannelMessageSubmission {
  public let bytesAddress: UInt64
  public let byteCount: UInt64
  public let handlesAddress: UInt64
  public let handleCount: UInt64

  public init(bytesAddress: UInt64, byteCount: UInt64, handlesAddress: UInt64, handleCount: UInt64) {
    self.bytesAddress = bytesAddress
    self.byteCount = byteCount
    self.handlesAddress = handlesAddress
    self.handleCount = handleCount
  }
}

/// The 64-byte user-memory parameter block of a ring Channel.call. It is
/// copied once, before the operation is armed; all range, alignment and
/// permission checks remain composition responsibilities. Counts are full
/// words here even though the channel limits make their high bits zero.
public struct ChannelCallParameters {
  public let requestAddress: UInt64
  public let requestByteCount: UInt64
  public let requestHandlesAddress: UInt64
  public let requestHandleCount: UInt64
  public let responseAddress: UInt64
  public let responseByteCapacity: UInt64
  public let responseHandlesAddress: UInt64
  public let responseHandleCapacity: UInt64

  public init?(
    requestAddress: UInt64, requestByteCount: UInt64,
    requestHandlesAddress: UInt64, requestHandleCount: UInt64,
    responseAddress: UInt64, responseByteCapacity: UInt64,
    responseHandlesAddress: UInt64, responseHandleCapacity: UInt64
  ) {
    // A call needs the 24-byte service wire header whose transaction id is
    // matched; smaller response buffers are legal and produce BufferTooSmall.
    // Request dimensions are message dimensions and therefore bounded.
    // Response dimensions are only output capacities: a caller may provide a
    // larger buffer or handle array, while the reply itself remains bounded
    // by the channel. Their user ranges are checked by composition.
    guard (24...65536).contains(requestByteCount), requestHandleCount <= 64,
      responseHandleCapacity <= UInt64(UInt32.max)
    else { return nil }
    self.requestAddress = requestAddress
    self.requestByteCount = requestByteCount
    self.requestHandlesAddress = requestHandlesAddress
    self.requestHandleCount = requestHandleCount
    self.responseAddress = responseAddress
    self.responseByteCapacity = responseByteCapacity
    self.responseHandlesAddress = responseHandlesAddress
    self.responseHandleCapacity = responseHandleCapacity
  }

  public init?(words: UnsafeBufferPointer<UInt64>) {
    guard words.count == 8 else { return nil }
    self.init(
      requestAddress: unsafe words[0], requestByteCount: unsafe words[1],
      requestHandlesAddress: unsafe words[2], requestHandleCount: unsafe words[3],
      responseAddress: unsafe words[4], responseByteCapacity: unsafe words[5],
      responseHandlesAddress: unsafe words[6], responseHandleCapacity: unsafe words[7])
  }

  /// Encode the parameters as their eight-word block, the inverse of the
  /// word initializer, so a composition can pass the block through user
  /// memory and recover exactly these operands. False when the output does
  /// not hold exactly one block.
  public func write(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard words.count == 8 else { return false }
    unsafe words[0] = requestAddress
    unsafe words[1] = requestByteCount
    unsafe words[2] = requestHandlesAddress
    unsafe words[3] = requestHandleCount
    unsafe words[4] = responseAddress
    unsafe words[5] = responseByteCapacity
    unsafe words[6] = responseHandlesAddress
    unsafe words[7] = responseHandleCapacity
    return true
  }

  /// Word-aligned handle arrays and kernel-indexable response capacities.
  /// The kernel reads and writes handle arrays as u64 words, so a nonempty
  /// array's address must be eight-aligned; an empty array performs no
  /// access, so its address is never examined. Response capacities index
  /// kernel storage as Int. This is one Channel.call's operand rule whether
  /// the operands arrived in system-call registers or in a ring parameter
  /// block (section 10.5 rule 2 carries the same system call).
  public var operandsAreIndexable: Bool {
    responseByteCapacity <= UInt64(Int.max)
      && responseHandleCapacity <= UInt64(Int.max)
      && (requestHandleCount == 0 || requestHandlesAddress & 7 == 0)
      && (responseHandleCapacity == 0 || responseHandlesAddress & 7 == 0)
  }
}

/// One validated core payload of a port submission ring: the IPC, timer
/// and signal operation set TarwinIPC itself interprets. Every other
/// asynchronous system call travels in opcode namespace one as a
/// `PortCallSubmission` decoded by its owning package (IP-055).
public enum PortSubmissionPayload {
  case signalWait(SignalWaitSubmission)
  case timer(TimerSubmission, periodic: Bool)
  case channelWrite(ChannelMessageSubmission)
  case channelRead(ChannelMessageSubmission)
  case channelCall(parameterBlock: UInt64)
}

/// One validated IPC operation in a port submission ring: the IPC, timer and
/// signal operation set that TarwinIPC itself interprets. Other asynchronous
/// calls are `PortCallSubmission`.
public struct PortSubmission {
  public let key: UInt64
  public let object: UInt64
  public let deadline: UInt64
  public let payload: PortSubmissionPayload

  public init?(frame: PortSubmissionFrame) {
    guard frame.object != 0,
      let opcode = PortSubmissionOpcode(rawValue: frame.opcode)
    else { return nil }
    key = frame.key
    object = frame.object
    deadline = frame.deadline
    switch opcode {
    case .signalWait:
      guard frame.deadline == 0, frame.argument0 <= UInt64(UInt32.max),
        frame.argument2 == 0, frame.argument3 == 0,
        let options = WaitOptions(rawValue: frame.argument1),
        let wait = SignalWaitSubmission(mask: UInt32(frame.argument0), options: options)
      else { return nil }
      payload = .signalWait(wait)
    case .timerSet, .timerSetPeriodic:
      let periodic = opcode == .timerSetPeriodic
      // The common deadline lane is an operation timeout where the public
      // operation has one. Timers do not: their first fire instant is
      // operation data, so the lane stays zero here.
      guard frame.deadline == 0, frame.argument3 & ~1 == 0,
        periodic ? frame.argument2 != 0 : frame.argument2 == 0
      else { return nil }
      payload = .timer(
        TimerSubmission(
          first: frame.argument0, period: periodic ? frame.argument2 : 0,
          slack: frame.argument1, wake: frame.argument3 & 1 != 0),
        periodic: periodic)
    case .channelWrite, .channelRead:
      guard frame.deadline == 0 else { return nil }
      if opcode == .channelWrite {
        guard channelMessageFits(frame.argument1, frame.argument3) else { return nil }
      } else {
        // Channel.read's handle capacity is UInt32-width on the public call.
        // High bits in the fixed record are malformed, not a wider capacity.
        guard frame.argument3 <= UInt64(UInt32.max) else { return nil }
      }
      let message = ChannelMessageSubmission(
        bytesAddress: frame.argument0, byteCount: frame.argument1,
        handlesAddress: frame.argument2, handleCount: frame.argument3)
      payload = opcode == .channelWrite ? .channelWrite(message) : .channelRead(message)
    case .channelCall:
      guard frame.argument1 == 64, frame.argument2 == 0, frame.argument3 == 0,
        frame.argument0 != 0
      else { return nil }
      payload = .channelCall(parameterBlock: frame.argument0)
    }
  }

  public init?(record: borrowing RingRecord) {
    guard let frame = PortSubmissionFrame(record: record) else { return nil }
    self.init(frame: frame)
  }
}

/// An asynchronous system call submitted through a port ring: namespace one
/// of the submission opcode, with the train's call number in the operation
/// bits. It carries the call's operands in order without the trailing
/// `(port, key)` pair, which the ring and the key lane already are: the
/// first operand in the object lane and the next four in the argument lanes.
/// A call with more operands than five puts its first four in the object and
/// first three argument lanes, and in the last lane the address of an
/// Appendix A.3 argument block holding the rest. The deadline lane is the
/// operation's timeout where its call has one and zero otherwise.
///
/// This type only frames the record. Which calls a ring carries, what their
/// operands mean and every right, range and pin check belong to the backend
/// that owns the call.
public struct PortCallSubmission: Equatable {
  public static let namespace: UInt32 = 1

  public let key: UInt64
  public let call: UInt64
  public let deadline: UInt64
  public let operand0: UInt64
  public let operand1: UInt64
  public let operand2: UInt64
  public let operand3: UInt64
  public let operand4: UInt64

  /// The opcode word for `call`, or nil when the number does not fit the
  /// operation bits.
  public static func opcode(call: UInt64) -> UInt32? {
    guard call != 0, call <= 0x00ff_ffff else { return nil }
    return namespace << 24 | UInt32(call)
  }

  /// The decoded operand tuple of one namespace-one submission. Validation
  /// of the call number happened when its opcode was accepted; this form is
  /// for kernel adapters that pass the words across a C-representable
  /// function boundary.
  public init(
    key: UInt64, call: UInt64, deadline: UInt64,
    operand0: UInt64, operand1: UInt64, operand2: UInt64, operand3: UInt64,
    operand4: UInt64
  ) {
    self.key = key
    self.call = call
    self.deadline = deadline
    self.operand0 = operand0
    self.operand1 = operand1
    self.operand2 = operand2
    self.operand3 = operand3
    self.operand4 = operand4
  }

  public init?(frame: PortSubmissionFrame) {
    guard PortSubmissionOpcode.namespace(frame.opcode) == Self.namespace,
      PortSubmissionOpcode.operation(frame.opcode) != 0
    else { return nil }
    key = frame.key
    call = UInt64(PortSubmissionOpcode.operation(frame.opcode))
    deadline = frame.deadline
    operand0 = frame.object
    operand1 = frame.argument0
    operand2 = frame.argument1
    operand3 = frame.argument2
    operand4 = frame.argument3
  }
}

/// Allocator-facing initializer for one fresh A.4 ring pair. The caller owns
/// the underlying Memory object and keeps it pinned until both endpoints are
/// torn down. This type neither resets a live ring nor interprets trailing
/// pages past the exact ring storage.
@safe
public struct RingMapping {
  private let words: UnsafeBufferPointer<Atomic<UInt32>>

  /// The exact initialized ring storage. It remains valid only while the
  /// caller keeps its Memory allocation pinned and mapped.
  public var storage: UnsafeBufferPointer<Atomic<UInt32>> { unsafe words }

  public init?(initializing memory: UnsafeMutableRawBufferPointer, count: UInt32, stride: UInt32) {
    let geometry = RingGeometry(count: count, stride: stride)
    // RingMapping is the port-ring initializer: both submission operation
    // records and completion records are exactly 64 bytes. A 128-byte stride
    // remains valid only for non-port A.4 protocols such as device rings.
    guard stride == 64, MemoryLayout<Atomic<UInt32>>.stride == 4,
      geometry.fits(UInt64(memory.count)), let base = memory.baseAddress,
      UInt(bitPattern: base) & 63 == 0
    else { return nil }
    let wordCount = (Int(RingFormat.records) + 2 * Int(count) * Int(stride)) / 4
    let storage = unsafe base.bindMemory(to: Atomic<UInt32>.self, capacity: wordCount)
    for i in 0..<wordCount { unsafe storage.advanced(by: i).initialize(to: Atomic(0)) }
    unsafe words = UnsafeBufferPointer(start: storage, count: wordCount)
    unsafe words[0].store(RingFormat.magic, ordering: .relaxed)
    unsafe words[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    unsafe words[2].store(count, ordering: .relaxed)
    unsafe words[3].store(stride, ordering: .releasing)
  }

  /// Attach one endpoint of this ring pair. Each of the four endpoints —
  /// producer and consumer of each ring — is attached at most once, because
  /// exactly one endpoint owns each local cursor and concurrent callers
  /// serialize outside the endpoint.
  public func endpoint(completion: Bool, producer: Bool) -> RingEndpoint? {
    unsafe RingEndpoint(fresh: words, completion: completion, producer: producer)
  }
}
