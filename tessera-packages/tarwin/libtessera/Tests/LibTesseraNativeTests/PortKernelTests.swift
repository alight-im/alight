import Foundation
import LibTesseraNative
import LibTesseraPortRings
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import Testing

// Section 31 row "Ports and completions" against the kernel's own port pool
// (`TarwinIPCKernel`): the port objects, their queues, their rings in a
// Memory object and their sleepers are the kernel's, reached through the
// entry dispatcher and the port providers. The test supplies the machine
// (`ObjectKernel`), the Memory object's owner, and the owner of the one
// asynchronous call the ring tests submit.

/// The asynchronous call the ring tests submit: its owner finishes it at
/// once with the sum of its first two operands. Every other operation is
/// refused the way a kernel that does not carry it refuses.
struct SumBackend: PortRingBackend, PortNotifications {
  static let call = TarwinCall.fileSync
  static let kind = CompletionKind.io
  let machine: ObjectKernel.Machine
  var notifications: KernelPortNotifications<ObjectKernel.Machine>

  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult { SignalRingArmResult(status: .invalidHandle, wake: 0) }
  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64, wake: Bool,
    key: UInt64, table: inout HandleTable, at now: UInt64, port: UInt64,
    queue: inout CompletionPort
  ) -> TimerArmResult {
    // A timer written to the ring is armed in the kernel's timer pool.
    KernelRingTimers(timers: UnsafePointer(machine.kernel.timers), machine: machine).setTimer(
      process: process, object: object, first: first, period: period, slack: slack, wake: wake,
      key: key, table: table, at: now, port: port, queue: &queue)
  }
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(ErrorCode.invalidHandle.rawValue) }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(ErrorCode.invalidHandle.rawValue) }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome { .failure(ErrorCode.invalidHandle.rawValue) }
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    guard call.call == Self.call else { return .unsupported(call.call) }
    return RingCallOutcome(
      kind: Self.kind.rawValue, outcome: .success(result0: call.operand0 &+ call.operand1))
  }
  mutating func portEvent(_ event: PortQueueEvent) { notifications.portEvent(event) }
  mutating func wakeOne(port: UInt64) { notifications.wakeOne(port: port) }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    notifications.scheduleCancel(port: port, source: source, operation: operation)
  }
}

extension ObjectKernel.Machine: PortCallMachine {
  func pinPortRing(memory: UnsafePointer<ObjectHeader>, offset: UInt64, length: UInt64)
    -> PortRingPin
  {
    kernel.pinRing(memory: memory.pointee.koid, offset: offset, length: length)
  }
  func unpinPortRing(_ pin: UInt64) { kernel.unpinRing(pin) }
  func ringBackend(_ notifications: KernelPortNotifications<ObjectKernel.Machine>) -> SumBackend {
    SumBackend(machine: self, notifications: notifications)
  }
  // Ring traffic needs nothing from this machine. The one kind of operation
  // that stays pending behind a port here is a timer's arming.
  func portEvent(_ event: PortQueueEvent) {}
  func cancelOperation(port: UInt64, source: UInt64, operation: PortOperation) {
    kernel.timers.pointee.cancelled(operation)
  }
  func disarmOperation(port: UInt64, source: UInt64, operation: PortOperation) {}
}

/// `Port.wait` writes completions into the caller's memory, which is the
/// test's own.
struct PortOutput: PortWaitUserOutput {
  var userRange: Range<UInt64> { 4096..<(1 << 47) }
  mutating func withWritableCompletions(
    _ bytes: Range<UInt64>, _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult? {
    body(
      UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(bytes.lowerBound)), count: bytes.count))
  }
}

/// The trap of one thread: the entry dispatcher in front of the port
/// providers over the kernel's port context, and the handle, event and
/// object-wait providers over its call context.
/// The four timer calls go
/// to the timer provider over the kernel's timer context (`TimerGate`).
struct PortGate: NativeGate {
  typealias Machine = ObjectKernel.Machine
  typealias Context = KernelCallContext<Machine>
  let kernel: ObjectKernel
  let thread: Int
  let isa: CallISA
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    // A port's sleepers queue in the object wait table.
    let sleepsOnAnObject =
      number == TarwinCall.objectWait || number == TarwinCall.portWait
      || number == TarwinCall.portEnter
    let context = Context(
      space: UnsafePointer(kernel.space), process: kernel.process,
      machine: Machine(kernel: kernel, threadSlot: thread, objectWait: sleepsOnAnObject))
    let ports = KernelPortContext(calls: context, ports: UnsafePointer(kernel.ports))
    if TimerGate.carries(number) { return timerCall(context, number, registers) }
    var provider = CallProviderRouter(
      first: PortCalls(context: ports),
      second: CallProviderRouter(
        first: PortWaitCalls(space: ports, memory: PortOutput(), scheduler: ports.waiter()),
        second: CallProviderRouter(
          first: PortEnterCalls(context: ports),
          second: CallProviderRouter(
            first: HandleCalls(context: context),
            second: CallProviderRouter(
              first: EventCalls(context: context), second: ObjectWaitCalls(context: context))))))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: context.machine.userRange, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

extension ObjectKernel {
  func ports(thread: Int, isa: CallISA = .aarch64) -> LibTessera<PortGate> {
    LibTessera(gate: PortGate(kernel: self, thread: thread, isa: isa))
  }

  /// Carries out what closed ports left pending, as the timer tick does.
  func settlePorts() {
    let context = KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(kernel: self, threadSlot: 0, objectWait: false))
    KernelPortContext(calls: context, ports: UnsafePointer(ports)).settle()
  }
}

/// The process's side of one ring-backed port: the mapping of its Memory
/// object, the one reader of its completion ring that every thread shares,
/// and the one writer of its submission ring.
final class ProcessRings: NativePortRingDirectory, @unchecked Sendable {
  static let entries: UInt32 = 64
  static var length: UInt64 { PortRingCreate.requiredLength(count: entries, stride: 64)! }
  private let lock = NSLock()
  private let port: Handle
  private let koid: UInt64
  private var reader: NativePortRing
  private var writer: SubmissionRing
  private(set) var producerSignals = 0

  /// Attaches to the rings the kernel has just laid out in `pages`.
  init?(port: Handle, koid: UInt64, pages: UnsafeMutableRawBufferPointer) {
    let words = UnsafeBufferPointer(
      UnsafeMutableRawBufferPointer(rebasing: pages[..<Int(Self.length)]).bindMemory(
        to: Atomic<UInt32>.self))
    guard let reader = NativePortRing(koid: koid, fresh: words),
      let writer = SubmissionRing(fresh: words)
    else { return nil }
    self.port = port
    self.koid = koid
    self.reader = reader
    self.writer = writer
  }

  func withReader(named: UInt64, _ body: (UInt64, inout NativePortRing, () -> Void) -> CallResult?)
    -> CallResult?
  {
    guard named == port.raw else {
      return CallResult(status: UInt64(ErrorCode.invalidHandle.rawValue) | 1 << 32)
    }
    lock.lock()
    defer { lock.unlock() }
    return body(koid, &reader, { self.producerSignals += 1 })
  }

  func submit<R>(_ body: (inout SubmissionRing) throws -> R) rethrows -> R {
    lock.lock()
    defer { lock.unlock() }
    return try body(&writer)
  }
}

private var everyISA: [CallISA] { [.aarch64, .x64, .rv64] }

private func take(
  _ tessera: inout LibTessera<PortGate>, _ port: Handle, max: Int = 8, deadline: UInt64
) throws -> [Completion] {
  var out = [Completion](repeating: Completion(), count: max)
  let count = try out.withUnsafeMutableBufferPointer {
    try tessera.portWait(port, out: $0, deadline: deadline)
  }
  return Array(out[..<count])
}

private func take(
  _ tessera: inout LibTessera<PortGate>, _ port: Handle, rings: inout ProcessRings, max: Int = 8,
  deadline: UInt64
) throws -> [Completion] {
  var out = [Completion](repeating: Completion(), count: max)
  let count = try out.withUnsafeMutableBufferPointer {
    try tessera.portWait(port, out: $0, deadline: deadline, rings: &rings)
  }
  return Array(out[..<count])
}

/// A ring-backed port over a new Memory object, and the process's rings.
private func ringPort(_ kernel: ObjectKernel, _ tessera: inout LibTessera<PortGate>) throws
  -> (port: Handle, memory: Handle, rings: ProcessRings)
{
  let memory = kernel.memory(bytes: Int(ProcessRings.length))
  let port = try tessera.portCreate(
    ring: PortRingDescriptor(
      memory: memory.handle, offset: 0, length: ProcessRings.length,
      entryCount: ProcessRings.entries))
  let koid = try tessera.handleInfo(port).objectId
  return (port, memory.handle, try #require(ProcessRings(port: port, koid: koid, pages: memory.pages)))
}

/// Section 16.2: what is posted to a port is what a wait returns, whole and
/// in order, stamped by the kernel as a user completion; an empty port
/// answers a poll with nothing and a deadline with a timeout.
@Test func postedPacketsComeBackInOrderAsUserCompletions() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.ports(thread: 0, isa: isa)
    let port = try tessera.portCreate(options: .none)
    #expect(try tessera.handleInfo(port).type == .port)
    #expect(try take(&tessera, port, deadline: Deadline.poll).isEmpty)

    #expect(
      refusal { _ = try tessera.objectWait(port, signals: .readable, deadline: Deadline.poll) }
        == .timeout)
    for index in UInt64(1)...3 {
      // A sender cannot choose the kind of what it posts.
      var packet = Completion(key: index, result0: index * 10, result1: index * 100, aux: ~index)
      packet.words.3 = UInt64(CompletionKind.timer.rawValue).littleEndian
      try tessera.portPost(port, packet: packet)
    }
    // Section 9.6: a port is readable while it holds a completion.
    #expect(try tessera.objectWait(port, signals: .readable, deadline: Deadline.never).contains(.readable))

    let two = try take(&tessera, port, max: 2, deadline: Deadline.never)
    let last = try take(&tessera, port, deadline: Deadline.never)
    let all = two + last
    #expect(two.count == 2)
    #expect(all.map(\.key) == [1, 2, 3])
    #expect(all.map(\.result0) == [10, 20, 30])
    #expect(all.map(\.result1) == [100, 200, 300])
    #expect(all.map(\.aux) == [~1, ~2, ~3])
    #expect(all.allSatisfy { $0.kind == .user && $0.error == nil })
    #expect(all.allSatisfy { $0.timestamp != 0 })
    #expect(all[0].timestamp <= all[1].timestamp && all[1].timestamp <= all[2].timestamp)

    #expect(try take(&tessera, port, deadline: Deadline.poll).isEmpty)
    let soon = UInt64(DispatchTime.now().uptimeNanoseconds) + 2_000_000
    #expect(refusal { _ = try take(&tessera, port, deadline: soon) } == .timeout)
  }
}

/// A full queue refuses a post, and takes one again once a wait made room.
@Test func aFullPortRefusesAPostUntilAWaitMakesRoom() throws {
  let kernel = ObjectKernel(portCapacity: 4)
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  var accepted: UInt64 = 0
  var refused: ErrorCode? = nil
  while refused == nil, accepted < 1000 {
    refused = refusal { try tessera.portPost(port, packet: Completion(key: accepted)) }
    if refused == nil { accepted += 1 }
  }
  #expect(accepted > 0)
  #expect(refused == .shouldWait)
  #expect(try take(&tessera, port, max: 1, deadline: Deadline.poll).map(\.key) == [0])
  try tessera.portPost(port, packet: Completion(key: 100))
  let rest = try take(&tessera, port, max: Int(accepted) + 1, deadline: Deadline.poll)
  #expect(rest.map(\.key) == Array(1..<accepted) + [100])
}

/// A thread in `Port.wait` sleeps in the kernel until a completion is
/// posted; each completion wakes one sleeper. Each sleeper asks for one
/// completion: a woken thread that had room for both could take the second
/// before the thread woken for it runs, which would then sleep again.
@Test func aSleepingWaitReturnsWhatIsPosted() throws {
  let kernel = ObjectKernel()
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  let sleepers = (1...2).map { slot in
    Running { () -> [UInt64] in
      var mine = kernel.ports(thread: slot)
      return (try? take(&mine, port, max: 1, deadline: Deadline.never).map(\.key)) ?? []
    }
  }
  eventually { kernel.isBlocked(1) && kernel.isBlocked(2) }
  try tessera.portPost(port, packet: Completion(key: 41))
  eventually { kernel.isBlocked(1) != kernel.isBlocked(2) }
  try tessera.portPost(port, packet: Completion(key: 42))
  let got = sleepers.compactMap { $0.result() }
  #expect(got.flatMap { $0 }.sorted() == [41, 42])
  #expect(got.allSatisfy { $0.count == 1 })
}

/// Section 9.1: closing the name a thread waits through ends its wait with
/// `Cancelled`; rights on the name gate each call.
@Test func aPortNameCarriesItsRightsAndItsSleepers() throws {
  let kernel = ObjectKernel()
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  let waiting = try tessera.handleDuplicate(port, rights: .same)
  let sleeper = Running { () -> ErrorCode? in
    var mine = kernel.ports(thread: 1)
    return refusal { _ = try take(&mine, waiting, deadline: Deadline.never) }
  }
  eventually { kernel.isBlocked(1) }
  try tessera.handleClose(waiting)
  #expect(sleeper.result() == .some(.cancelled))

  // An event is not a port, and a dead name is no name.
  let event = try tessera.eventCreate()
  #expect(refusal { try tessera.portPost(event, packet: Completion(key: 1)) } == .wrongType)
  #expect(refusal { _ = try take(&tessera, event, deadline: Deadline.poll) } == .wrongType)
  #expect(refusal { try tessera.portPost(waiting, packet: Completion(key: 1)) } == .invalidHandle)

  // A name without Write cannot post; one without Wait cannot dequeue.
  let waitOnly = try tessera.handleDuplicate(port, rights: [.wait])
  let writeOnly = try tessera.handleDuplicate(port, rights: [.write])
  #expect(refusal { try tessera.portPost(waitOnly, packet: Completion(key: 1)) } == .accessDenied)
  #expect(refusal { _ = try take(&tessera, writeOnly, deadline: Deadline.poll) } == .accessDenied)
  try tessera.portPost(writeOnly, packet: Completion(key: 7))
  #expect(try take(&tessera, waitOnly, deadline: Deadline.never).map(\.key) == [7])

  // Nothing is pending under this key.
  #expect(try tessera.portCancel(port, key: 7) == 0)
}

/// Section 10.5 rules 1 to 3: operations written to the submission ring are
/// carried out when a thread enters the port, and their completions are
/// read from the completion ring without entering the kernel.
@Test func operationsWrittenToTheRingCompleteInTheRing() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    var tessera = kernel.ports(thread: 0, isa: isa)
    var (port, _, rings) = try ringPort(kernel, &tessera)
    #expect(kernel.ringPinCount == 1)

    // Nothing submitted, nothing completed.
    #expect(try take(&tessera, port, rings: &rings, deadline: Deadline.poll).isEmpty)

    try rings.submit { ring in
      try ring.submit(call: SumBackend.call, key: 70, 30, 12)
      // A call no owner in this kernel carries.
      try ring.submit(call: TarwinCall.endpointAccept, key: 71, 1, 2)
      try ring.submit(call: SumBackend.call, key: 72, 5, 6)
    }
    // One wait: the empty completion ring sends it into the kernel once,
    // where the three submissions are taken and completed.
    var entries = tessera.gate.entries
    let done = try take(&tessera, port, rings: &rings, deadline: Deadline.never)
    #expect(tessera.gate.entries == entries + 1)
    #expect(done.map(\.key) == [70, 71, 72])
    #expect(done[0].error == nil && done[0].result0 == 42 && done[0].kind == SumBackend.kind)
    #expect(done[1].error != nil)
    #expect(done[2].error == nil && done[2].result0 == 11)

    // A completion queued by anyone is in the ring before the post returns,
    // so the wait that takes it never enters the kernel.
    try tessera.portPost(port, packet: Completion(key: 99, result0: 9))
    entries = tessera.gate.entries
    let posted = try take(&tessera, port, rings: &rings, deadline: Deadline.never)
    #expect(tessera.gate.entries == entries)
    #expect(posted.map(\.key) == [99])
    #expect(posted[0].kind == .user && posted[0].result0 == 9)

    // A flush has the kernel take the submissions without sleeping; the
    // result is then read with no further entry.
    _ = try rings.submit { try $0.submit(call: SumBackend.call, key: 73, 1, 1) }
    try tessera.portFlush(port)
    entries = tessera.gate.entries
    #expect(try take(&tessera, port, rings: &rings, deadline: Deadline.poll).map(\.result0) == [2])
    #expect(tessera.gate.entries == entries)
  }
}

/// A wait on an empty ring sleeps in `Port.enter` and is woken by the
/// completion another thread causes; a plain port has no rings to enter.
@Test func aRingWaitSleepsUntilACompletionArrives() throws {
  let kernel = ObjectKernel()
  var tessera = kernel.ports(thread: 0)
  let (port, _, rings) = try ringPort(kernel, &tessera)
  let sleeper = Running { () -> [UInt64] in
    var mine = kernel.ports(thread: 1)
    var shared = rings
    return (try? take(&mine, port, rings: &shared, deadline: Deadline.never).map(\.key)) ?? []
  }
  eventually { kernel.isBlocked(1) }
  try tessera.portPost(port, packet: Completion(key: 5))
  #expect(sleeper.result() == [5])

  var shared = rings
  let soon = UInt64(DispatchTime.now().uptimeNanoseconds) + 2_000_000
  #expect(refusal { _ = try take(&tessera, port, rings: &shared, deadline: soon) } == .timeout)

  let plain = try tessera.portCreate()
  #expect(refusal { try tessera.portEnter(plain, deadline: Deadline.poll) } == .unsupported)
}

/// Section 10.5 rule 1: the rings are a range of a Memory object the caller
/// may read and write, and one range backs one port for as long as that
/// port exists.
@Test func aRingPortPinsItsMemoryForItsLifetime() throws {
  let kernel = ObjectKernel(handles: 64)
  var tessera = kernel.ports(thread: 0)
  func create(_ memory: Handle, offset: UInt64 = 0, length: UInt64 = ProcessRings.length)
    -> ErrorCode?
  {
    refusal {
      _ = try tessera.portCreate(
        ring: PortRingDescriptor(
          memory: memory, offset: offset, length: length, entryCount: ProcessRings.entries))
    }
  }
  let plain = try tessera.portCreate()
  let readOnly = kernel.memory(bytes: Int(ProcessRings.length), rights: [.read, .map])
  let memory = kernel.memory(bytes: Int(ProcessRings.length))
  let before = kernel.ports.pointee.portCount
  #expect(create(Handle(raw: 0xdead_0000)) == .invalidHandle)
  #expect(create(plain) == .wrongType)
  #expect(create(readOnly.handle) == .accessDenied)
  #expect(create(memory.handle, offset: 4096) != nil)
  #expect(create(memory.handle, length: ProcessRings.length - 64) == .invalidArgument)
  #expect(kernel.ringPinCount == 0)
  #expect(kernel.ports.pointee.portCount == before)

  var (port, backing, rings) = try ringPort(kernel, &tessera)
  #expect(create(backing) != nil)
  #expect(kernel.ringPinCount == 1)
  // Closing the Memory handle changes nothing for the port.
  try tessera.handleClose(backing)
  let other = kernel.memory(bytes: Int(ProcessRings.length))
  _ = try rings.submit { try $0.submit(call: SumBackend.call, key: 1, 2, 3) }
  #expect(try take(&tessera, port, rings: &rings, deadline: Deadline.never).map(\.result0) == [5])

  // The range is returned once the port is gone, and not before.
  try tessera.handleClose(port)
  #expect(refusal { try tessera.portEnter(port, deadline: Deadline.poll) } == .invalidHandle)
  kernel.settlePorts()
  #expect(kernel.ringPinCount == 0)
  #expect(create(other.handle) == nil)
  #expect(kernel.ringPinCount == 1)
}
