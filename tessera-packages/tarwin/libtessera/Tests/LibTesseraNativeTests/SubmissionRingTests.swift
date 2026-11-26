import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import Testing

// LibTessera writes records to a port's submission ring; the kernel's own
// reader (`PortSubmissions`) takes them from the same memory and its own
// interpreter (`CorePortRingWork`) decodes them. What the tests supply is
// the object behind the interpreter, which records what the kernel understood.

/// What the kernel's interpreter handed to its backend.
final class RingSeen {
  var signals: [(object: UInt64, mask: UInt32, mode: SignalWaitMode, key: UInt64)] = []
  var timers: [(object: UInt64, first: UInt64, period: UInt64, slack: UInt64, wake: Bool,
    key: UInt64)] = []
  var writes: [(object: UInt64, message: ChannelMessageSubmission, key: UInt64)] = []
  var reads: [(object: UInt64, message: ChannelMessageSubmission, key: UInt64)] = []
  var channelCalls: [(object: UInt64, block: UInt64, deadline: UInt64, key: UInt64)] = []
  var calls: [PortCallSubmission] = []
  /// When false the backend has no room: the record stays in the ring.
  var room = true
}

struct RingKernelBackend: PortRingBackend, PortNotifications, ~Copyable {
  let seen: RingSeen

  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    seen.signals.append((object, mask, mode, key))
    return SignalRingArmResult(status: .armed, wake: 0)
  }
  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64, wake: Bool,
    key: UInt64, table: inout HandleTable, at now: UInt64, port: UInt64,
    queue: inout CompletionPort
  ) -> TimerArmResult {
    seen.timers.append((object, first, period, slack, wake, key))
    return .armed
  }
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    seen.writes.append((object, message, key))
    return .success(result0: message.byteCount, result1: message.handleCount)
  }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    seen.reads.append((object, message, key))
    return .success(result0: 5, result1: 0)
  }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    seen.channelCalls.append((object, parameterBlock, deadline, key))
    return .submitted
  }
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    guard seen.room else { return RingCallOutcome(kind: 3, outcome: .capacity) }
    seen.calls.append(call)
    return RingCallOutcome(kind: 3, outcome: .success(result0: call.operand3, result1: 0))
  }
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

/// One ring-backed port: its memory, the kernel's reader and interpreter on
/// it, and the port's completion queue.
struct RingPort: ~Copyable {
  let seen = RingSeen()
  let memory: UnsafeMutableRawBufferPointer
  let words: UnsafeBufferPointer<Atomic<UInt32>>
  let slab: UnsafeMutableBufferPointer<PortSlot>
  let cells: UnsafeMutableBufferPointer<HandleCell>
  var reader: PortSubmissions
  var work: CorePortRingWork<RingKernelBackend>
  var queue: CompletionPort
  var table: HandleTable

  init(entries: UInt32 = 64) {
    memory = .allocate(byteCount: 4096 + 2 * Int(entries) * 64, alignment: 4096)
    words = RingMapping(initializing: memory, count: entries, stride: 64)!.storage
    slab = .allocate(capacity: 256)
    slab.initialize(repeating: PortSlot())
    cells = .allocate(capacity: 1)
    reader = PortSubmissions(fresh: words)!
    work = CorePortRingWork(backend: RingKernelBackend(seen: seen))
    queue = CompletionPort(storage: slab)!
    table = HandleTable(storage: cells, salt: 1)!
  }

  deinit {
    slab.deinitialize()
    slab.deallocate()
    cells.deallocate()
    memory.deallocate()
  }

  /// What `Port.enter` does with the submission ring: up to `budget`
  /// records go through the interpreter.
  mutating func enter(budget: UInt32 = 64) -> SubmissionBatch {
    reader.drain(budget: budget) { record in
      work.capture(process: 1, port: 7, record: record, table: &table, at: 0, queue: &queue)
    }
  }

  /// The next completion the port holds.
  mutating func completion() -> PortPacket? { queue.take() }
}

private func refused(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch { return (error as? TesseraError)?.code ?? ErrorCode(rawValue: .max) }
}

private func taken(_ packet: PortPacket?) throws -> PortPacket {
  guard let packet else { throw NoRing() }
  return packet
}

private struct NoRing: Error {}

private func attach(_ words: UnsafeBufferPointer<Atomic<UInt32>>) throws -> SubmissionRing {
  guard let ring = SubmissionRing(fresh: words) else { throw NoRing() }
  return ring
}

@Test func aSignalWaitWrittenToTheRingIsArmedByTheKernel() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  // The kernel has not looked at the new ring yet, so it has not asked to be told.
  let early = try ring.objectWaitAsync(Handle(raw: 9), signals: .readable, options: .once, key: 41)
  #expect(!early)
  try ring.objectWaitAsync(
    Handle(raw: 10), signals: Signals.readable.union(.peerClosed), options: .repeat, key: 42)
  try ring.objectWaitAsync(Handle(raw: 11), signals: .writable, options: .edge, key: 43)
  do {
    let batch = port.enter()
    #expect(batch.count == 3)
  }
  let seen = port.seen.signals
  #expect(seen.map(\.object) == [9, 10, 11])
  #expect(seen.map(\.key) == [41, 42, 43])
  #expect(seen.map(\.mode) == [.once, .repeating, .edge])
  #expect(seen[0].mask == Signals.readable.rawValue)
  #expect(seen[1].mask == Signals.readable.union(.peerClosed).rawValue)
  do {
    let none = port.completion()
    #expect(none == nil)
  }

  // The kernel's reader found the ring empty and declared itself idle: a
  // record written now says the port has to be entered for it to be taken.
  let asked = try ring.objectWaitAsync(Handle(raw: 9), signals: .readable, options: .once, key: 44)
  #expect(asked)
  do {
    let batch = port.enter()
    #expect(batch.count == 1)
  }

  // An empty mask or no object never reaches the ring.
  #expect(
    refused {
      try ring.objectWaitAsync(Handle(raw: 9), signals: [], options: .once, key: 1)
    } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
}

@Test func timersWrittenToTheRingCarryEveryOperand() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  try ring.timerSet(Handle(raw: 5), deadline: 1_000, slack: 20, key: 1)
  try ring.timerSet(Handle(raw: 5), deadline: 2_000, options: .wake, key: 2)
  try ring.timerSetPeriodic(Handle(raw: 6), first: 3_000, period: 500, slack: 7, key: 3)
  do {
    let batch = port.enter()
    #expect(batch.count == 3)
  }
  let seen = port.seen.timers
  #expect(seen.count == 3)
  #expect(seen[0].first == 1_000 && seen[0].slack == 20 && seen[0].period == 0 && !seen[0].wake)
  #expect(seen[1].first == 2_000 && seen[1].wake && seen[1].key == 2)
  #expect(seen[2].object == 6 && seen[2].first == 3_000 && seen[2].period == 500)
  #expect(seen[2].slack == 7 && seen[2].key == 3)
  #expect(
    refused {
      try ring.timerSetPeriodic(Handle(raw: 6), first: 1, period: 0, key: 4)
    } == .invalidArgument)
}

@Test func channelMessagesWrittenToTheRingCompleteAsIo() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 48, alignment: 8)
  let into = UnsafeMutableRawBufferPointer.allocate(byteCount: 96, alignment: 8)
  let handles = UnsafeMutableBufferPointer<Handle>.allocate(capacity: 2)
  handles.initialize(repeating: Handle(raw: 77))
  defer {
    out.deallocate()
    into.deallocate()
    handles.deallocate()
  }
  try ring.channelWrite(
    Handle(raw: 3), bytes: UnsafeRawBufferPointer(out), handles: UnsafeBufferPointer(handles),
    key: 10)
  try ring.channelRead(Handle(raw: 4), bytes: into, key: 11)
  do {
    let batch = port.enter()
    #expect(batch.count == 2)
  }

  let write = try #require(port.seen.writes.first)
  #expect(write.object == 3 && write.key == 10)
  #expect(write.message.bytesAddress == UInt64(UInt(bitPattern: out.baseAddress)))
  #expect(write.message.byteCount == 48)
  #expect(write.message.handlesAddress == UInt64(UInt(bitPattern: handles.baseAddress)))
  #expect(write.message.handleCount == 2)
  let read = try #require(port.seen.reads.first)
  #expect(read.object == 4 && read.key == 11)
  #expect(read.message.bytesAddress == UInt64(UInt(bitPattern: into.baseAddress)))
  #expect(read.message.byteCount == 96 && read.message.handleCount == 0)

  // Both completed in the ring's port, in submission order, with the counts.
  let first = try taken(port.completion())
  #expect(first.key == 10 && first.error == 0 && first.result0 == 48 && first.result1 == 2)
  let second = try taken(port.completion())
  #expect(second.key == 11 && second.error == 0 && second.result0 == 5)
  #expect(first.kind == second.kind)
}

@Test func aChannelCallWrittenToTheRingNamesItsParameterBlock() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let ids = TransactionIds()
  let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 40, alignment: 8)
  let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
  let block = UnsafeMutablePointer<ChannelCallBlock>.allocate(capacity: 1)
  request.initializeMemory(as: UInt8.self, repeating: 0)
  defer {
    request.deallocate()
    response.deallocate()
    block.deallocate()
  }
  block.initialize(to: ChannelCallBlock(request: request, response: response))
  let first = try ring.channelCall(
    Handle(raw: 8), block: block, deadline: 9_000, key: 21, transactions: ids)
  #expect(request.load(as: UInt64.self) == first.transaction)
  do {
    let batch = port.enter()
    #expect(batch.count == 1)
  }
  let seen = try #require(port.seen.channelCalls.first)
  #expect(seen.object == 8 && seen.deadline == 9_000 && seen.key == 21)
  #expect(seen.block == UInt64(UInt(bitPattern: block)))
  // The kernel reads the block as eight words and accepts its dimensions.
  let parameters = try #require(
    block.withMemoryRebound(to: UInt64.self, capacity: 8) {
      ChannelCallParameters(words: UnsafeBufferPointer(start: $0, count: 8))
    })
  #expect(parameters.requestAddress == UInt64(UInt(bitPattern: request.baseAddress)))
  #expect(parameters.requestByteCount == 40 && parameters.requestHandleCount == 0)
  #expect(parameters.responseAddress == UInt64(UInt(bitPattern: response.baseAddress)))
  #expect(parameters.responseByteCapacity == 128)
  // No completion yet: the reply owns it.
  do {
    let none = port.completion()
    #expect(none == nil)
  }

  // Each call takes a new transaction identifier.
  let second = try ring.channelCall(
    Handle(raw: 8), block: block, deadline: 9_000, key: 22, transactions: ids)
  #expect(second.transaction != first.transaction)

  // A request too short for the message header is refused before the ring.
  let short = UnsafeMutableRawBufferPointer(rebasing: request[..<8])
  block.pointee = ChannelCallBlock(request: short, response: response)
  #expect(
    refused {
      _ = try ring.channelCall(
        Handle(raw: 8), block: block, deadline: 0, key: 23, transactions: ids)
    } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 1)
  }
}

@Test func fileAndEndpointCallsReachTheirBackendWithoutPortAndKey() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let buffers = UnsafeMutableBufferPointer<Buffer>.allocate(capacity: 3)
  buffers.initialize(repeating: Buffer(address: 0x1000, length: 512))
  let messages = UnsafeMutableBufferPointer<Datagram>.allocate(capacity: 4)
  let peer = UnsafeMutablePointer<NetAddress>.allocate(capacity: 1)
  let tail = UnsafeMutablePointer<UInt64>.allocate(capacity: 2)
  defer {
    buffers.deallocate()
    messages.deallocate()
    peer.deallocate()
    tail.deallocate()
  }
  let list = UInt64(UInt(bitPattern: buffers.baseAddress))
  let batch = UInt64(UInt(bitPattern: messages.baseAddress))

  try ring.fileReadAt(Handle(raw: 30), offset: 4096, buffers: UnsafeBufferPointer(buffers), key: 1)
  try ring.fileWriteAt(Handle(raw: 30), offset: 8192, buffers: UnsafeBufferPointer(buffers), key: 2)
  try ring.fileSync(Handle(raw: 30), options: .all, key: 3)
  try ring.endpointSend(Handle(raw: 31), buffers: UnsafeBufferPointer(buffers), key: 4)
  try ring.endpointReceive(Handle(raw: 31), buffers: UnsafeBufferPointer(buffers), key: 5)
  try ring.endpointAccept(Handle(raw: 32), peer: peer, key: 6)
  try ring.endpointSendMany(Handle(raw: 33), messages: messages, key: 7)
  try ring.endpointReceiveMany(Handle(raw: 33), messages: messages, key: 8)
  // Seven operands: four in the record, the rest in a block.
  try ring.submit(
    call: TarwinCall.fileReadMemory, key: 9, 30, 0, 40, 4096, tail: UnsafePointer(tail))
  do {
    let batch = port.enter()
    #expect(batch.count == 9)
  }

  let calls = port.seen.calls
  #expect(
    calls.map(\.call) == [
      TarwinCall.fileRead, TarwinCall.fileWrite, TarwinCall.fileSync, TarwinCall.endpointSend,
      TarwinCall.endpointReceive, TarwinCall.endpointAccept, TarwinCall.endpointSendMany,
      TarwinCall.endpointReceiveMany, TarwinCall.fileReadMemory,
    ])
  #expect(calls.map(\.key) == Array(1...9))
  func operands(_ c: PortCallSubmission) -> [UInt64] {
    [c.operand0, c.operand1, c.operand2, c.operand3, c.operand4]
  }
  #expect(operands(calls[0]) == [30, 4096, list, 3, 0])
  #expect(operands(calls[1]) == [30, 8192, list, 3, 0])
  #expect(operands(calls[2]) == [30, UInt64(SyncOptions.all.rawValue), 0, 0, 0])
  #expect(operands(calls[3]) == [31, list, 3, 0, 0])
  #expect(operands(calls[4]) == [31, list, 3, 0, 0])
  #expect(operands(calls[5]) == [32, UInt64(UInt(bitPattern: peer)), 0, 0, 0])
  #expect(operands(calls[6]) == [33, batch, 4, 0, 0])
  #expect(operands(calls[7]) == [33, batch, 4, 0, 0])
  #expect(operands(calls[8]) == [30, 0, 40, 4096, UInt64(UInt(bitPattern: tail))])

  // Every one completed in the ring's port under its own key.
  for key in 1...9 {
    let packet = port.completion()
    #expect(packet?.key == UInt64(key))
  }
  do {
    let none = port.completion()
    #expect(none == nil)
  }

  // An empty buffer list, and a number that is no call, never reach the ring.
  let none = UnsafeBufferPointer<Buffer>(start: nil, count: 0)
  #expect(
    refused { try ring.fileReadAt(Handle(raw: 30), offset: 0, buffers: none, key: 1) }
      == .invalidArgument)
  #expect(refused { try ring.submit(call: 0, key: 1) } == .invalidArgument)
  #expect(refused { try ring.submit(call: 1 << 24, key: 1) } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
}

// Decision LT-024: a timed datagram goes through the ring with its flag, and
// one that names no time, or is corked, never reaches it.
@Test func aTimedDatagramWrittenToTheRingCarriesItsFlag() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let time = UnsafeMutablePointer<TransmitTime>.allocate(capacity: 1)
  let timed = UnsafeMutableBufferPointer<Buffer>.allocate(capacity: 2)
  let plain = UnsafeMutableBufferPointer<Buffer>.allocate(capacity: 1)
  let messages = UnsafeMutableBufferPointer<Datagram>.allocate(capacity: 2)
  defer {
    time.deallocate()
    timed.deallocate()
    plain.deallocate()
    messages.deallocate()
  }
  time.initialize(to: TransmitTime(monotonicNanoseconds: 5_000))
  timed.initializeElement(at: 0, to: TransmitTime.buffer(time))
  timed.initializeElement(at: 1, to: Buffer(address: 0x1000, length: 512))
  plain.initializeElement(at: 0, to: Buffer(address: 0x1000, length: 512))
  let destination = NetAddress(ipv4: (10, 0, 0, 7), port: 4433)
  messages.initializeElement(
    at: 0, to: Datagram(buffers: UnsafeBufferPointer(timed), address: destination))
  messages.initializeElement(
    at: 1, to: Datagram(buffers: UnsafeBufferPointer(timed), address: destination))

  try ring.endpointSend(
    Handle(raw: 31), buffers: UnsafeBufferPointer(timed), flags: [.transmitTime], key: 1)
  try ring.endpointSendMany(Handle(raw: 31), messages: messages, flags: [.transmitTime], key: 2)
  #expect(
    refused {
      try ring.endpointSend(
        Handle(raw: 31), buffers: UnsafeBufferPointer(plain), flags: [.transmitTime], key: 3)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.endpointSend(
        Handle(raw: 31), buffers: UnsafeBufferPointer(timed), flags: [.transmitTime, .more],
        key: 4)
    } == .invalidArgument)
  messages[1] = Datagram(buffers: UnsafeBufferPointer(plain), address: destination)
  #expect(
    refused {
      try ring.endpointSendMany(Handle(raw: 31), messages: messages, flags: [.transmitTime], key: 5)
    } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 2)
  }
  let calls = port.seen.calls
  #expect(calls.map(\.key) == [1, 2])
  #expect(calls.allSatisfy { SendFlags(rawValue: UInt32($0.operand3)) == [.transmitTime] })
}

@Test func aFullRingAsksForAnEntryAndTakesMoreAfterIt() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  var written: UInt64 = 0
  var full = false
  while !full, written < 1_000_000 {
    do throws(TesseraError) {
      try ring.fileSync(Handle(raw: 30), options: .data, key: written)
      written += 1
    } catch {
      #expect(error.code == .shouldWait)
      full = true
    }
  }
  #expect(full && written > 0)
  // The kernel takes them in the order written; one turn makes room again.
  let batch = port.enter()
  #expect(batch.count > 0)
  try ring.fileSync(Handle(raw: 30), options: .data, key: written)
  written += 1
  for _ in 0..<written where UInt64(port.seen.calls.count) < written {
    while port.completion() != nil {}
    _ = port.enter()
  }
  #expect(port.seen.calls.map(\.key) == Array(0..<written))
}

@Test func aRecordTheBackendHasNoRoomForStaysInTheRing() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  try ring.fileSync(Handle(raw: 30), options: .data, key: 1)
  try ring.fileSync(Handle(raw: 30), options: .data, key: 2)
  port.seen.room = false
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
  #expect(port.seen.calls.isEmpty)
  port.seen.room = true
  do {
    let batch = port.enter()
    #expect(batch.count == 2)
  }
  #expect(port.seen.calls.map(\.key) == [1, 2])
}

@Test func theRingIsRefusedOnMemoryThatIsNoRing() {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
  defer { memory.deallocate() }
  let words = memory.bindMemory(to: Atomic<UInt32>.self)
  for i in words.indices { words.initializeElement(at: i, to: Atomic(0)) }
  #expect(throws: NoRing.self) { _ = try attach(UnsafeBufferPointer(words)) }
}

@Test func flushingAPortEntersItWithoutSleeping() throws {
  // Nothing ready: the kernel answers `timeout`, which is not a failure of a flush.
  try onEveryISA(raw: [TarwinCall.portEnter: 2]) { tessera, seen in
    seen.rawResult = CallResult(status: UInt64(ErrorCode.timeout.rawValue))
    try tessera.portFlush(Handle(raw: 12))
    #expect(seen.raw.last?.number == TarwinCall.portEnter)
    #expect(seen.raw.last?.words == [12, Deadline.poll])
    // Any other refusal is the caller's to see.
    seen.rawResult = CallResult(status: UInt64(ErrorCode.invalidHandle.rawValue))
    #expect(refused { try tessera.portFlush(Handle(raw: 12)) } == .invalidHandle)
  }
}
