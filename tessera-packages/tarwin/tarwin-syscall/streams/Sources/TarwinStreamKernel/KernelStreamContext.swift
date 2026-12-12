import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinSync
import TarwinSyscall

@_semantics("tarwin.context.any")
private func failure(_ outcome: StreamOutcome) -> CallResult {
  let code: UInt32
  switch outcome {
  case .submitted: code = 0
  case .invalidArgument: code = 1
  case .invalidHandle: code = 2
  case .wrongType: code = 3
  case .accessDenied: code = 4
  case .notEntitled: code = 5
  case .outOfRange: code = 6
  case .unsupported: code = 10
  case .notFound: code = 20
  case .badState: code = 23
  case .peerClosed: code = 27
  case .outOfMemory: code = 30
  case .tooManyHandles: code = 33
  case .userDenied: code = 53
  case .deviceLost: code = 70
  case .deviceBusy: code = 71
  case .formatUnsupported: code = 72
  case .internalError: code = 90
  }
  return CallResult(status: syscallStatus(code, 1))
}

/// The completion kind of the stream calls (LibTessera §5.2).
private var streamKind: UInt32 { @_semantics("tarwin.context.any") get { 8 } }

/// The kernel's context for the stream calls of one thread: the native call
/// context of its process and the kernel's stream space. A kernel registers
/// LibTessera's provider and the device end's over it:
///
///     StreamCalls(context: KernelStreamContext(calls: context, streams: space))
///     StreamDeviceCalls(context: KernelStreamContext(calls: context, streams: space))
@safe
public struct KernelStreamContext<M: StreamCallMachine> {
  public var calls: KernelCallContext<M>
  public let streams: UnsafePointer<KernelStreamSpace>

  /// `streams` is pinned kernel storage that outlives the call.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, streams: UnsafePointer<KernelStreamSpace>) {
    self.calls = calls
    unsafe self.streams = streams
  }

  /// What a name resolved to: an end of a stream, held by a reference the
  /// caller releases with `release`.
  struct Held {
    let stream: Int
    let rights: UInt64
    let koid: UInt64
  }

  /// Resolve `name` to the `end` of a stream with every right in `need`,
  /// and take a reference to it that lasts until `release`. A handle to the
  /// other end carries none of this end's authority.
  // Invariant: The header comes from a grant; the extra reference taken
  // inside the read epoch keeps it, and so its record, alive afterwards.
  mutating func hold(_ name: UInt64, end: StreamEnd, need: UInt64) -> (Held?, StreamOutcome) {
    let streams = unsafe self.streams
    return calls.withRead { reader, lifecycle -> (Held?, StreamOutcome) in
      switch reader.pinWithinEpoch(name, kind: TarwinKind.stream, need: need) {
      case .invalidHandle: return (nil, .invalidHandle)
      case .wrongType: return (nil, .wrongType)
      case .accessDenied: return (nil, .accessDenied)
      case .found(let grant):
        var result: (Held?, StreamOutcome) = (nil, .wrongType)
        if let (stream, found) = unsafe streams.pointee.locate(grant.header) {
          if found != end {
            result = (nil, .accessDenied)
          } else if unsafe grant.header.pointee.retainIfLive() {
            result = unsafe (
              Held(stream: stream, rights: grant.rights, koid: grant.header.pointee.koid),
              .submitted
            )
          } else {
            result = (nil, .invalidHandle)
          }
        }
        _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
        return result
      }
    }
  }

  /// End a `hold`.
  // Invariant: The header is the pool's pinned storage and the reference
  // released is the one `hold` took.
  mutating func release(_ held: Held, end: StreamEnd) {
    let header = unsafe streams.pointee.header(of: held.stream, end)
    unsafe release(header)
  }

  // Invariant: The caller owns one reference to `header`.
  mutating func release(_ header: UnsafePointer<ObjectHeader>) {
    calls.withRead { _, lifecycle in
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
    }
  }

  /// The koid of the port `name` names with `WRITE`, zero for no port.
  // Invariant: The read view is the calling process's own; the port's
  // header is read while its grant holds it.
  mutating func port(_ name: UInt64) -> (UInt64, StreamOutcome) {
    guard name != 0 else { return (0, .submitted) }
    return calls.withRead { reader, lifecycle -> (UInt64, StreamOutcome) in
      switch reader.pinWithinEpoch(name, kind: TarwinKind.port, need: TarwinRights.write) {
      case .invalidHandle: return (0, .invalidHandle)
      case .wrongType: return (0, .wrongType)
      case .accessDenied: return (0, .accessDenied)
      case .found(let grant):
        let koid = unsafe grant.header.pointee.koid
        _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
        return (koid, .submitted)
      }
    }
  }

  // Invariant: The process state is the pinned storage the call context
  // was promised.
  @_semantics("tarwin.context.any")
  func reserve(port: UInt64, object: UInt64, name: UInt64, key: UInt64) -> IoReservation? {
    var ports = calls.machine.ports()
    return IoReservation(
      port: port, object: object, key: key, kind: streamKind,
      owner: OperationHandle(process: unsafe calls.process.pointee.koid, name: name),
      ports: &ports)
  }

  // Invariant: `destination` is the caller's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  func read(_ address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    unsafe copyWordsFromUser(
      from: address, into: destination, range: calls.machine.userRange,
      primitive: calls.machine.copy)
  }

  /// Read a `StreamDescriptor` from the caller and validate it. A real ring
  /// requires the negotiated nonzero size; a client's reconfiguration
  /// request may leave that size zero for the device to compute.
  func shape(at address: UInt64, requireNonzeroBufferSize: Bool = true) -> StreamShapeAssessment {
    var words = InlineArray<12, UInt64>(repeating: 0)
    var span = words.mutableSpan
    // Invariant: The span is the caller's kernel scratch, exactly what `read` is documented to write.
    guard span.withUnsafeMutableBufferPointer({ unsafe read(address, into: $0) }) else {
      return .refused(.invalidArgument)
    }
    return StreamShape.assess(words, requireNonzeroBufferSize: requireNonzeroBufferSize)
  }

  /// Read a `StreamPacket` from the caller: its fixed four words. Only the
  /// four defined metadata flag bits may be set, and the final reserved word
  /// must be zero. Timestamp, length and sequence bits are opaque stream data.
  func packet(at address: UInt64) -> InlineArray<4, UInt64>? {
    var words = InlineArray<4, UInt64>(repeating: 0)
    var span = words.mutableSpan
    // Invariant: The span is the caller's kernel scratch, exactly what `read` is documented to write.
    guard span.withUnsafeMutableBufferPointer({ unsafe read(address, into: $0) }),
      (words[1] >> 32) & ~0xf == 0,
      words[3] == 0
    else { return nil }
    return words
  }

  /// Resolve the `count` Memory handle names at `address` into references
  /// the caller owns: each must carry `need` and be a buffer the Memory
  /// owner accepts for `bytes` bytes.
  // Invariant: Each header comes from a grant and is retained inside the
  // read epoch before the grant is dropped.
  mutating func buffers(at address: UInt64, count: Int, bytes: UInt64, need: UInt64)
    -> (StreamBuffers, StreamOutcome)
  {
    var names = InlineArray<32, UInt64>(repeating: 0)
    var span = names.mutableSpan
    let copied = span.withUnsafeMutableBufferPointer { all in
      // Invariant: The span is the caller's kernel scratch, exactly what `read` is documented to write.
      unsafe read(address, into: UnsafeMutableBufferPointer(rebasing: all[0..<count]))
    }
    var buffers = StreamBuffers()
    guard copied else { return (buffers, .invalidArgument) }
    let machine = calls.machine
    var index = 0
    var refusal = StreamOutcome.submitted
    while index < count, refusal == .submitted {
      let name = names[index]
      // Invariant: The space pointers are the pinned storage the context was promised; object references are dropped once.
      let found = unsafe calls.withRead { reader, lifecycle
        -> (UnsafePointer<ObjectHeader>?, StreamOutcome) in
        switch reader.pinWithinEpoch(name, kind: TarwinKind.memory, need: need) {
        case .invalidHandle: return (nil, .invalidHandle)
        case .wrongType: return (nil, .wrongType)
        case .accessDenied: return (nil, .accessDenied)
        case .found(let grant):
          var result: (UnsafePointer<ObjectHeader>?, StreamOutcome) = (nil, .invalidArgument)
          // Invariant: The grant pins its object for the table's read epoch; the reference is dropped exactly once here.
          if unsafe machine.streamBuffer(grant.header, bytes: bytes),
            // Invariant: The grant pins its object for the table's read epoch; the reference is dropped exactly once here.
            unsafe grant.header.pointee.retainIfLive()
          {
            // Invariant: The grant pins its object for the table's read epoch; the reference is dropped exactly once here.
            unsafe result = (grant.header, .submitted)
          }
          // Invariant: Pinned kernel storage of the documented extent; no user-controlled index reaches the access.
          // Invariant: The grant pins its object for the table's read epoch; the reference is dropped exactly once here.
          _ = unsafe grant.drop { unsafe lifecycle.retire($0) }
          // Invariant: The value forms no pointer and escapes nothing; only the references already accounted move.
          return unsafe result
        }
      }
      // Invariant: The index stays below the inline array's fixed count, which the slot geometry never exceeds.
      unsafe buffers.headers[index] = found.0
      // Invariant: The value forms no pointer and escapes nothing; only the references already accounted move.
      refusal = unsafe found.1
      index += 1
    }
    if refusal != .submitted { discard(buffers) }
    return (buffers, refusal)
  }

  /// Release the references of `buffers`.
  // Invariant: Each header is one the caller owns a reference to.
  mutating func discard(_ buffers: StreamBuffers) {
    var index = 0
    while index < KernelStreamSpace.slotsPerStream {
      if let header = unsafe buffers.headers[index] { unsafe release(header) }
      index += 1
    }
  }

  /// The rights a stream's creator must hold on each of its buffers: what
  /// the client is given, and `TRANSFER`, since it is given to another.
  @_semantics("tarwin.context.any")
  static func bufferNeed(_ shape: StreamShape) -> UInt64 {
    TarwinRights.transfer | TarwinRights.read | TarwinRights.map
      | (shape.isOutput ? TarwinRights.write : 0)
  }

  // MARK: The device end

  /// `Stream.create(descriptor, buffers)`: make a stream over the caller's
  /// Memory objects and install both ends in the caller's table. `buffers`
  /// is the address of `bufferCount` Memory handle names. Answers the
  /// device end's name, then the client end's, which the caller hands to
  /// its client.
  // Invariant: `streams` and the process state are the pinned storage the
  // initializers were promised; a fresh stream is the caller's alone until
  // its handles are installed.
  public mutating func create(descriptor: UInt64, buffers address: UInt64) -> CallResult {
    let shape: StreamShape
    switch self.shape(at: descriptor) {
    case .valid(let valid): shape = valid
    case .refused(let refusal): return failure(refusal)
    }
    let (buffers, refusal) = buffers(
      at: address, count: shape.bufferCount, bytes: shape.bufferSize,
      need: Self.bufferNeed(shape))
    guard refusal == .submitted else { return failure(refusal) }
    let streams = unsafe self.streams
    guard
      let stream = unsafe streams.pointee.create(
        shape: shape, buffers: buffers, job: calls.process.pointee.job)
    else {
      discard(buffers)
      return failure(.outOfMemory)
    }
    let client = unsafe streams.pointee.header(of: stream, .client)
    let device = unsafe streams.pointee.header(of: stream, .device)
    return calls.withWriter { table, lifecycle -> CallResult in
      var result = failure(.tooManyHandles)
      if case .installed(let first) = unsafe table.install(
        device, rights: KernelStreamSpace.streamRights)
      {
        if case .installed(let second) = unsafe table.install(
          client, rights: KernelStreamSpace.streamRights)
        {
          result = CallResult(first: first, second: second)
        } else {
          _ = unsafe table.close(first) { unsafe lifecycle.retire($0) }
        }
      }
      // The creator's references end here: the handles keep the ends, and
      // an end that got no handle is destroyed.
      if unsafe device.pointee.release() == .destroy { unsafe lifecycle.retire(device) }
      if unsafe client.pointee.release() == .destroy { unsafe lifecycle.retire(client) }
      return result
    }
  }

  /// `Stream.next(stream, out)`: take the next event of the device end
  /// named with `READ` and write its 112 bytes at `out`. Answers 1 when an
  /// event was written and 0 when there is none; wait for `READABLE`.
  // Invariant: The event is copied to the caller outside every lock, with a
  // reference to the end held, so it can be put back if the copy faults.
  public mutating func next(stream name: UInt64, out: UInt64) -> CallResult {
    let (held, refusal) = hold(name, end: .device, need: TarwinRights.read)
    guard let held else { return failure(refusal) }
    let streams = unsafe self.streams
    let machine = calls.machine
    let (event, closed) = unsafe streams.pointee.next(held.stream)
    var result = CallResult(first: 0)
    if let event {
      let span = event.words.span
      let written = span.withUnsafeBufferPointer { source in
        unsafe copyWordsToUser(
          to: out, from: source, range: machine.userRange, primitive: machine.copy)
      }
      if written {
        result = CallResult(first: 1)
      } else {
        unsafe streams.pointee.restore(held.stream, event)
        result = failure(.invalidArgument)
      }
    } else if closed {
      result = failure(.peerClosed)
    }
    unsafe streams.pointee.settle(held.stream, machine: machine)
    release(held, end: .device)
    return result
  }

  /// `Stream.complete(stream, index, packet, status)`: the device end named
  /// with `WRITE` returns a slot it holds; the client's `Stream.enqueue`
  /// completes. `status` is 0, 73 (`Overrun`) or 74 (`Underrun`).
  public mutating func complete(stream name: UInt64, index: UInt64, packet: UInt64, status: UInt64)
    -> CallResult
  {
    let (held, refusal) = hold(name, end: .device, need: TarwinRights.write)
    guard let held else { return failure(refusal) }
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    let streams = unsafe self.streams
    let machine = calls.machine
    var outcome = StreamOutcome.invalidArgument
    if status == 0 || status == 73 || status == 74, let words = self.packet(at: packet) {
      // Invariant: `streams` is the pinned space storage the context was promised at construction.
      outcome = unsafe streams.pointee.complete(
        held.stream, slot: index, packet: words, status: UInt32(status), now: machine.monotonic())
    }
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    unsafe streams.pointee.settle(held.stream, machine: machine)
    release(held, end: .device)
    return failure(outcome)
  }

  /// `Stream.lost(stream, count, flags)`: the device end named with `WRITE`
  /// reports `count` buffers lost. Bit 0 of `flags` enqueues again the
  /// slots the device held (a driver restart).
  public mutating func lost(stream name: UInt64, count: UInt64, flags: UInt64) -> CallResult {
    guard flags & ~1 == 0, count != 0 || flags != 0 else { return failure(.invalidArgument) }
    let (held, refusal) = hold(name, end: .device, need: TarwinRights.write)
    guard let held else { return failure(refusal) }
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    let streams = unsafe self.streams
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    let outcome = unsafe streams.pointee.lost(held.stream, count: count, requeue: flags & 1 != 0)
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    unsafe streams.pointee.settle(held.stream, machine: calls.machine)
    release(held, end: .device)
    return failure(outcome)
  }

  /// `Stream.configure(stream, descriptor, buffers, status)`: the device
  /// end named with `MANAGE` answers the client's `Stream.reconfigure`.
  /// With a zero `status` the stream takes the descriptor and the Memory
  /// objects named at `buffers`, as `Stream.create` does; otherwise the
  /// client's call fails with `status`, a LibTessera error code.
  public mutating func configure(
    stream name: UInt64, descriptor: UInt64, buffers address: UInt64, status: UInt64
  ) -> CallResult {
    guard status <= UInt64(UInt32.max) else { return failure(.invalidArgument) }
    let (held, refusal) = hold(name, end: .device, need: TarwinRights.manage)
    guard let held else { return failure(refusal) }
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    let streams = unsafe self.streams
    var outcome = StreamOutcome.invalidArgument
    if status != 0 {
      var none = StreamBuffers()
      // Invariant: `streams` is the pinned space storage the context was promised at construction.
      outcome = unsafe streams.pointee.configure(
        held.stream, shape: nil, buffers: &none, status: UInt32(status))
    } else {
      switch self.shape(at: descriptor) {
      case .valid(let shape):
        var (buffers, refusal) = buffers(
          at: address, count: shape.bufferCount, bytes: shape.bufferSize,
          need: Self.bufferNeed(shape))
        outcome = refusal
        if refusal == .submitted {
          // Invariant: `streams` is the pinned space storage the context was promised at construction.
          outcome = unsafe streams.pointee.configure(
            held.stream, shape: shape, buffers: &buffers, status: 0)
          // The new ring's references on a refusal, the old ring's otherwise.
          discard(buffers)
        }
      case .refused(let refusal):
        outcome = refusal
      }
    }
    // Invariant: `streams` is the pinned space storage the context was promised at construction.
    unsafe streams.pointee.settle(held.stream, machine: calls.machine)
    release(held, end: .device)
    return failure(outcome)
  }
}

extension KernelStreamContext: StreamContext {
  public mutating func preflight(stream: UInt64, need: UInt64, port: UInt64) -> StreamOutcome? {
    if stream != 0 {
      let (held, refusal) = hold(stream, end: .client, need: need)
      guard let held else { return refusal }
      release(held, end: .client)
    }
    let (_, refusal) = self.port(port)
    return refusal == .submitted ? nil : refusal
  }

  public mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    userBufferInRange(
      address, count, calls.machine.userRange.lowerBound, calls.machine.userRange.upperBound)
  }

  // Invariant: `into` is the dispatcher's kernel scratch; the user address
  // goes only to the machine's fault-recoverable accessors.
  public mutating func readBytes(from address: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    unsafe calls.readBytes(from: address, into: into)
  }

  // Invariant: `words` holds the argument count the provider checked for
  // `number`, so every index is inside it.
  public mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> StreamOutcome {
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    switch number {
    case TarwinCall.deviceList, TarwinCall.streamOpen:
      let (port, refusal) = unsafe self.port(words[number == TarwinCall.deviceList ? 3 : 1])
      guard refusal == .submitted else { return refusal }
      return unsafe machine.forwardStream(
        number: number, words: words, process: process, stream: 0, port: port)
    case TarwinCall.streamControl:
      let (port, refusal) = unsafe self.port(words[6])
      guard refusal == .submitted else { return refusal }
      let (held, missing) = unsafe hold(words[0], end: .client, need: TarwinRights.write)
      guard let held else { return missing }
      let outcome = unsafe machine.forwardStream(
        number: number, words: words, process: process, stream: held.koid, port: port)
      release(held, end: .client)
      return outcome
    default: break
    }
    // The rest act on the stream itself.
    let name = unsafe words[0]
    let portWord = unsafe words[words.count - 2]
    let key = unsafe words[words.count - 1]
    let (port, refusal) = self.port(portWord)
    guard refusal == .submitted else { return refusal }
    let need: UInt64 =
      number == TarwinCall.streamEnqueue
      ? 0 : number == TarwinCall.streamReconfigure ? TarwinRights.manage : TarwinRights.write
    let (held, missing) = hold(name, end: .client, need: need)
    guard let held else { return missing }
    let streams = unsafe self.streams
    let context = self
    let reserve = { () -> IoReservation? in
      context.reserve(port: port, object: held.koid, name: name, key: key)
    }
    var outcome = StreamOutcome.invalidArgument
    var own: IoReservation? = nil
    switch number {
    case TarwinCall.streamEnqueue:
      if port != 0, let packet = unsafe self.packet(at: words[2]) {
        outcome = unsafe streams.pointee.enqueue(
          held.stream, slot: words[1], packet: packet, rights: held.rights,
          now: machine.monotonic(), reserve: reserve)
      }
    case TarwinCall.streamStart, TarwinCall.streamStop:
      switch unsafe streams.pointee.transition(
        held.stream, running: number == TarwinCall.streamStart, wanted: port != 0,
        reserve: reserve)
      {
      case .failed(let refusal): outcome = refusal
      case .done(let reservation):
        own = reservation
        outcome = .submitted
      }
    case TarwinCall.streamFlush:
      if port != 0 { outcome = unsafe streams.pointee.flush(held.stream, reserve: reserve) }
    default:
      if port != 0 {
        switch unsafe self.shape(at: words[1], requireNonzeroBufferSize: false) {
        case .valid(let shape):
          outcome = unsafe streams.pointee.reconfigure(
            held.stream, wanted: shape.words, reserve: reserve)
        case .refused(let refusal):
          outcome = refusal
        }
      }
    }
    // A stop's cancelled slots complete before the stop itself.
    unsafe streams.pointee.settle(held.stream, machine: machine)
    if let own {
      unsafe streams.pointee.finish(StreamDone(reservation: own, error: 0), machine: machine)
    }
    release(held, end: .client)
    return outcome
  }

  // Invariant: The Memory header carries the reference `buffer` took for
  // the caller until its handle is installed.
  public mutating func buffer(stream: UInt64, index: UInt64) -> (StreamOutcome?, UInt64) {
    let (held, refusal) = hold(stream, end: .client, need: TarwinRights.inspect)
    guard let held else { return (refusal, 0) }
    let found = unsafe streams.pointee.buffer(held.stream, slot: index)
    release(held, end: .client)
    guard let memory = unsafe found.memory else { return unsafe (found.refusal, 0) }
    let rights =
      unsafe TarwinRights.map | TarwinRights.read
      | (found.output ? TarwinRights.write : 0)
    return calls.withWriter { table, lifecycle -> (StreamOutcome?, UInt64) in
      let result: (StreamOutcome?, UInt64)
      switch unsafe table.install(memory, rights: rights) {
      case .installed(let name): result = (nil, name)
      case .limit: result = (.tooManyHandles, 0)
      case .invalidHandle: result = (.invalidHandle, 0)
      case .accessDenied: result = (.accessDenied, 0)
      }
      if unsafe memory.pointee.release() == .destroy { unsafe lifecycle.retire(memory) }
      return result
    }
  }
}

/// The device end's calls (`tarwin-syscall/extensions.txt`, the bank at
/// 0x10300), over the stream context.
public struct StreamDeviceCalls<M: StreamCallMachine>: CallProvider {
  public var context: KernelStreamContext<M>
  public init(context: KernelStreamContext<M>) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.streamCreate, TarwinCall.streamNext: return 2
    case TarwinCall.streamLost: return 3
    case TarwinCall.streamComplete, TarwinCall.streamConfigure: return 4
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return failure(argumentCount(for: number) == nil ? .unsupported : .invalidArgument)
    }
    switch number {
    case TarwinCall.streamCreate:
      return unsafe context.create(descriptor: words[0], buffers: words[1])
    case TarwinCall.streamNext: return unsafe context.next(stream: words[0], out: words[1])
    case TarwinCall.streamComplete:
      return unsafe context.complete(
        stream: words[0], index: words[1], packet: words[2], status: words[3])
    case TarwinCall.streamLost:
      return unsafe context.lost(stream: words[0], count: words[1], flags: words[2])
    default:
      return unsafe context.configure(
        stream: words[0], descriptor: words[1], buffers: words[2], status: words[3])
    }
  }
}
