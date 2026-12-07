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
  /// The submitter's completion key, copied unchanged into the completion.
  public let key: UInt64
  /// The namespaced operation word: bits 24...31 select the namespace and
  /// bits 0...23 select the operation inside it.
  public let opcode: UInt32
  /// The handle or first operand of the operation, interpreted only by the
  /// backend that owns the opcode.
  public let object: UInt64
  /// The operation timeout in operations that have one; zero otherwise.
  public let deadline: UInt64
  /// The first operation-specific argument lane.
  public let argument0: UInt64
  /// The second operation-specific argument lane.
  public let argument1: UInt64
  /// The third operation-specific argument lane.
  public let argument2: UInt64
  /// The fourth operation-specific argument lane.
  public let argument3: UInt64

  /// Create a frame from already decoded lanes. Validation of the operation
  /// shape remains the responsibility of `PortSubmission` or the owning
  /// namespace-one backend.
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

  /// Parse one fixed 64-byte wire record. Reserved flags and the words
  /// outside the record must be zero; the operation opcode itself is left
  /// for the dispatcher so an unknown core operation can fail closed as
  /// Unsupported rather than disappearing as malformed framing.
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
  /// Arm a signal observer whose completion port is the ring's own port.
  case signalWait = 1
  /// Arm a one-shot timer whose completion port is the ring's own port.
  case timerSet = 2
  /// Arm a periodic timer whose completion port is the ring's own port.
  case timerSetPeriodic = 3
  /// Perform `Channel.write` without a system-call entry.
  case channelWrite = 4
  /// Perform `Channel.read` without a system-call entry.
  case channelRead = 5
  /// Perform the asynchronous form of `Channel.call` without a system-call entry.
  case channelCall = 6

  /// Extract the namespace bits of an opcode word.
  public static func namespace(_ opcode: UInt32) -> UInt32 { opcode >> 24 }
  /// Extract the operation number inside an opcode namespace.
  public static func operation(_ opcode: UInt32) -> UInt32 { opcode & 0x00ff_ffff }
}

/// The firing mode of a signal wait submitted through a ring: fire once,
/// repeat, or report only edges. The values are the wire encoding of the
/// submission record's option bits, shared with `Object.waitAsync`.
public enum WaitOptions: UInt64, Equatable {
  /// Complete once and disarm the observer.
  case once = 0
  /// Complete for each matching signal state until cancelled.
  case `repeat` = 1
  /// Complete only for a transition into the requested signal state.
  case edge = 2
}

/// The decoded operands of a wait-signal submission record: the signal
/// mask, which must be nonzero because a wait on nothing could never
/// complete, and its firing mode.
public struct SignalWaitSubmission {
  /// The nonzero signal mask being observed.
  public let mask: UInt32
  /// Whether the wait is one-shot, repeating or edge-triggered.
  public let options: WaitOptions
  /// Create validated wait operands; nil when `mask` is zero and therefore
  /// no completion could ever become due.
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
  /// The first deadline on the timer object's clock.
  public let first: UInt64
  /// The repetition period, or zero for a one-shot arming.
  public let period: UInt64
  /// The coalescing slack the kernel may use when programming the timer.
  public let slack: UInt64
  /// Whether expiry is a system wake source.
  public let wake: Bool
  /// Create decoded timer operands. Entitlement admission for `wake` remains
  /// the backend's responsibility because it depends on the caller.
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
  /// User address of the message byte input or output range.
  public let bytesAddress: UInt64
  /// Byte input dimension for a write or output capacity for a read.
  public let byteCount: UInt64
  /// User address of the word-aligned handle array, ignored when empty.
  public let handlesAddress: UInt64
  /// Handle input dimension for a write or output capacity for a read.
  public let handleCount: UInt64

  /// Create decoded message operands. Range, permission and alignment
  /// admission happen at the user-memory boundary of the executing kernel.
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
  /// User address of the service-wire request bytes.
  public let requestAddress: UInt64
  /// Exact request byte count, including its 24-byte service header.
  public let requestByteCount: UInt64
  /// User address of the request handle-word array.
  public let requestHandlesAddress: UInt64
  /// Exact number of handles moved with the request.
  public let requestHandleCount: UInt64
  /// User address of the response byte output range.
  public let responseAddress: UInt64
  /// Capacity of the response byte output range.
  public let responseByteCapacity: UInt64
  /// User address of the response handle-name output array.
  public let responseHandlesAddress: UInt64
  /// Capacity of the response handle-name output array.
  public let responseHandleCapacity: UInt64

  /// Validate and retain the eight call operands. Nil when the request is
  /// not a legal channel message with a service header or a capacity cannot
  /// be represented by the call contract.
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

  /// Decode the eight words of one user-memory parameter block.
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
  /// A signal wait with validated mask and mode operands.
  case signalWait(SignalWaitSubmission)
  /// A timer arming; `periodic` selects the period operand's meaning.
  case timer(TimerSubmission, periodic: Bool)
  /// A channel write whose dimensions satisfy the wire message limits.
  case channelWrite(ChannelMessageSubmission)
  /// A channel read whose handle capacity fits the public call's width.
  case channelRead(ChannelMessageSubmission)
  /// An asynchronous channel call; the value is the user address of its
  /// 64-byte parameter block.
  case channelCall(parameterBlock: UInt64)
}

/// One validated IPC operation in a port submission ring: the IPC, timer and
/// signal operation set that TarwinIPC itself interprets. Other asynchronous
/// calls are `PortCallSubmission`.
public struct PortSubmission {
  /// The submitter's completion key.
  public let key: UInt64
  /// The object handle the operation acts on.
  public let object: UInt64
  /// The operation timeout where the operation has one. Signal waits,
  /// timers, channel writes and channel reads do not have one and keep this
  /// lane zero; a ring Channel.call uses it as the call deadline.
  public let deadline: UInt64
  /// The validated core operation and its operands.
  public let payload: PortSubmissionPayload

  /// Decode and validate one core IPC submission frame. Nil means malformed
  /// input; unknown opcodes are handled earlier by the ring dispatcher so
  /// they can complete as Unsupported.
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

  /// Decode and validate one core IPC submission directly from its wire
  /// record.
  public init?(record: borrowing RingRecord) {
    guard let frame = PortSubmissionFrame(record: record) else { return nil }
    self.init(frame: frame)
  }

  /// Re-encode this validated submission as its wire frame. This is the
  /// exact inverse of `init(frame:)`: the operation is in namespace zero,
  /// every unused operand lane is zero and operation-specific lanes carry
  /// the same values the parser validated. Userspace ring producers use this
  /// canonical spelling instead of duplicating lane assignments at every
  /// call site.
  @_semantics("tarwin.context.any")
  public func frame() -> PortSubmissionFrame {
    switch payload {
    case .signalWait(let wait):
      return PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.signalWait.rawValue, object: object,
        deadline: deadline, argument0: UInt64(wait.mask), argument1: wait.options.rawValue)
    case .timer(let timer, periodic: let periodic):
      return PortSubmissionFrame(
        key: key,
        opcode: periodic
          ? PortSubmissionOpcode.timerSetPeriodic.rawValue : PortSubmissionOpcode.timerSet.rawValue,
        object: object, deadline: deadline,
        argument0: timer.first, argument1: timer.slack,
        argument2: timer.period, argument3: timer.wake ? 1 : 0)
    case .channelWrite(let message), .channelRead(let message):
      let write: Bool
      if case .channelWrite = payload { write = true } else { write = false }
      return PortSubmissionFrame(
        key: key,
        opcode: write
          ? PortSubmissionOpcode.channelWrite.rawValue : PortSubmissionOpcode.channelRead.rawValue,
        object: object, deadline: deadline,
        argument0: message.bytesAddress, argument1: message.byteCount,
        argument2: message.handlesAddress, argument3: message.handleCount)
    case .channelCall(let parameterBlock):
      return PortSubmissionFrame(
        key: key, opcode: PortSubmissionOpcode.channelCall.rawValue, object: object,
        deadline: deadline, argument0: parameterBlock, argument1: 64)
    }
  }

  /// Encode this submission as the 64-byte record a userspace producer
  /// pushes into the port's submission ring.
  @_semantics("tarwin.context.any")
  public func record() -> RingRecord { frame().record() }

  /// Construct one validated signal-wait submission in its canonical wire
  /// shape. Nil is the same refusal as parsing the corresponding malformed
  /// record: a zero object, zero signal mask or noncanonical firing mode can
  /// never produce a completion.
  @_semantics("tarwin.context.any")
  public static func signalWait(
    key: UInt64, object: UInt64, mask: UInt32, options: WaitOptions
  ) -> PortSubmission? {
    PortSubmission(frame: PortSubmissionFrame(
      key: key, opcode: PortSubmissionOpcode.signalWait.rawValue, object: object,
      deadline: 0, argument0: UInt64(mask), argument1: options.rawValue))
  }

  /// Construct one validated one-shot timer submission.
  @_semantics("tarwin.context.any")
  public static func timerSet(
    key: UInt64, object: UInt64, first: UInt64, slack: UInt64, wake: Bool
  ) -> PortSubmission? {
    PortSubmission(frame: PortSubmissionFrame(
      key: key, opcode: PortSubmissionOpcode.timerSet.rawValue, object: object,
      deadline: 0, argument0: first, argument1: slack, argument3: wake ? 1 : 0))
  }

  /// Construct one validated periodic timer submission. `period` must be
  /// nonzero, exactly as the wire parser requires of the periodic form.
  @_semantics("tarwin.context.any")
  public static func timerSetPeriodic(
    key: UInt64, object: UInt64, first: UInt64, slack: UInt64, period: UInt64,
    wake: Bool
  ) -> PortSubmission? {
    PortSubmission(frame: PortSubmissionFrame(
      key: key, opcode: PortSubmissionOpcode.timerSetPeriodic.rawValue, object: object,
      deadline: 0, argument0: first, argument1: slack, argument2: period,
      argument3: wake ? 1 : 0))
  }

  /// Construct one validated ring `Channel.write` submission. The dimensions
  /// are input dimensions, so oversize is refused rather than narrowed.
  @_semantics("tarwin.context.any")
  public static func channelWrite(
    key: UInt64, object: UInt64, bytesAddress: UInt64, byteCount: UInt64,
    handlesAddress: UInt64, handleCount: UInt64
  ) -> PortSubmission? {
    PortSubmission(frame: PortSubmissionFrame(
      key: key, opcode: PortSubmissionOpcode.channelWrite.rawValue, object: object,
      deadline: 0, argument0: bytesAddress, argument1: byteCount,
      argument2: handlesAddress, argument3: handleCount))
  }

  /// Construct one validated ring `Channel.read` submission. The dimensions
  /// are output capacities; the executing drain narrows them to one maximum
  /// legal message before pinning, as the system-call form does.
  @_semantics("tarwin.context.any")
  public static func channelRead(
    key: UInt64, object: UInt64, bytesAddress: UInt64, byteCapacity: UInt64,
    handlesAddress: UInt64, handleCapacity: UInt64
  ) -> PortSubmission? {
    PortSubmission(frame: PortSubmissionFrame(
      key: key, opcode: PortSubmissionOpcode.channelRead.rawValue, object: object,
      deadline: 0, argument0: bytesAddress, argument1: byteCapacity,
      argument2: handlesAddress, argument3: handleCapacity))
  }

  /// Construct one validated ring `Channel.call` submission naming its
  /// 64-byte user-memory parameter block.
  @_semantics("tarwin.context.any")
  public static func channelCall(
    key: UInt64, object: UInt64, deadline: UInt64, parameterBlock: UInt64
  ) -> PortSubmission? {
    PortSubmission(frame: PortSubmissionFrame(
      key: key, opcode: PortSubmissionOpcode.channelCall.rawValue, object: object,
      deadline: deadline, argument0: parameterBlock, argument1: 64))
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

  /// The submitter's completion key.
  public let key: UInt64
  /// The train-private asynchronous system-call number.
  public let call: UInt64
  /// The operation timeout where the system call has one; zero otherwise.
  public let deadline: UInt64
  /// The first system-call operand.
  public let operand0: UInt64
  /// The second system-call operand.
  public let operand1: UInt64
  /// The third system-call operand.
  public let operand2: UInt64
  /// The fourth system-call operand.
  public let operand3: UInt64
  /// The fifth system-call operand, or the argument-block address when the
  /// owning call's encoding uses that lane as its tail pointer.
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

  /// Decode one namespace-one frame. The backend that owns `call` remains
  /// responsible for every operand, right, range and pin check.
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

  /// Re-encode this asynchronous system-call submission as its wire frame,
  /// the inverse of `init(frame:)`. Nil when the call number cannot be
  /// represented in namespace one's operation bits; every operand otherwise
  /// occupies the lane this type documents, with no per-call re-ordering in
  /// userspace.
  @_semantics("tarwin.context.any")
  public func frame() -> PortSubmissionFrame? {
    guard let opcode = Self.opcode(call: call) else { return nil }
    return PortSubmissionFrame(
      key: key, opcode: opcode, object: operand0, deadline: deadline,
      argument0: operand1, argument1: operand2, argument2: operand3,
      argument3: operand4)
  }

  /// Encode this submission as the 64-byte record a userspace producer
  /// pushes into the port's submission ring. Nil for an unrepresentable
  /// call number.
  @_semantics("tarwin.context.any")
  public func record() -> RingRecord? { frame()?.record() }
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

  /// Initialize `memory` as one fresh port-ring pair. Nil when the memory
  /// is not exactly large enough, is not 64-byte aligned, or does not use
  /// the port ring's 64-byte records. Existing bytes are never reset unless
  /// every geometric check has already passed.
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
