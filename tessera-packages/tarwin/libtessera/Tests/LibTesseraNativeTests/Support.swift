import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import Testing

// The kernel side of these tests is the kernel's own code: the real entry
// dispatcher and the real call providers decode every word LibTessera
// sends, for each instruction set. What the tests supply is only the
// object behind the provider, which records what the kernel understood.

typealias TarwinCall = TarwinSyscall.TarwinCall

func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

func string(_ raw: UnsafeRawBufferPointer) -> String {
  String(decoding: raw, as: UTF8.self)
}

/// What the kernel-side objects saw and what they answer.
final class Seen {
  var log: [(level: UInt32, subsystem: String, category: String, message: String)] = []
  var trace: [String] = []
  var enabledCategories: Set<String> = []
  var wakeLocks: [(kind: UInt32, reason: String, timeout: UInt64, port: UInt64, key: UInt64)] = []
  var wakes: [(deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64)] = []
  var power = [UInt8](repeating: 0, count: 64)
  var clocks: [UInt32: UInt64] = [:]
  var details: RealtimeDetailsState?
  var spawns: [(entry: UInt64, argument: UInt64, stack: UInt64, guardSize: UInt64, qos: UInt32,
    detached: Bool, name: String)] = []
  var launches: [(executable: UInt64, name: String, arguments: UInt64, entries: [UInt8],
    flags: UInt32, job: UInt64, stack: UInt64, port: UInt64, key: UInt64)] = []
  var channelCalls: [(channel: UInt64, request: [UInt8], requestHandles: [UInt64],
    responseCapacity: UInt64, responseHandleCapacity: UInt32, deadline: UInt64, port: UInt64,
    key: UInt64)] = []
  /// Calls the providers hand on as validated words.
  var forwarded: [(number: UInt64, words: [UInt64])] = []
  var fileIo: [(file: UInt64, offset: UInt64, buffers: [(UInt64, UInt64)], write: Bool,
    port: UInt64, key: UInt64)] = []
  var fileMemory: [(file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64,
    length: UInt64, write: Bool, port: UInt64, key: UInt64)] = []
  var fileInfo = [UInt8](repeating: 0, count: 48)
  var endpoints: [(family: UInt32, proto: UInt32, options: UInt64)] = []
  var info: [UInt32: [UInt8]] = [:]
  var watchEvents: [UInt8] = []
  /// Stream descriptors as the kernel copied them at entry.
  var descriptors: [[UInt8]] = []
  /// Calls with no provider in the syscall package: the raw words.
  var raw: [(number: UInt64, words: [UInt64])] = []
  var rawResult = CallResult()
  /// The call a server thread finds waiting, and what servers answered.
  var pendingCall: (transaction: UInt64, bytes: [UInt8], handles: [UInt64])?
  var receives: [(channel: UInt64, capacity: UInt64, handleCapacity: UInt32, deadline: UInt64)] = []
  var replies: [(channel: UInt64, transaction: UInt64, bytes: [UInt8], handles: [UInt64])] = []
  /// Threads the kernel created suspended, and the handles then started.
  var created: [ThreadLaunch] = []
  var started: [UInt64] = []
  var createOutcome: ThreadCreateOutcome?
  /// Current-thread control as the kernel-side scheduler object saw it.
  var yields = 0
  var sleeps: [UInt64] = []
  var cancelSleeps = false
  var tlsBase: UInt64 = 0
  var refuseTlsBase = false
  /// When set, answers a raw call instead of `rawResult`.
  var rawAnswer: ((UInt64, [UInt64]) -> CallResult)?
}

let wholeUserRange: Range<UInt64> = 0..<(1 << 62)

func peek(_ address: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
  if into.isEmpty { return true }
  guard let source = UnsafeRawPointer(bitPattern: UInt(address)) else { return false }
  into.copyMemory(from: UnsafeRawBufferPointer(start: source, count: into.count))
  return true
}

func poke(_ address: UInt64, from: UnsafeRawBufferPointer) -> Bool {
  if from.isEmpty { return true }
  guard let target = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return false }
  UnsafeMutableRawBufferPointer(start: target, count: from.count).copyMemory(from: from)
  return true
}

func load(_ address: UInt64, _ count: Int) -> [UInt8] {
  var out = [UInt8](repeating: 0, count: count)
  _ = out.withUnsafeMutableBytes { peek(address, into: $0) }
  return out
}

struct Model: LogCallContext, TraceCallContext, PowerCallContext, TimeCallClock,
  TimeDetailsSource, ThreadSpawnContext, ProcessLaunchContext, ChannelCallContext,
  NamespaceContext, FileIoContext, EndpointIoContext, StreamContext, SystemInfoContext
{
  let seen: Seen
  var userRange: Range<UInt64> { wholeUserRange }
  func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    peek(from, into: into)
  }
  func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool { poke(to, from: from) }
  func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool { address != 0 || count == 0 }

  func appendRecord(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    seen.log.append((level, string(subsystem), string(category), string(message)))
  }

  func categoryEnabled(_ category: UnsafeRawBufferPointer) -> Bool {
    seen.enabledCategories.contains(string(category))
  }
  func recordBegin(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer
  ) { seen.trace.append("begin \(string(category)) \(string(name)) \(string(args))") }
  func recordEnd(category: UnsafeRawBufferPointer) { seen.trace.append("end \(string(category))") }
  func recordInstant(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer
  ) { seen.trace.append("instant \(string(category)) \(string(name)) \(string(args))") }
  func recordCounter(category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, value: Int64)
  { seen.trace.append("counter \(string(category)) \(string(name)) \(value)") }
  func recordFlow(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, flowId: UInt64, phase: UInt32
  ) { seen.trace.append("flow \(string(category)) \(string(name)) \(flowId) \(phase)") }

  func copyPowerInfo(into: UnsafeMutableRawBufferPointer) { into.copyBytes(from: seen.power) }
  func acquireWakeLock(
    kind: UInt32, reason: Range<UInt64>, timeout: UInt64, port: UInt64, key: UInt64
  ) -> PowerOutcome {
    seen.wakeLocks.append(
      (kind, String(decoding: load(reason.lowerBound, reason.count), as: UTF8.self), timeout,
        port, key))
    return .ok(0)
  }
  func scheduleWake(deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64)
    -> PowerOutcome
  {
    seen.wakes.append((deadline, tolerance, port, key))
    return .ok(0)
  }

  func read(clock: UInt32) -> UInt64? { seen.clocks[clock] }
  func resolution(clock: UInt32) -> UInt64? { seen.clocks[clock].map { _ in 1 } }
  func realtimeDetails() -> RealtimeDetailsState? { seen.details }

  func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64, qos: UInt32,
    detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome {
    seen.spawns.append((entry, argument, stackSize, guardSize, qos, detached, string(name)))
    return .spawned(0x7700 + UInt64(seen.spawns.count))
  }

  func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome? { nil }
  func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome {
    seen.launches.append(
      (executable, string(name), arguments,
        Array(initialEntries.prefix(Int(initialCount) * 16)), flags, job, stackSize, port, key))
    return .submitted
  }

  func preflight(channel: UInt64, port: UInt64) -> ChannelCallOutcome? { nil }
  func call(
    channel: UInt64, request: UInt64, requestCount: UInt64, requestHandles: UInt64,
    requestHandleCount: UInt32, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCapacity: UInt32, deadline: UInt64, port: UInt64,
    key: UInt64
  ) -> ChannelCallOutcome {
    let handles = load(requestHandles, Int(requestHandleCount) * 8).withUnsafeBytes {
      Array($0.bindMemory(to: UInt64.self))
    }
    seen.channelCalls.append(
      (channel, load(request, Int(requestCount)), handles, responseCount,
        responseHandleCapacity, deadline, port, key))
    return .submitted
  }

  func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64) -> NamespaceOutcome? {
    nil
  }
  func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> NamespaceOutcome {
    seen.forwarded.append((number, Array(words)))
    return .submitted
  }
  func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64) {
    seen.forwarded.append((TarwinCall.nodeWatch, [node, mask]))
    return (nil, 0x5151)
  }
  func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64) -> (NamespaceOutcome?, UInt64) {
    let count = min(Int(outBytes), seen.watchEvents.count)
    _ = seen.watchEvents.withUnsafeBytes {
      poke(out, from: UnsafeRawBufferPointer(rebasing: $0[..<count]))
    }
    return (nil, UInt64(count))
  }

  func preflight(file: UInt64, need: UInt64, port: UInt64) -> FileIoOutcome? { nil }
  func io(
    file: UInt64, offset: UInt64, buffers: UInt64, bufferCount: UInt32, write: Bool, port: UInt64,
    key: UInt64
  ) -> FileIoOutcome {
    let pairs = load(buffers, Int(bufferCount) * 16).withUnsafeBytes { raw in
      (0..<Int(bufferCount)).map {
        (raw.load(fromByteOffset: $0 * 16, as: UInt64.self),
          raw.load(fromByteOffset: $0 * 16 + 8, as: UInt64.self))
      }
    }
    seen.fileIo.append((file, offset, pairs, write, port, key))
    return .submitted
  }
  func ioMemory(
    file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64, length: UInt64,
    write: Bool, port: UInt64, key: UInt64
  ) -> FileIoOutcome {
    seen.fileMemory.append((file, offset, memory, memoryOffset, length, write, port, key))
    return .submitted
  }
  func control(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> FileIoOutcome {
    seen.forwarded.append((number, Array(words)))
    return .submitted
  }
  func info(file: UInt64, into address: UInt64) -> FileIoOutcome {
    _ = seen.fileInfo.withUnsafeBytes { poke(address, from: $0) }
    return .submitted
  }

  func preflight(endpoint: UInt64, need: UInt64, port: UInt64) -> EndpointIoOutcome? { nil }
  func create(family: UInt32, proto: UInt32, options: UInt64) -> (EndpointIoOutcome, UInt64) {
    seen.endpoints.append((family, proto, options))
    return (.created, 0xE0 + UInt64(seen.endpoints.count))
  }
  func state(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome {
    seen.forwarded.append((number, Array(words)))
    return .submitted
  }
  func async(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome {
    seen.forwarded.append((number, Array(words)))
    return .submitted
  }

  func preflight(stream: UInt64, need: UInt64, port: UInt64) -> StreamOutcome? { nil }
  func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> StreamOutcome {
    if number == TarwinCall.streamOpen { seen.descriptors.append(load(words[0], 96)) }
    seen.forwarded.append((number, Array(words)))
    return .submitted
  }
  func buffer(stream: UInt64, index: UInt64) -> (StreamOutcome?, UInt64) {
    (nil, 0xB000 + index)
  }

  func copyInfo(topic: UInt32, version: UInt32, into: UnsafeMutableRawBufferPointer) {
    into.copyBytes(from: seen.info[topic] ?? [])
  }
}

extension Model: ThreadControlContext {
  mutating func yieldNow() { seen.yields += 1 }

  mutating func sleep(until deadline: UInt64) -> Bool {
    seen.sleeps.append(deadline)
    return !seen.cancelSleeps
  }

  func tlsBase() -> UInt64 { seen.tlsBase }

  mutating func setTlsBase(_ base: UInt64) { seen.tlsBase = base }

  mutating func replaceTlsBase(_ base: UInt64) -> Bool {
    guard !seen.refuseTlsBase else { return false }
    seen.tlsBase = base
    return true
  }
}

extension Model: ServiceReceiveContext, ServiceReplyContext, ThreadCreationContext {
  func preflightReceive(channel: UInt64) -> ServiceCallError? { channel == 0 ? .invalidHandle : nil }
  func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64, requestHandles: UInt64,
    requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    seen.receives.append((channel, requestCapacity, requestHandleCapacity, deadline))
    guard let call = seen.pendingCall else { return .failed(.timeout) }
    guard UInt64(call.bytes.count) <= requestCapacity else {
      return .failed(.bufferTooSmall(requiredBytes: UInt64(call.bytes.count)))
    }
    guard call.handles.count <= Int(requestHandleCapacity) else { return .failed(.tooManyHandles) }
    seen.pendingCall = nil
    _ = call.bytes.withUnsafeBytes { poke(request, from: $0) }
    _ = call.handles.withUnsafeBytes { poke(requestHandles, from: $0) }
    return .received(
      transaction: call.transaction, bytes: UInt64(call.bytes.count),
      handles: UInt64(call.handles.count))
  }

  func preflightReply(channel: UInt64) -> ServiceCallError? { channel == 0 ? .invalidHandle : nil }
  func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    let handles = load(responseHandles, Int(responseHandleCount) * 8).withUnsafeBytes {
      Array($0.bindMemory(to: UInt64.self))
    }
    seen.replies.append((channel, transaction, load(response, Int(responseCount)), handles))
    return .replied
  }

  func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome {
    if let outcome = seen.createOutcome { return outcome }
    seen.created.append(launch)
    return .created(0x7000 + UInt64(seen.created.count))
  }
  func startThread(named: UInt64) -> ThreadStartOutcome {
    guard named > 0x7000, named <= 0x7000 + UInt64(seen.created.count) else { return .invalidHandle }
    guard !seen.started.contains(named) else { return .badState }
    seen.started.append(named)
    return .started
  }
}

/// Every provider of the syscall package behind one dispatch, as the kernel
/// composes them; numbers none of them serves are recorded as raw words.
struct Kernel: CallProvider {
  let seen: Seen
  var log: LogCalls<Model>
  var trace: TraceCalls<Model>
  var power: PowerCalls<Model>
  var time: TimeCalls<Model>
  var details: TimeDetailsCalls<Model>
  var spawn: ThreadSpawnCalls<Model>
  var launch: ProcessLaunchCalls<Model>
  var channel: ChannelCallCalls<Model>
  var namespace: NamespaceCalls<Model>
  var file: FileIoCalls<Model>
  var endpoint: EndpointIoCalls<Model>
  var stream: StreamCalls<Model>
  var system: SystemInfoCalls<Model>
  var receive: ServiceReceiveCalls<Model>
  var reply: ServiceReplyCalls<Model>
  var creation: ThreadCreationCalls<Model>
  var control: ThreadControlCalls<Model>
  /// Word counts of calls served elsewhere in the kernel.
  var rawCounts: [UInt64: UInt32] = [:]

  init(seen: Seen) {
    self.seen = seen
    let model = Model(seen: seen)
    log = LogCalls(context: model)
    trace = TraceCalls(context: model)
    power = PowerCalls(context: model)
    time = TimeCalls(clock: model)
    details = TimeDetailsCalls(context: model)
    spawn = ThreadSpawnCalls(context: model)
    launch = ProcessLaunchCalls(context: model)
    channel = ChannelCallCalls(context: model)
    namespace = NamespaceCalls(context: model)
    file = FileIoCalls(context: model)
    endpoint = EndpointIoCalls(context: model)
    stream = StreamCalls(context: model)
    system = SystemInfoCalls(context: model)
    receive = ServiceReceiveCalls(context: model)
    reply = ServiceReplyCalls(context: model)
    creation = ThreadCreationCalls(context: model)
    control = ThreadControlCalls(context: model)
  }

  func argumentCount(for number: UInt64) -> UInt32? {
    if let n = log.argumentCount(for: number) { return n }
    if let n = trace.argumentCount(for: number) { return n }
    if let n = power.argumentCount(for: number) { return n }
    if let n = time.argumentCount(for: number) { return n }
    if let n = details.argumentCount(for: number) { return n }
    if let n = spawn.argumentCount(for: number) { return n }
    if let n = launch.argumentCount(for: number) { return n }
    if let n = channel.argumentCount(for: number) { return n }
    if let n = namespace.argumentCount(for: number) { return n }
    if let n = file.argumentCount(for: number) { return n }
    if let n = endpoint.argumentCount(for: number) { return n }
    if let n = stream.argumentCount(for: number) { return n }
    if let n = system.argumentCount(for: number) { return n }
    if let n = receive.argumentCount(for: number) { return n }
    if let n = reply.argumentCount(for: number) { return n }
    if let n = creation.argumentCount(for: number) { return n }
    if let n = control.argumentCount(for: number) { return n }
    return rawCounts[number]
  }

  func copyUserWords(from address: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    peek(address, into: UnsafeMutableRawBufferPointer(into))
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if log.argumentCount(for: number) != nil { return log.invoke(number: number, words: words) }
    if trace.argumentCount(for: number) != nil {
      return trace.invoke(number: number, words: words)
    }
    if power.argumentCount(for: number) != nil {
      return power.invoke(number: number, words: words)
    }
    if time.argumentCount(for: number) != nil { return time.invoke(number: number, words: words) }
    if details.argumentCount(for: number) != nil {
      return details.invoke(number: number, words: words)
    }
    if spawn.argumentCount(for: number) != nil {
      return spawn.invoke(number: number, words: words)
    }
    if launch.argumentCount(for: number) != nil {
      return launch.invoke(number: number, words: words)
    }
    if channel.argumentCount(for: number) != nil {
      return channel.invoke(number: number, words: words)
    }
    if namespace.argumentCount(for: number) != nil {
      return namespace.invoke(number: number, words: words)
    }
    if file.argumentCount(for: number) != nil { return file.invoke(number: number, words: words) }
    if endpoint.argumentCount(for: number) != nil {
      return endpoint.invoke(number: number, words: words)
    }
    if stream.argumentCount(for: number) != nil {
      return stream.invoke(number: number, words: words)
    }
    if system.argumentCount(for: number) != nil {
      return system.invoke(number: number, words: words)
    }
    if receive.argumentCount(for: number) != nil {
      return receive.invoke(number: number, words: words)
    }
    if reply.argumentCount(for: number) != nil { return reply.invoke(number: number, words: words) }
    if creation.argumentCount(for: number) != nil {
      return creation.invoke(number: number, words: words)
    }
    if control.argumentCount(for: number) != nil {
      return control.invoke(number: number, words: words)
    }
    seen.raw.append((number, Array(words)))
    if let answer = seen.rawAnswer { return answer(number, Array(words)) }
    return seen.rawResult
  }
}

/// The trap: registers in, the kernel's dispatcher, registers out.
struct KernelGate: NativeGate {
  let isa: CallISA
  var kernel: Kernel
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: wholeUserRange,
        number: number, registers: registers, scratch: scratch, provider: &kernel)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}


/// The trap in front of an endpoint entry that admits the transmit-time
/// flag as NET-047 defines it. `TarwinKernelCalls.EndpointIoCalls` still
/// refuses every send flag above `More` (spec-audit section 31), so the
/// composed `Kernel` cannot show what a timed send puts in the registers;
/// this one takes its argument counts from that kernel and records the words.
struct SendGate: NativeGate, CallProvider {
  let isa: CallISA
  let kernel: Kernel

  func argumentCount(for number: UInt64) -> UInt32? { kernel.argumentCount(for: number) }
  func copyUserWords(from address: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    peek(address, into: UnsafeMutableRawBufferPointer(into))
  }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    kernel.seen.raw.append((number, Array(words)))
    return CallResult(first: 0)
  }
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: wholeUserRange,
        number: number, registers: registers, scratch: scratch, provider: &self)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

/// Runs `body` once per instruction set against a fresh kernel.
func onEveryISA(
  raw: [UInt64: UInt32] = [:], _ body: (inout LibTessera<KernelGate>, Seen) throws -> Void
) rethrows {
  for isa in [CallISA.aarch64, .x64, .rv64] {
    let seen = Seen()
    var kernel = Kernel(seen: seen)
    kernel.rawCounts = raw
    var tessera = LibTessera(gate: KernelGate(isa: isa, kernel: kernel))
    try body(&tessera, seen)
  }
}

/// Expects `body` to be refused with a LibTessera error.
func refused(
  _ body: () throws -> Void, sourceLocation: SourceLocation = #_sourceLocation
) {
  do {
    try body()
    Issue.record("the call was accepted", sourceLocation: sourceLocation)
  } catch is TesseraError {
  } catch {
    Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
  }
}
