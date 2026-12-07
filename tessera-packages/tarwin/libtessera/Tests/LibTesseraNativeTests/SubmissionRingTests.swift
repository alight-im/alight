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

private func byteArray<T>(_ value: T) -> [UInt8] {
  var copy = value
  return withUnsafeBytes(of: &copy) { Array($0) }
}

private func ownedBytes(_ string: String) -> UnsafeMutableRawBufferPointer {
  let array = Array(string.utf8)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: array.count, alignment: 1)
  array.withUnsafeBytes { bytes.copyMemory(from: $0) }
  return bytes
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
  defer {
    buffers.deallocate()
    messages.deallocate()
    peer.deallocate()
  }
  let list = UInt64(UInt(bitPattern: buffers.baseAddress!))
  let batch = UInt64(UInt(bitPattern: messages.baseAddress!))
  let file = Handle(raw: 30)
  let memory = Handle(raw: 40)
  let cloneSource = Handle(raw: 41)

  try ring.fileOpen(
    Handle(raw: 29), mode: OpenMode.read.union(.write), key: 1)
  try ring.fileReadAt(file, offset: 4096, buffers: UnsafeBufferPointer(buffers), key: 2)
  try ring.fileWriteAt(file, offset: 8192, buffers: UnsafeBufferPointer(buffers), key: 3)
  try ring.fileReadMemory(file, offset: 4096, memory: memory, memoryOffset: 128, length: 512, key: 4)
  try ring.fileWriteMemory(file, offset: 8192, memory: memory, memoryOffset: 256, length: 768, key: 5)
  try ring.fileSync(file, options: .all, key: 6)
  try ring.fileResize(file, size: 16_384, key: 7)
  try ring.fileAllocate(file, offset: 4096, length: 8192, options: .zeroRange, key: 8)
  try ring.fileClone(file, source: cloneSource, key: 9)
  try ring.fileLock(file, offset: 4096, length: 512, mode: .exclusive, key: 10)
  try ring.endpointSend(Handle(raw: 31), buffers: UnsafeBufferPointer(buffers), key: 11)
  try ring.endpointReceive(Handle(raw: 31), buffers: UnsafeBufferPointer(buffers), key: 12)
  try ring.endpointAccept(Handle(raw: 32), peer: peer, key: 13)
  try ring.endpointSendMany(Handle(raw: 33), messages: messages, key: 14)
  try ring.endpointReceiveMany(Handle(raw: 33), messages: messages, key: 15)
  do {
    let batch = port.enter()
    #expect(batch.count == 15)
  }

  let calls = port.seen.calls
  #expect(
    calls.map(\.call) == [
      TarwinCall.fileOpen, TarwinCall.fileRead, TarwinCall.fileWrite,
      TarwinCall.fileReadMemory, TarwinCall.fileWriteMemory, TarwinCall.fileSync,
      TarwinCall.fileResize, TarwinCall.fileAllocate, TarwinCall.fileClone,
      TarwinCall.fileLock, TarwinCall.endpointSend, TarwinCall.endpointReceive,
      TarwinCall.endpointAccept, TarwinCall.endpointSendMany,
      TarwinCall.endpointReceiveMany,
    ])
  #expect(calls.map(\.key) == Array(1...15))
  func operands(_ c: PortCallSubmission) -> [UInt64] {
    [c.operand0, c.operand1, c.operand2, c.operand3, c.operand4]
  }
  #expect(operands(calls[0]) == [29, UInt64(OpenMode.read.union(.write).rawValue), 0, 0, 0])
  #expect(operands(calls[1]) == [30, 4096, list, 3, 0])
  #expect(operands(calls[2]) == [30, 8192, list, 3, 0])
  // The Memory forms fit their five operands in the record itself; no A.3
  // tail is written and no operand is dropped.
  #expect(operands(calls[3]) == [30, 4096, 40, 128, 512])
  #expect(operands(calls[4]) == [30, 8192, 40, 256, 768])
  #expect(operands(calls[5]) == [30, UInt64(SyncOptions.all.rawValue), 0, 0, 0])
  #expect(operands(calls[6]) == [30, 16_384, 0, 0, 0])
  #expect(operands(calls[7]) == [30, 4096, 8192, UInt64(AllocateOptions.zeroRange.rawValue), 0])
  #expect(operands(calls[8]) == [30, 41, 0, 0, 0])
  #expect(operands(calls[9]) == [30, 4096, 512, UInt64(LockMode.exclusive.rawValue), 0])
  #expect(operands(calls[10]) == [31, list, 3, 0, 0])
  #expect(operands(calls[11]) == [31, list, 3, 0, 0])
  #expect(operands(calls[12]) == [32, UInt64(UInt(bitPattern: peer)), 0, 0, 0])
  #expect(operands(calls[13]) == [33, batch, 4, 0, 0])
  #expect(operands(calls[14]) == [33, batch, 4, 0, 0])

  // Every one completed in the ring's port under its own key.
  for key in 1...15 {
    let packet = port.completion()
    #expect(packet?.key == UInt64(key))
  }
  do {
    let none = port.completion()
    #expect(none == nil)
  }

  // An empty buffer list, a file cloned onto itself, an impossible allocate
  // option and a number that is no call never reach the ring.
  let none = UnsafeBufferPointer<Buffer>(start: nil, count: 0)
  #expect(
    refused { try ring.fileReadAt(file, offset: 0, buffers: none, key: 1) }
      == .invalidArgument)
  #expect(refused { try ring.fileClone(file, source: file, key: 1) } == .invalidArgument)
  #expect(
    refused {
      try ring.fileAllocate(file, offset: 0, length: 1, options: .punchHole.union(.zeroRange), key: 1)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.fileAllocate(
        file, offset: 0, length: 1, options: AllocateOptions(rawValue: 1 << 2), key: 1)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.fileOpen(Handle(raw: 29), mode: OpenMode(rawValue: 1 << 6).union(.read), key: 1)
    } == .invalidArgument)
  #expect(refused { try ring.submit(call: 0, key: 1) } == .invalidArgument)
  #expect(refused { try ring.submit(call: 1 << 24, key: 1) } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
}

@Test func streamCallsReachTheirBackendWithCallerOwnedWireRecords() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let descriptor = UnsafeMutableRawBufferPointer.allocate(
    byteCount: StreamDescriptor.byteCount, alignment: 8)
  let packet = UnsafeMutableRawBufferPointer.allocate(byteCount: StreamPacket.byteCount, alignment: 8)
  let replacement = UnsafeMutableRawBufferPointer.allocate(
    byteCount: StreamDescriptor.byteCount, alignment: 8)
  let inputBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 12, alignment: 8)
  let outputBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
  let tail = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  defer {
    descriptor.deallocate()
    packet.deallocate()
    replacement.deallocate()
    inputBytes.deallocate()
    outputBytes.deallocate()
    tail.deallocate()
  }
  inputBytes.initializeMemory(as: UInt8.self, repeating: 0x5a)

  try ring.deviceList(.audioInput, out: outputBytes, key: 1)
  try ring.streamOpen(
    StreamDescriptor(deviceClass: .audioInput, deviceId: 0x51, bufferCount: 8, bufferSize: 0),
    storage: descriptor, key: 2)
  try ring.streamEnqueue(
    Handle(raw: 50), index: 3, packet: StreamPacket(timestamp: 99, length: 128, flags: [.discontinuity, .endOfStream], sequence: 77),
    storage: packet, key: 3)
  try ring.streamStart(Handle(raw: 50), key: 4)
  try ring.streamStop(Handle(raw: 50), key: 5)
  try ring.streamFlush(Handle(raw: 50), key: 6)
  try ring.streamReconfigure(
    Handle(raw: 50),
    descriptor: StreamDescriptor(deviceClass: .audioInput, deviceId: 0x51, bufferCount: 16, bufferSize: 1024),
    storage: replacement, key: 7)
  try ring.streamControl(
    Handle(raw: 50), request: 9, in: UnsafeRawBufferPointer(inputBytes), out: outputBytes,
    tail: tail, key: 8)
  do {
    let batch = port.enter()
    #expect(batch.count == 8)
  }

  let calls = port.seen.calls
  #expect(
    calls.map(\.call) == [
      TarwinCall.deviceList, TarwinCall.streamOpen, TarwinCall.streamEnqueue,
      TarwinCall.streamStart, TarwinCall.streamStop, TarwinCall.streamFlush,
      TarwinCall.streamReconfigure, TarwinCall.streamControl,
    ])
  #expect(calls.map(\.key) == Array(1...8))
  func operands(_ c: PortCallSubmission) -> [UInt64] {
    [c.operand0, c.operand1, c.operand2, c.operand3, c.operand4]
  }
  #expect(
    operands(calls[0])
      == [UInt64(DeviceClass.audioInput.rawValue), UInt64(UInt(bitPattern: outputBytes.baseAddress!)), 32, 0, 0])
  #expect(operands(calls[1]) == [UInt64(UInt(bitPattern: descriptor.baseAddress!)), 0, 0, 0, 0])
  #expect(operands(calls[2]) == [50, 3, UInt64(UInt(bitPattern: packet.baseAddress!)), 0, 0])
  #expect(operands(calls[3]) == [50, 0, 0, 0, 0])
  #expect(operands(calls[4]) == [50, 0, 0, 0, 0])
  #expect(operands(calls[5]) == [50, 0, 0, 0, 0])
  #expect(operands(calls[6]) == [50, UInt64(UInt(bitPattern: replacement.baseAddress!)), 0, 0, 0])
  #expect(
    operands(calls[7])
      == [50, 9, UInt64(UInt(bitPattern: inputBytes.baseAddress!)), 12, UInt64(UInt(bitPattern: tail.baseAddress!))])
  // The control tail carries only the operands that do not fit the record:
  // output address and byte count. It is written before the ring record.
  #expect(tail[0] == UInt64(UInt(bitPattern: outputBytes.baseAddress!)))
  #expect(tail[1] == 32)

  // The caller-owned records are canonical little-endian bytes rather than
  // Swift layout accidents.
  let descriptorBytes = Array(descriptor)
  #expect(descriptorBytes.count == StreamDescriptor.byteCount)
  #expect(Array(descriptorBytes[0..<4]) == byteArray(DeviceClass.audioInput.rawValue.littleEndian))
  #expect(Array(descriptorBytes[8..<16]) == byteArray(UInt64(0x51).littleEndian))
  #expect(Array(descriptorBytes[16..<20]) == byteArray(UInt32(8).littleEndian))
  #expect(Array(descriptorBytes[20..<24]) == byteArray(UInt32(0).littleEndian))
  #expect(descriptorBytes[24...].allSatisfy { $0 == 0 })
  let packetBytes = Array(packet)
  #expect(Array(packetBytes[0..<8]) == byteArray(UInt64(99).littleEndian))
  #expect(Array(packetBytes[8..<12]) == byteArray(UInt32(128).littleEndian))
  #expect(Array(packetBytes[12..<16]) == byteArray(UInt32(3).littleEndian))
  #expect(Array(packetBytes[16..<24]) == byteArray(UInt64(77).littleEndian))
  #expect(packetBytes[24...].allSatisfy { $0 == 0 })

  for key in 1...8 {
    let completion = port.completion()
    #expect(completion?.key == UInt64(key))
  }

  // Ring submission has exactly the system call's geometry validation:
  // impossible slot counts and unknown flags publish nothing, while the
  // zero size above proves computed-size negotiation is not confused with
  // an invalid zero-sized ring.
  for count: UInt32 in [1, 33] {
    let impossible = StreamDescriptor(
      deviceClass: .audioInput, deviceId: 0x51, bufferCount: count, bufferSize: 1024)
    #expect(
      refused { try ring.streamOpen(impossible, storage: descriptor, key: 20) }
        == .invalidArgument)
    #expect(
      refused {
        try ring.streamReconfigure(
          Handle(raw: 50), descriptor: impossible, storage: replacement, key: 21)
      } == .invalidArgument)
  }
  var unknownFlags = StreamDescriptor(
    deviceClass: .audioInput, deviceId: 0x51, bufferCount: 2, bufferSize: 1024)
  unknownFlags.flags = StreamFlags(rawValue: 1 << 4)
  #expect(
    refused { try ring.streamOpen(unknownFlags, storage: descriptor, key: 22) }
      == .invalidArgument)
  let oversize = StreamDescriptor(
    deviceClass: .audioInput, deviceId: 0x51, bufferCount: 2,
    bufferSize: StreamDescriptor.maximumBufferSize + 1)
  #expect(
    refused { try ring.streamOpen(oversize, storage: descriptor, key: 23) }
      == .outOfRange)
  #expect(
    refused {
      try ring.streamReconfigure(
        Handle(raw: 50), descriptor: oversize, storage: replacement, key: 24)
    } == .outOfRange)
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
}

@Test func namespaceCallsReachTheirBackendWithExactWideOperandTails() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let path = ownedBytes("photos/library")
  let name = ownedBytes("library")
  let renamed = ownedBytes("archive")
  let id = ownedBytes("group.im.alight.test")
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  let createTail = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  let renameTail = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 3)
  let attributes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: NodeAttributes.byteCount, alignment: 8)
  defer {
    path.deallocate()
    name.deallocate()
    renamed.deallocate()
    id.deallocate()
    output.deallocate()
    createTail.deallocate()
    renameTail.deallocate()
    attributes.deallocate()
  }
  let outputAddress = UInt64(UInt(bitPattern: output.baseAddress!))
  let rights = Rights.read.union(.write)

  let listed = try ring.nodeLookup(
    base: Handle(raw: 10), path: UnsafeRawBufferPointer(path), rights: rights, key: 1)
  #expect(!listed)
  try ring.nodeList(directory: Handle(raw: 11), cursor: 22, out: output, key: 2)
  try ring.nodeCreate(
    directory: Handle(raw: 11), name: UnsafeRawBufferPointer(name), kind: .directory,
    options: .exclusive, rights: rights, tail: createTail, key: 3)
  try ring.nodeDelete(
    directory: Handle(raw: 11), name: UnsafeRawBufferPointer(name), options: .recursive, key: 4)
  try ring.nodeRename(
    fromDirectory: Handle(raw: 11), fromName: UnsafeRawBufferPointer(name),
    toDirectory: Handle(raw: 12), toName: UnsafeRawBufferPointer(renamed), options: .replace,
    tail: renameTail, key: 5)
  try ring.nodeInfo(Handle(raw: 13), out: output, key: 6)
  try ring.nodeSetAttributes(
    Handle(raw: 13), attributes: NodeAttributes(mask: 0xf, attributes: 1, modified: 101, accessed: 203),
    storage: attributes, key: 7)
  try ring.nodeDisplayPath(Handle(raw: 13), out: output, key: 8)
  try ring.sharedContainerOpen(id: UnsafeRawBufferPointer(id), rights: rights, key: 9)
  do {
    let batch = port.enter()
    #expect(batch.count == 9)
  }

  let calls = port.seen.calls
  #expect(
    calls.map(\.call) == [
      TarwinCall.nodeLookup, TarwinCall.nodeList, TarwinCall.nodeCreate,
      TarwinCall.nodeDelete, TarwinCall.nodeRename, TarwinCall.nodeInfo,
      TarwinCall.nodeSetAttributes, TarwinCall.nodeDisplayPath,
      TarwinCall.sharedContainerOpen,
    ])
  #expect(calls.map(\.key) == Array(1...9))
  func operands(_ c: PortCallSubmission) -> [UInt64] {
    [c.operand0, c.operand1, c.operand2, c.operand3, c.operand4]
  }
  let pathAddress = UInt64(UInt(bitPattern: path.baseAddress!))
  let nameAddress = UInt64(UInt(bitPattern: name.baseAddress!))
  let renamedAddress = UInt64(UInt(bitPattern: renamed.baseAddress!))
  let idAddress = UInt64(UInt(bitPattern: id.baseAddress!))
  #expect(operands(calls[0]) == [10, pathAddress, UInt64(path.count), rights.rawValue, 0])
  #expect(operands(calls[1]) == [11, 22, outputAddress, 256, 0])
  #expect(
    operands(calls[2])
      == [11, nameAddress, UInt64(name.count), UInt64(CreateKind.directory.rawValue),
        UInt64(UInt(bitPattern: createTail.baseAddress!))])
  #expect(
    operands(calls[3])
      == [11, nameAddress, UInt64(name.count), UInt64(DeleteOptions.recursive.rawValue), 0])
  #expect(
    operands(calls[4])
      == [11, nameAddress, UInt64(name.count), 12,
        UInt64(UInt(bitPattern: renameTail.baseAddress!))])
  #expect(operands(calls[5]) == [13, outputAddress, 256, 0, 0])
  #expect(operands(calls[6]) == [13, UInt64(UInt(bitPattern: attributes.baseAddress!)), 0, 0, 0])
  #expect(operands(calls[7]) == [13, outputAddress, 256, 0, 0])
  #expect(operands(calls[8]) == [idAddress, UInt64(id.count), rights.rawValue, 0, 0])

  // Wide calls leave exactly the operands that do not fit the record in
  // their tails, in system-call order.
  #expect(createTail[0] == UInt64(CreateOptions.exclusive.rawValue))
  #expect(createTail[1] == rights.rawValue)
  #expect(renameTail[0] == renamedAddress)
  #expect(renameTail[1] == UInt64(renamed.count))
  #expect(renameTail[2] == UInt64(RenameOptions.replace.rawValue))

  // Attributes travel as canonical wire bytes in storage that survives the
  // submission, not as an encoding copied into a dead stack frame.
  let attributeBytes = Array(attributes)
  #expect(attributeBytes.count == NodeAttributes.byteCount)
  #expect(Array(attributeBytes[0..<4]) == byteArray(UInt32(0xf).littleEndian))
  #expect(Array(attributeBytes[4..<8]) == byteArray(UInt32(1).littleEndian))
  #expect(Array(attributeBytes[8..<16]) == byteArray(UInt64(101).littleEndian))
  #expect(Array(attributeBytes[16..<24]) == byteArray(UInt64(203).littleEndian))
  #expect(attributeBytes[24...].allSatisfy { $0 == 0 })

  // Invalid paths, reserved rights or flag bits and mutually exclusive
  // spellings write no ring record.
  let bad = ownedBytes("../x")
  defer { bad.deallocate() }
  #expect(
    refused {
      try ring.nodeLookup(
        base: Handle(raw: 10), path: UnsafeRawBufferPointer(bad), rights: rights, key: 10)
    } == .invalidPath)
  #expect(
    refused {
      try ring.nodeRename(
        fromDirectory: Handle(raw: 11), fromName: UnsafeRawBufferPointer(name),
        toDirectory: Handle(raw: 12), toName: UnsafeRawBufferPointer(renamed),
        options: .replace.union(.exchange), tail: renameTail, key: 10)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.nodeLookup(
        base: Handle(raw: 10), path: UnsafeRawBufferPointer(path),
        rights: Rights(rawValue: 1 << 32), key: 10)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.nodeCreate(
        directory: Handle(raw: 11), name: UnsafeRawBufferPointer(name), kind: .file,
        options: CreateOptions(rawValue: 1 << 2), rights: rights, tail: createTail, key: 10)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.nodeDelete(
        directory: Handle(raw: 11), name: UnsafeRawBufferPointer(name),
        options: DeleteOptions(rawValue: 1 << 2), key: 10)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.nodeSetAttributes(
        Handle(raw: 13), attributes: NodeAttributes(mask: 1, attributes: 1 << 4),
        storage: attributes, key: 10)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.sharedContainerOpen(
        id: UnsafeRawBufferPointer(id), rights: Rights(rawValue: 1 << 32), key: 10)
    } == .invalidArgument)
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
  // Undefined send and receive bits are no more ring payload than syscall
  // payload: they are refused before a submission is published.
  #expect(
    refused {
      try ring.endpointSend(
        Handle(raw: 31), buffers: UnsafeBufferPointer(timed),
        flags: SendFlags(rawValue: 1 << 3), key: 44)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.endpointReceive(
        Handle(raw: 31), buffers: UnsafeBufferPointer(plain),
        flags: ReceiveFlags(rawValue: 1 << 2), key: 45)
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

@Test func launchAndPowerCallsReachTheirBackendWithCanonicalStorage() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let name = ownedBytes("worker")
  let reason = ownedBytes("rendering")
  let entries = UnsafeMutableBufferPointer<LibTesseraNative.StartupEntry>.allocate(capacity: 2)
  let launchStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
  let emptyLaunchStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 80, alignment: 8)
  defer {
    name.deallocate()
    reason.deallocate()
    entries.deallocate()
    launchStorage.deallocate()
    emptyLaunchStorage.deallocate()
  }
  entries.initializeElement(at: 0, to: LibTesseraNative.StartupEntry(tag: .stdIn, rights: UInt32(Rights.read.rawValue), handle: Handle(raw: 61)))
  entries.initializeElement(at: 1, to: LibTesseraNative.StartupEntry(tag: StartupTag(rawValue: StartupTag.firstApplicationTag), rights: UInt32(Rights.read.rawValue), handle: Handle(raw: 62)))
  var options = LaunchOptions()
  options.arguments = Handle(raw: 70)
  options.flags = .suspended
  options.job = Handle(raw: 71)
  options.stackSize = 65_536

  try ring.processLaunch(
    executable: Handle(raw: 60), options: options, name: UnsafeRawBufferPointer(name),
    initialHandles: UnsafeBufferPointer(entries), storage: launchStorage, key: 1)
  try ring.processLaunch(
    executable: Handle(raw: 63), storage: emptyLaunchStorage, key: 2)
  try ring.wakeLockAcquire(kind: .cpu, reason: UnsafeRawBufferPointer(reason), timeout: 9_000, key: 3)
  try ring.powerScheduleWake(deadline: 10_000, tolerance: 250, key: 4)
  do {
    let batch = port.enter()
    #expect(batch.count == 4)
  }

  let calls = port.seen.calls
  #expect(
    calls.map(\.call)
      == [TarwinCall.processLaunch, TarwinCall.processLaunch, TarwinCall.wakeLockAcquire,
        TarwinCall.powerScheduleWake])
  #expect(calls.map(\.key) == [1, 2, 3, 4])
  func operands(_ c: PortCallSubmission) -> [UInt64] {
    [c.operand0, c.operand1, c.operand2, c.operand3, c.operand4]
  }
  let storageAddress = UInt64(UInt(bitPattern: launchStorage.baseAddress!))
  let reasonAddress = UInt64(UInt(bitPattern: reason.baseAddress!))
  let emptyStorageAddress = UInt64(UInt(bitPattern: emptyLaunchStorage.baseAddress!))
  #expect(operands(calls[0]) == [60, storageAddress, 0, 0, 0])
  #expect(operands(calls[1]) == [63, emptyStorageAddress, 0, 0, 0])
  #expect(operands(calls[2]) == [UInt64(WakeLockKind.cpu.rawValue), reasonAddress, UInt64(reason.count), 9_000, 0])
  #expect(operands(calls[3]) == [10_000, 250, 0, 0, 0])

  let wire = UnsafeRawBufferPointer(launchStorage)
  #expect(Wire.u64(wire, 0) == UInt64(UInt(bitPattern: name.baseAddress!)))
  #expect(Wire.u64(wire, 8) == UInt64(name.count))
  #expect(Wire.u64(wire, 16) == 70)
  #expect(Wire.u64(wire, 24) == storageAddress + UInt64(LaunchOptions.byteCount))
  #expect(Wire.u32(wire, 32) == 2)
  #expect(Wire.u32(wire, 36) == LaunchFlags.suspended.rawValue)
  #expect(Wire.u64(wire, 40) == 71)
  #expect(Wire.u64(wire, 48) == 65_536)
  #expect(Wire.u64(wire, 56) == 0)
  #expect(Wire.u32(wire, 64) == StartupTag.stdIn.rawValue)
  #expect(Wire.u32(wire, 68) == UInt32(Rights.read.rawValue))
  #expect(Wire.u64(wire, 72) == 61)
  #expect(Wire.u32(wire, 80) == StartupTag.firstApplicationTag)
  #expect(Wire.u32(wire, 84) == UInt32(Rights.read.rawValue))
  #expect(Wire.u64(wire, 88) == 62)
  let emptyWire = UnsafeRawBufferPointer(emptyLaunchStorage)
  #expect(Wire.u64(emptyWire, 0) == 0)
  #expect(Wire.u64(emptyWire, 8) == 0)
  #expect(Wire.u64(emptyWire, 24) == 0)
  #expect(Wire.u32(emptyWire, 32) == 0)
  #expect(Wire.u64(emptyWire, 64) == 0)
  #expect(Wire.u64(emptyWire, 72) == 0)

  #expect(
    refused {
      try ring.processLaunch(
        executable: Handle(raw: 60), options: options, name: UnsafeRawBufferPointer(name),
        initialHandles: UnsafeBufferPointer(entries),
        storage: UnsafeMutableRawBufferPointer(rebasing: launchStorage[1..<97]), key: 4)
    } == .invalidArgument)
  entries[0] = LibTesseraNative.StartupEntry(tag: .system, rights: 0, handle: Handle(raw: 61))
  #expect(
    refused {
      try ring.processLaunch(
        executable: Handle(raw: 60), options: options, name: UnsafeRawBufferPointer(name),
        initialHandles: UnsafeBufferPointer(entries), storage: launchStorage, key: 4)
    } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
}

@Test func grantAndSettingsCallsReachTheirBackendWithExactWideOperandTails() throws {
  var port = RingPort()
  var ring = try attach(port.words)
  let capability = ownedBytes("tessera.camera")
  let parameters = ownedBytes("parameters")
  let setting = ownedBytes("privacy.camera")
  let title = ownedBytes("Choose images")
  let listOutput = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  let infoOutput = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  let grantTokenStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: InteractionToken.byteCount, alignment: 8)
  let authorizationTokenStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: InteractionToken.byteCount, alignment: 8)
  let settingsTokenStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: InteractionToken.byteCount, alignment: 8)
  let pickerStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: PickerOptions.byteCount + InteractionToken.byteCount, alignment: 8)
  let grantTail = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  let authorizationTail = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 3)
  defer {
    capability.deallocate()
    parameters.deallocate()
    setting.deallocate()
    title.deallocate()
    listOutput.deallocate()
    infoOutput.deallocate()
    grantTokenStorage.deallocate()
    authorizationTokenStorage.deallocate()
    settingsTokenStorage.deallocate()
    pickerStorage.deallocate()
    grantTail.deallocate()
    authorizationTail.deallocate()
  }
  let token = InteractionToken(
    id: GrantId(low: 11, high: 22), surfaceId: 33, issued: 44)
  var picker = PickerOptions(rights: .read, lifetime: .session)
  picker.flags = .allowSubtree
  picker.forProcess = Handle(raw: 81)
  picker.startLocation = Handle(raw: 82)
  picker.title = Buffer(UnsafeRawBufferPointer(title))
  let grant = GrantId(low: 101, high: 202)

  try ring.grantRequest(
    presence: Handle(raw: 80), target: Handle(raw: 83), rights: .read, lifetime: .once,
    forProcess: Handle(raw: 81), token: token, tokenStorage: grantTokenStorage, tail: grantTail, key: 1)
  try ring.pickerPresent(
    presence: Handle(raw: 80), mode: .openDirectories, options: picker, token: token,
    storage: pickerStorage, key: 2)
  try ring.grantRestore(presence: Handle(raw: 80), grantId: grant, key: 3)
  try ring.grantRelease(grantId: grant, key: 4)
  try ring.grantList(presence: Handle(raw: 80), out: listOutput, key: 5)
  try ring.grantInfo(grantId: grant, out: infoOutput, key: 6)
  try ring.authorizationRequest(
    presence: Handle(raw: 80), capability: UnsafeRawBufferPointer(capability),
    parameters: UnsafeRawBufferPointer(parameters), forProcess: Handle(raw: 81), token: token,
    tokenStorage: authorizationTokenStorage, tail: authorizationTail, key: 7)
  try ring.settingsRedirect(
    presence: Handle(raw: 80), setting: UnsafeRawBufferPointer(setting), token: token,
    tokenStorage: settingsTokenStorage, key: 8)
  do {
    let batch = port.enter()
    #expect(batch.count == 8)
  }

  let calls = port.seen.calls
  #expect(
    calls.map(\.call) == [
      TarwinCall.grantRequest, TarwinCall.pickerPresent, TarwinCall.grantRestore,
      TarwinCall.grantRelease, TarwinCall.grantList, TarwinCall.grantInfo,
      TarwinCall.authorizationRequest, TarwinCall.settingsRedirect,
    ])
  #expect(calls.map(\.key) == Array(1...8))
  func operands(_ c: PortCallSubmission) -> [UInt64] {
    [c.operand0, c.operand1, c.operand2, c.operand3, c.operand4]
  }
  let grantTokenAddress = UInt64(UInt(bitPattern: grantTokenStorage.baseAddress!))
  let authorizationTokenAddress = UInt64(UInt(bitPattern: authorizationTokenStorage.baseAddress!))
  let settingsTokenAddress = UInt64(UInt(bitPattern: settingsTokenStorage.baseAddress!))
  let pickerAddress = UInt64(UInt(bitPattern: pickerStorage.baseAddress!))
  let listOutputAddress = UInt64(UInt(bitPattern: listOutput.baseAddress!))
  let infoOutputAddress = UInt64(UInt(bitPattern: infoOutput.baseAddress!))
  let capabilityAddress = UInt64(UInt(bitPattern: capability.baseAddress!))
  let parametersAddress = UInt64(UInt(bitPattern: parameters.baseAddress!))
  let settingAddress = UInt64(UInt(bitPattern: setting.baseAddress!))
  #expect(
    operands(calls[0])
      == [80, 83, Rights.read.rawValue, UInt64(GrantLifetime.once.rawValue),
        UInt64(UInt(bitPattern: grantTail.baseAddress!))])
  #expect(
    operands(calls[1])
      == [80, UInt64(PickerMode.openDirectories.rawValue), pickerAddress,
        pickerAddress + UInt64(PickerOptions.byteCount), 0])
  #expect(operands(calls[2]) == [80, 101, 202, 0, 0])
  #expect(operands(calls[3]) == [101, 202, 0, 0, 0])
  #expect(operands(calls[4]) == [80, listOutputAddress, 256, 0, 0])
  #expect(operands(calls[5]) == [101, 202, infoOutputAddress, 256, 0])
  #expect(
    operands(calls[6])
      == [80, capabilityAddress, UInt64(capability.count), parametersAddress,
        UInt64(UInt(bitPattern: authorizationTail.baseAddress!))])
  #expect(operands(calls[7]) == [80, settingAddress, UInt64(setting.count), settingsTokenAddress, 0])

  #expect(grantTail[0] == 81)
  #expect(grantTail[1] == grantTokenAddress)
  #expect(authorizationTail[0] == UInt64(parameters.count))
  #expect(authorizationTail[1] == 81)
  #expect(authorizationTail[2] == authorizationTokenAddress)
  let tokenWire = UnsafeRawBufferPointer(settingsTokenStorage)
  #expect(Wire.u64(tokenWire, 0) == 11)
  #expect(Wire.u64(tokenWire, 8) == 22)
  #expect(Wire.u64(tokenWire, 16) == 33)
  #expect(Wire.u64(tokenWire, 24) == 44)
  let pickerWire = UnsafeRawBufferPointer(pickerStorage)
  #expect(Wire.u64(pickerWire, 0) == Rights.read.rawValue)
  #expect(Wire.u32(pickerWire, 8) == GrantLifetime.session.rawValue)
  #expect(Wire.u32(pickerWire, 12) == PickerFlags.allowSubtree.rawValue)
  #expect(Wire.u64(pickerWire, 16) == 81)
  #expect(Wire.u64(pickerWire, 24) == 82)
  #expect(Wire.u64(pickerWire, 64) == UInt64(UInt(bitPattern: title.baseAddress!)))
  #expect(Wire.u64(pickerWire, 72) == UInt64(title.count))
  #expect(Wire.u64(pickerWire, 80) == 0)
  #expect(Wire.u64(pickerWire, 88) == 0)

  #expect(
    refused {
      try ring.pickerPresent(
        presence: Handle(raw: 80), mode: .openDirectories, options: picker, token: token,
        storage: UnsafeMutableRawBufferPointer(rebasing: pickerStorage[..<64]), key: 9)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.grantRequest(
        presence: Handle(raw: 80), target: Handle(raw: 83), rights: [], lifetime: .once,
        token: token, tokenStorage: grantTokenStorage, tail: grantTail, key: 9)
    } == .invalidArgument)
  #expect(
    refused {
      try ring.authorizationRequest(
        presence: Handle(raw: 80), capability: UnsafeRawBufferPointer(start: nil, count: 0),
        parameters: UnsafeRawBufferPointer(parameters), token: token,
        tokenStorage: authorizationTokenStorage, tail: authorizationTail, key: 10)
    } == .invalidArgument)
  do {
    let batch = port.enter()
    #expect(batch.count == 0)
  }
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
