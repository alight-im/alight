import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinStreamKernel
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import Testing

// Section 31 row "Device streams" against the kernel's own Stream objects
// (`TarwinStreamKernel`: `KernelStreamSpace`, `KernelStreamContext`): both
// ends of a stream, the ownership of each ring slot, the rights and the
// `OVERRUN` signal are the kernel's, reached through the entry dispatcher
// and the providers for the client's calls (`StreamCalls`) and the device
// end's (`StreamDeviceCalls`). One process plays the service holding the
// device end and the application holding the client end. The test supplies
// what no kernel composition links to the stream space yet: the Memory
// owner's answer for a ring slot and the completion port's queue.

/// A kernel around the stream space for one process.
final class StreamKernel {
  let koids: UnsafeMutablePointer<KoidSource>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let streams: UnsafeMutablePointer<KernelStreamSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  var process: UnsafeMutablePointer<ProcessCallState>!
  let portHeader: UnsafeMutablePointer<ObjectHeader>
  var queue: CompletionPort
  /// The completion port, as the process names it.
  var port = Handle.invalid
  /// Memory objects by koid: their length.
  var memoryBytes: [UInt64: UInt64] = [:]
  var destroyedMemories = 0
  private var ends: [WaitEnd?] = Array(repeating: nil, count: 4)
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  static let wide = JobLimits(
    processes: 4, threadsPerProcess: 8, handlesPerProcess: 256, footprint: .max, cpuShare: 100,
    maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0, killOnClose: false)

  init(streams count: Int = 4) {
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    streams = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    portHeader = .allocate(capacity: 1)
    portHeader.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.read | TarwinRights.write)!)
    let packets = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 64)
    packets.initialize(repeating: PortSlot())
    queue = CompletionPort(storage: packets)!
    storage.append(UnsafeMutableRawPointer(packets.baseAddress!))
    func waits() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, 4)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      storage.append(UnsafeMutableRawPointer(queue))
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, 4)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: waits(), objectWaits: waits(),
        eventSlots: slab(EventSlot.self, 2), eventHeaders: slab(ObjectHeader.self, 4),
        eventRecords: slab(EventEndpoints.self, 2), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, 4), pinIndex: slab(Int.self, 16))!)
    streams.initialize(
      to: KernelStreamSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        records: slab(StreamRecord.self, count), headers: slab(ObjectHeader.self, count * 2),
        slots: slab(StreamSlot.self, count * KernelStreamSpace.slotsPerStream))!)
    let nodes = slab(JobNode.self, 2)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, 2)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: Self.wide, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, 4), jobHeaders: slab(ObjectHeader.self, 4),
        jobOfNode: slab(Int.self, 2), processSlots: slab(ProcessSlot.self, 4),
        processHeaders: slab(ObjectHeader.self, 4),
        processStates: slab(ProcessCallState.self, 4), processOfMember: slab(Int.self, 2))!)
    space.pointee.bind(tasks: tasks)
    let threads = slab(ThreadSlot.self, 2)
    threads.initialize(repeating: ThreadSlot())
    process = tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads, cells: slab(HandleCell.self, 256), salt: 5,
      machine: Machine(kernel: self, objectWait: false))!
    port = install(UnsafePointer(portHeader), rights: TarwinRights.read | TarwinRights.write)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    space.deallocate()
    streams.deallocate()
    tasks.deallocate()
    koids.deallocate()
    portHeader.deallocate()
  }

  func calls(objectWait: Bool = false) -> KernelCallContext<Machine> {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(kernel: self, objectWait: objectWait))
  }

  func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> Handle {
    var context = calls()
    return Handle(
      raw: context.withWriter { table, _ in
        guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
        return name
      })
  }

  /// A Memory object of `bytes` bytes, held by the process as `Memory.create`
  /// leaves it.
  func memory(
    bytes: UInt64,
    rights: UInt64 = TarwinRights.read | TarwinRights.write | TarwinRights.map
      | TarwinRights.transfer
  ) -> Handle {
    let header = slab(ObjectHeader.self, 1).baseAddress!
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.read | TarwinRights.write | TarwinRights.map
          | TarwinRights.transfer | TarwinRights.duplicate | TarwinRights.inspect)!)
    memoryBytes[header.pointee.koid] = bytes
    let name = install(UnsafePointer(header), rights: rights)
    _ = header.pointee.release()
    return name
  }

  /// The handles of a ring of `count` slots.
  func ring(_ count: Int, bytes: UInt64 = 4096) -> [Handle] {
    (0..<count).map { _ in memory(bytes: bytes) }
  }

  func tessera(_ isa: CallISA) -> LibTessera<StreamGate> {
    LibTessera(gate: StreamGate(kernel: self, isa: isa))
  }

  /// The next completion on the port, as the 64-byte record `Port.wait`
  /// writes.
  func take() -> Completion? {
    queue.take().map { packet in
      var completion = Completion()
      completion.words = (
        packet.key,
        UInt64(packet.error) | UInt64(packet.subsystem) << 32 | UInt64(packet.errorFlags) << 48,
        packet.detail, UInt64(packet.kind) | UInt64(packet.flags) << 32, packet.result0,
        packet.result1, packet.aux, packet.timestamp
      )
      return completion
    }
  }

  /// Streams the pool took back.
  func reclaim() -> Int { streams.pointee.reclaim(machine: Machine(kernel: self, objectWait: false)) }

  fileprivate func schedule(_ event: AddressChange) {
    switch event {
    case .block(let ticket, _, _): ends[ticket.slot] = nil
    case .move: break
    case .ready(let ticket, _, _, let reason): ends[ticket.slot] = reason
    }
  }

  /// No thread sleeps here: a wait that is not satisfied ends at once.
  fileprivate func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    if ends[ticket.slot] == nil {
      _ = queue.pointee.finish(ticket, reason: .timeout, change: { self.schedule($0) })
    }
    defer { ends[ticket.slot] = nil }
    return ends[ticket.slot] ?? .timeout
  }

  struct Ports: IoPorts, ~Copyable {
    let kernel: StreamKernel
    mutating func retainPort(_ koid: UInt64) -> Bool { koid == kernel.portHeader.pointee.koid }
    mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
      visit(&kernel.queue)
    }
    mutating func releasePort(_ koid: UInt64) {}
    mutating func wakePort(_ koid: UInt64, count: Int) {}
  }

  struct Machine: StreamCallMachine {
    let kernel: StreamKernel
    let objectWait: Bool
    var copy: ObjectKernel.Copy { ObjectKernel.Copy() }
    var userRange: Range<UInt64> { 4096..<(1 << 47) }
    var cpuSlot: Int { 0 }
    var threadSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (ObjectKernel.Word) -> R) -> R?
    { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) { kernel.schedule(event) }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      kernel.park(
        ticket,
        queue: objectWait ? kernel.space.pointee.objectWaits : kernel.space.pointee.addressWaits)
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if kernel.streams.pointee.destroy(header, machine: self) { return }
      if header.pointee.kind == TarwinKind.memory { kernel.destroyedMemories += 1 }
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      kernel.streams.pointee.info(
        object, version: version, address: address, bytesAvailable: bytesAvailable, machine: self)
        ?? .unsupported
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) {}
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation { .outOfMemory }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }

    func ports() -> Ports { Ports(kernel: kernel) }
    /// The Memory owner's answer: long enough for the slot.
    func streamBuffer(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> Bool {
      (kernel.memoryBytes[memory.pointee.koid] ?? 0) >= bytes
    }
    /// There is no Devices service here.
    func forwardStream(
      number: UInt64, words: UnsafeBufferPointer<UInt64>, process: UInt64, stream: UInt64,
      port: UInt64
    ) -> StreamOutcome { .unsupported }
  }
}

/// The trap: the entry dispatcher in front of the stream providers of both
/// ends and the handle, property and wait providers.
struct StreamGate: NativeGate {
  let kernel: StreamKernel
  let isa: CallISA
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    let objects = kernel.calls(objectWait: number == TarwinCall.objectWait)
    let streams = KernelStreamContext(calls: objects, streams: UnsafePointer(kernel.streams))
    var provider = CallProviderRouter(
      first: StreamDeviceCalls(context: streams),
      second: CallProviderRouter(
        first: StreamCalls(context: streams),
        second: CallProviderRouter(
          first: HandleCalls(context: objects),
          second: CallProviderRouter(
            first: ObjectPropertyCalls(context: objects),
            second: ObjectWaitCalls(context: objects)))))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: objects.machine.userRange, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private var everyStreamISA: [CallISA] { [.aarch64, .x64, .rv64] }

private func descriptor(
  _ deviceClass: DeviceClass = .audioInput, count: UInt32 = 4, size: UInt32 = 4096
) -> StreamDescriptor {
  StreamDescriptor(deviceClass: deviceClass, deviceId: 7, bufferCount: count, bufferSize: size)
}

extension LibTessera where G == StreamGate {
  /// A stream over a fresh ring.
  fileprivate mutating func stream(
    _ kernel: StreamKernel, _ deviceClass: DeviceClass = .audioInput, count: UInt32 = 4
  ) throws -> StreamEnds {
    let ring = kernel.ring(Int(count))
    return try ring.withUnsafeBufferPointer {
      try streamCreate(descriptor(deviceClass, count: count), buffers: $0)
    }
  }

  /// The device end's events until there is none.
  fileprivate mutating func events(_ device: Handle) throws -> [StreamDeviceEvent] {
    var all: [StreamDeviceEvent] = []
    while let event = try streamNext(device) { all.append(event) }
    return all
  }
}

/// Whether `signal` is raised on `handle` now.
private func raised(
  _ signal: Signals, on handle: Handle, _ tessera: inout LibTessera<StreamGate>
) -> Bool {
  (try? tessera.objectWait(handle, signals: signal, deadline: 0))?.contains(signal) ?? false
}

private func slot(_ event: StreamDeviceEvent?) -> (index: UInt32, packet: StreamPacket)? {
  guard case .slot(let index, let packet)? = event else { return nil }
  return (index, packet)
}

private func state(_ event: StreamDeviceEvent?) -> StreamState? {
  guard case .state(let state)? = event else { return nil }
  return state
}

@Test func aSlotTravelsFromTheClientToTheDeviceAndBack() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel()
    var tessera = kernel.tessera(isa)
    let stream = try tessera.stream(kernel)
    #expect(stream.device != stream.client)
    #expect(try tessera.handleInfo(stream.device).type == .stream)
    #expect(try tessera.handleInfo(stream.client).type == .stream)
    #expect(try tessera.streamInfo(stream.client).state == .configured)

    try tessera.streamEnqueue(
      stream.client, index: 2, packet: StreamPacket(timestamp: 0, length: 0), port: kernel.port,
      key: 11)
    // Nothing reaches the device before the stream runs.
    #expect(try tessera.streamNext(stream.device) == nil)
    try tessera.streamStart(stream.client, port: kernel.port, key: 12)
    #expect(kernel.take() == nil)
    #expect(state(try tessera.streamNext(stream.device)) == .running)
    #expect(raised(.readable, on: stream.device, &tessera))
    let handed = try #require(slot(try tessera.streamNext(stream.device)))
    #expect(handed.index == 2)
    #expect(try tessera.streamNext(stream.device) == nil)

    try tessera.streamComplete(
      stream.device, index: 2, packet: StreamPacket(timestamp: 777, length: 480, flags: .discontinuity))
    let done = try #require(kernel.take())
    #expect(done.key == 11)
    #expect(done.error == nil)
    #expect(done.kind == .stream)
    #expect(done.streamSlot == 2)
    #expect(done.streamPacket.timestamp == 777)
    #expect(done.streamPacket.length == 480)
    #expect(done.streamPacket.flags == .discontinuity)
    // One object's completions come in submission order: the start's
    // follows the slot's.
    #expect(kernel.take()?.key == 12)
    #expect(kernel.take() == nil)

    // Either end reads the same record.
    for end in [stream.client, stream.device] {
      let info = try tessera.streamInfo(end)
      #expect(info.state == .running)
      #expect(info.delivered == 1)
      #expect(info.dropped == 0)
      #expect(DeviceClass(rawValue: info.deviceClass) == .audioInput)
      #expect(info.deviceId == 7)
      #expect(info.bufferCount == 4)
      #expect(info.bufferSize == 4096)
    }
  }
}

@Test func theClientsPacketReachesTheDeviceOfAnOutputStream() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel()
    var tessera = kernel.tessera(isa)
    let stream = try tessera.stream(kernel, .audioOutput)
    try tessera.streamStart(stream.client, port: .invalid, key: 0)
    for index in [UInt32(3), 0, 1] {
      try tessera.streamEnqueue(
        stream.client, index: index,
        packet: StreamPacket(timestamp: 5000 + UInt64(index), length: 256 + index, flags: .endOfStream),
        port: kernel.port, key: UInt64(100 + index))
    }
    let events = try tessera.events(stream.device)
    #expect(state(events.first) == .running)
    // Slots reach the device in the order they were enqueued, each with
    // what the client said it wrote.
    let slots = events.dropFirst().compactMap { slot($0) }
    #expect(slots.map(\.index) == [3, 0, 1])
    #expect(slots.map(\.packet.timestamp) == [5003, 5000, 5001])
    #expect(slots.map(\.packet.length) == [259, 256, 257])
    #expect(slots.allSatisfy { $0.packet.flags == .endOfStream })
    #expect(raised(.writable, on: stream.device, &tessera))

    // An output slot's memory is the client's to write.
    let memory = try tessera.streamBuffer(stream.client, index: 2)
    let rights = try tessera.handleInfo(memory)
    #expect(rights.type == .memory)
    #expect(rights.rights.isSuperset(of: [.read, .write, .map]))
    #expect(rights.rights.isDisjoint(with: [.duplicate, .transfer]))

    // The device ran dry before the first slot.
    try tessera.streamComplete(
      stream.device, index: 3, packet: StreamPacket(timestamp: 1, length: 0), status: .underrun)
    let late = try #require(kernel.take())
    #expect(late.key == 103)
    #expect(late.error?.code == .underrun)
    #expect(late.streamSlot == 3)
    #expect(try tessera.streamInfo(stream.client).underruns == 1)

    // A flush completes once the device holds nothing.
    try tessera.streamFlush(stream.client, port: kernel.port, key: 200)
    #expect(kernel.take() == nil)
    guard case .flush? = try tessera.streamNext(stream.device) else {
      Issue.record("the device was not asked to flush")
      return
    }
    // Returned out of order, the slots still complete in the order the
    // client enqueued them, and the flush after both.
    try tessera.streamComplete(
      stream.device, index: 1, packet: StreamPacket(timestamp: 3, length: 257))
    #expect(kernel.take() == nil)
    try tessera.streamComplete(
      stream.device, index: 0, packet: StreamPacket(timestamp: 2, length: 256))
    var keys: [UInt64] = []
    while let completion = kernel.take() { keys.append(completion.key) }
    #expect(keys == [100, 101, 200])
  }
}

@Test func eachEndOfAStreamCarriesOnlyItsOwnAuthority() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel()
    var tessera = kernel.tessera(isa)
    let stream = try tessera.stream(kernel)
    let packet = StreamPacket(timestamp: 0, length: 0)

    // The device's calls on the client's end, and the client's on the
    // device's.
    #expect(refusal { _ = try tessera.streamNext(stream.client) } == .accessDenied)
    #expect(
      refusal { try tessera.streamComplete(stream.client, index: 0, packet: packet) }
        == .accessDenied)
    #expect(refusal { try tessera.streamLost(stream.client, count: 1) } == .accessDenied)
    #expect(
      refusal {
        try tessera.streamEnqueue(
          stream.device, index: 0, packet: packet, port: kernel.port, key: 1)
      } == .accessDenied)
    #expect(
      refusal { try tessera.streamStart(stream.device, port: .invalid, key: 0) } == .accessDenied)
    #expect(refusal { _ = try tessera.streamBuffer(stream.device, index: 0) } == .accessDenied)
    #expect(refusal { _ = try tessera.streamNext(kernel.port) } == .wrongType)

    // The kernel decides who holds a slot.
    try tessera.streamStart(stream.client, port: .invalid, key: 0)
    #expect(
      refusal { try tessera.streamComplete(stream.device, index: 1, packet: packet) } == .badState)
    try tessera.streamEnqueue(stream.client, index: 1, packet: packet, port: kernel.port, key: 2)
    #expect(
      refusal {
        try tessera.streamEnqueue(stream.client, index: 1, packet: packet, port: kernel.port, key: 3)
      } == .badState)
    #expect(
      refusal {
        try tessera.streamEnqueue(stream.client, index: 4, packet: packet, port: kernel.port, key: 3)
      } == .outOfRange)
    // Enqueued is not yet in the device's hands.
    #expect(
      refusal { try tessera.streamComplete(stream.device, index: 1, packet: packet) } == .badState)

    // A duplicate of the device end without Write may take events and may
    // not return slots.
    let reader = try tessera.handleDuplicate(stream.device, rights: [.read, .wait])
    #expect(state(try tessera.streamNext(reader)) == .running)
    #expect(slot(try tessera.streamNext(reader))?.index == 1)
    #expect(
      refusal { try tessera.streamComplete(reader, index: 1, packet: packet) } == .accessDenied)
    try tessera.streamComplete(stream.device, index: 1, packet: packet)
    #expect(kernel.take()?.key == 2)

    // An input slot's memory is not the client's to write.
    let memory = try tessera.streamBuffer(stream.client, index: 0)
    let rights = try tessera.handleInfo(memory).rights
    #expect(rights.isSuperset(of: [.read, .map]))
    #expect(!rights.contains(.write))
  }
}

@Test func aLostBufferRaisesOverrunAndARestartedDriverGetsItsSlotsAgain() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel()
    var tessera = kernel.tessera(isa)
    let stream = try tessera.stream(kernel)
    let empty = StreamPacket(timestamp: 0, length: 0)
    try tessera.streamStart(stream.client, port: .invalid, key: 0)
    for index in [UInt32(0), 1, 2] {
      try tessera.streamEnqueue(
        stream.client, index: index, packet: empty, port: kernel.port, key: UInt64(index))
    }
    #expect(try tessera.events(stream.device).compactMap { slot($0)?.index } == [0, 1, 2])

    #expect(!raised(.overrun, on: stream.client, &tessera))
    try tessera.streamLost(stream.device, count: 3)
    #expect(raised(.overrun, on: stream.client, &tessera))
    #expect(try tessera.streamInfo(stream.client).dropped == 3)

    // The next completion carries the gap, with its slot still returned,
    // and clears the signal.
    try tessera.streamComplete(stream.device, index: 0, packet: StreamPacket(timestamp: 9, length: 64))
    let gap = try #require(kernel.take())
    #expect(gap.key == 0)
    #expect(gap.error?.code == .overrun)
    #expect(gap.streamSlot == 0)
    #expect(!raised(.overrun, on: stream.client, &tessera))

    // The driver restarted (section 19.6): what it held is handed to it
    // again in order and no request is failed for it; the restart is a
    // gap the client is told of with the next slot.
    try tessera.streamLost(stream.device, count: 0, requeue: true)
    #expect(kernel.take() == nil)
    #expect(raised(.overrun, on: stream.client, &tessera))
    #expect(try tessera.events(stream.device).compactMap { slot($0)?.index } == [1, 2])
    try tessera.streamComplete(stream.device, index: 1, packet: empty)
    let restarted = try #require(kernel.take())
    #expect(restarted.error?.code == .overrun)
    #expect(restarted.streamSlot == 1)
    #expect(!raised(.overrun, on: stream.client, &tessera))

    // A report of nothing is refused before the kernel is entered.
    let before = tessera.gate.entries
    #expect(refusal { try tessera.streamLost(stream.device, count: 0) } == .invalidArgument)
    #expect(tessera.gate.entries == before)

    // A stop returns what the device still holds as cancelled, once the
    // device returns it, and the stop completes after it.
    try tessera.streamStop(stream.client, port: kernel.port, key: 50)
    #expect(kernel.take() == nil)
    #expect(state(try tessera.streamNext(stream.device)) == .stopped)
    try tessera.streamComplete(stream.device, index: 2, packet: empty)
    let cancelled = try #require(kernel.take())
    #expect(cancelled.key == 2)
    #expect(cancelled.error?.code == .cancelled)
    #expect(cancelled.streamSlot == 2)
    #expect(kernel.take()?.key == 50)
  }
}

@Test func aReconfigurationIsRefusedOrAnsweredWithANewRing() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel()
    var tessera = kernel.tessera(isa)
    let stream = try tessera.stream(kernel, count: 2)
    var wanted = descriptor(count: 3, size: 8192)
    wanted.flags = [.lowLatency]
    wanted.format.rawWords.0 = 48_000
    wanted.format.rawWords.7 = 0xFEED

    try tessera.streamReconfigure(stream.client, descriptor: wanted, port: kernel.port, key: 1)
    // Until the device answers the ring is not usable.
    #expect(refusal { _ = try tessera.streamBuffer(stream.client, index: 0) } == .badState)
    guard case .reconfigure(let asked)? = try tessera.streamNext(stream.device) else {
      Issue.record("the device was not asked to reconfigure")
      return
    }
    #expect(asked.deviceClass == .audioInput)
    #expect(asked.deviceId == 7)
    #expect(asked.bufferCount == 3)
    #expect(asked.bufferSize == 8192)
    #expect(asked.flags == [.lowLatency])
    #expect(asked.format.rawWords.0 == 48_000)
    #expect(asked.format.rawWords.7 == 0xFEED)

    // The hardware cannot: the client's call fails and the stream keeps
    // its ring.
    try tessera.streamRefuse(stream.device, error: .formatUnsupported)
    let refusedCompletion = try #require(kernel.take())
    #expect(refusedCompletion.key == 1)
    #expect(refusedCompletion.error?.code == .formatUnsupported)
    #expect(try tessera.streamInfo(stream.client).bufferCount == 2)
    _ = try tessera.streamBuffer(stream.client, index: 1)
    #expect(refusal { _ = try tessera.streamBuffer(stream.client, index: 2) } == .outOfRange)
    // Nothing is pending now.
    #expect(refusal { try tessera.streamRefuse(stream.device, error: .deviceBusy) } == .badState)

    // The second time the device takes it, with a new ring.
    try tessera.streamReconfigure(stream.client, descriptor: wanted, port: kernel.port, key: 2)
    guard case .reconfigure? = try tessera.streamNext(stream.device) else {
      Issue.record("the device was not asked a second time")
      return
    }
    // A ring too small for the slot size is not one.
    let small = kernel.ring(3, bytes: 4096)
    #expect(
      refusal {
        try small.withUnsafeBufferPointer {
          try tessera.streamConfigure(stream.device, descriptor: wanted, buffers: $0)
        }
      } == .invalidArgument)
    let ring = kernel.ring(3, bytes: 8192)
    try ring.withUnsafeBufferPointer {
      try tessera.streamConfigure(stream.device, descriptor: wanted, buffers: $0)
    }
    let done = try #require(kernel.take())
    #expect(done.key == 2)
    #expect(done.error == nil)
    #expect(done.result1 == 8192)
    #expect(done.aux == 3)
    let info = try tessera.streamInfo(stream.client)
    #expect(info.state == .configured)
    #expect(info.bufferCount == 3)
    #expect(info.bufferSize == 8192)
    _ = try tessera.streamBuffer(stream.client, index: 2)

    // What LibTessera can decide from the caller's own memory never enters
    // the kernel: a ring that is not the descriptor's, and "no error".
    let before = tessera.gate.entries
    #expect(
      refusal {
        try ring.withUnsafeBufferPointer {
          try tessera.streamConfigure(
            stream.device, descriptor: descriptor(count: 4, size: 8192), buffers: $0)
        }
      } == .invalidArgument)
    #expect(
      refusal {
        try ring.withUnsafeBufferPointer {
          _ = try tessera.streamCreate(descriptor(count: 2), buffers: $0)
        }
      } == .invalidArgument)
    #expect(refusal { try tessera.streamRefuse(stream.device, error: .ok) } == .invalidArgument)
    #expect(tessera.gate.entries == before)
  }
}

@Test func createTakesOnlyARingItsCallerMayHandOn() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel(streams: 1)
    var tessera = kernel.tessera(isa)
    // Over the stream wire ceiling is a range failure before object or ring
    // evidence is inspected, and it never reaches the kernel's stream space.
    let oversized = kernel.ring(2)
    let entries = tessera.gate.entries
    #expect(
      refusal {
        try oversized.withUnsafeBufferPointer {
          _ = try tessera.streamCreate(
            descriptor(count: 2, size: StreamDescriptor.maximumBufferSize + 1), buffers: $0)
        }
      } == .outOfRange)
    #expect(tessera.gate.entries == entries)
    // One slot is not a ring; the kernel says so.
    let one = kernel.ring(1)
    #expect(
      refusal {
        try one.withUnsafeBufferPointer {
          _ = try tessera.streamCreate(descriptor(count: 1), buffers: $0)
        }
      } == .invalidArgument)
    // A buffer the creator cannot transfer is not its to give a client.
    let kept = [
      kernel.memory(bytes: 4096),
      kernel.memory(bytes: 4096, rights: TarwinRights.read | TarwinRights.map),
    ]
    #expect(
      refusal {
        try kept.withUnsafeBufferPointer {
          _ = try tessera.streamCreate(descriptor(count: 2), buffers: $0)
        }
      } == .accessDenied)
    // A name that is not a Memory object.
    let wrong = [kernel.memory(bytes: 4096), kernel.port]
    #expect(
      refusal {
        try wrong.withUnsafeBufferPointer {
          _ = try tessera.streamCreate(descriptor(count: 2), buffers: $0)
        }
      } == .wrongType)

    // The pool has one stream.
    let stream = try tessera.stream(kernel, count: 2)
    let more = kernel.ring(2)
    #expect(
      refusal {
        try more.withUnsafeBufferPointer {
          _ = try tessera.streamCreate(descriptor(count: 2), buffers: $0)
        }
      } == .outOfMemory)
    // Both ends closed and the grace period over, its record is free again.
    try tessera.handleClose(stream.client)
    try tessera.handleClose(stream.device)
    eventually {
      _ = kernel.reclaim()
      return kernel.streams.pointee.streamCount == 0
    }
    _ = try more.withUnsafeBufferPointer {
      try tessera.streamCreate(descriptor(count: 2), buffers: $0)
    }
  }
}

@Test func aClosedEndIsLearnedByTheOther() throws {
  for isa in everyStreamISA {
    let kernel = StreamKernel()
    var tessera = kernel.tessera(isa)
    let empty = StreamPacket(timestamp: 0, length: 0)

    // The producer goes for good: pending completions finish DeviceLost.
    let lost = try tessera.stream(kernel)
    try tessera.streamEnqueue(lost.client, index: 1, packet: empty, port: kernel.port, key: 7)
    try tessera.handleClose(lost.device)
    let completion = try #require(kernel.take())
    #expect(completion.key == 7)
    #expect(completion.error?.code == .deviceLost)
    #expect(completion.streamSlot == 1)
    #expect(raised(.error, on: lost.client, &tessera))
    #expect(try tessera.streamInfo(lost.client).state == .error)
    #expect(
      refusal { try tessera.streamStart(lost.client, port: .invalid, key: 0) } == .deviceLost)

    // The client goes: its pending completions are cancelled and the
    // device's calls say so once nothing is left.
    let orphan = try tessera.stream(kernel)
    try tessera.streamEnqueue(orphan.client, index: 0, packet: empty, port: kernel.port, key: 8)
    try tessera.handleClose(orphan.client)
    #expect(kernel.take()?.error?.code == .cancelled)
    #expect(raised(.error, on: orphan.device, &tessera))
    #expect(refusal { _ = try tessera.events(orphan.device) } == .peerClosed)
  }
}
