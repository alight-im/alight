import Foundation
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
import XCTest

/// A kernel around the stream space, for one calling thread: a process with
/// a handle table, a completion port, user memory and Memory objects, wired
/// as a kernel wires them (`destroy` and `objectInfo` of a Stream go to the
/// stream space).
final class Host {
  static let userBase: UInt64 = 0x1_0000
  let user: UnsafeMutableRawBufferPointer
  let koids: UnsafeMutablePointer<KoidSource>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let streams: UnsafeMutablePointer<KernelStreamSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  var process: UnsafeMutablePointer<ProcessCallState>!
  let portHeader: UnsafeMutablePointer<ObjectHeader>
  var port: CompletionPort
  /// Memory objects by koid: their length, and whether they still exist.
  var memoryBytes: [UInt64: UInt64] = [:]
  var destroyedMemories = 0
  var signalChanges = 0
  var clock: UInt64 = 1000
  /// What the Devices service was handed.
  var forwarded: [(number: UInt64, words: [UInt64], stream: UInt64, port: UInt64)] = []
  var serviceAnswer = StreamOutcome.submitted
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  static let wide = JobLimits(
    processes: 1 << 20, threadsPerProcess: 4096, handlesPerProcess: 1 << 20, footprint: .max,
    cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0,
    killOnClose: false)

  init(
    streams count: Int = 4, handles: Int = 256, userBytes: Int = 1 << 16, portSlots: Int = 64,
    rootLimits: JobLimits = Host.wide
  ) {
    user = .allocate(byteCount: userBytes, alignment: 8)
    user.initializeMemory(as: UInt8.self, repeating: 0)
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
    let packets = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: portSlots)
    packets.initialize(repeating: PortSlot())
    port = CompletionPort(storage: packets)!
    storage.append(UnsafeMutableRawPointer(packets.baseAddress!))
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, 2)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, 2)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, 2), eventHeaders: slab(ObjectHeader.self, 4),
        eventRecords: slab(EventEndpoints.self, 2), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, 2), pinIndex: slab(Int.self, 16))!)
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
        space: UnsafePointer(space), rootLimits: rootLimits, jobNodes: nodes,
        jobMembers: members, jobSlots: slab(JobSlot.self, 4),
        jobHeaders: slab(ObjectHeader.self, 4), jobOfNode: slab(Int.self, 2),
        processSlots: slab(ProcessSlot.self, 4), processHeaders: slab(ObjectHeader.self, 4),
        processStates: slab(ProcessCallState.self, 4), processOfMember: slab(Int.self, 2))!)
    space.pointee.bind(tasks: tasks)
    let threads = slab(ThreadSlot.self, 2)
    threads.initialize(repeating: ThreadSlot())
    process = tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads, cells: slab(HandleCell.self, handles), salt: 5,
      machine: Machine(host: self))!
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    user.deallocate()
  }

  func context() -> KernelStreamContext<Machine> {
    var machine = Machine(host: self)
    machine.caller = process
    return KernelStreamContext(
      calls: KernelCallContext(space: UnsafePointer(space), process: process, machine: machine),
      streams: UnsafePointer(streams))
  }

  /// A Memory object of `bytes` bytes, with the creator's reference.
  func memory(bytes: UInt64) -> UnsafePointer<ObjectHeader> {
    let header = slab(ObjectHeader.self, 1).baseAddress!
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.read | TarwinRights.write | TarwinRights.map
          | TarwinRights.transfer | TarwinRights.duplicate | TarwinRights.inspect)!)
    memoryBytes[header.pointee.koid] = bytes
    return UnsafePointer(header)
  }

  /// Streams the pool took back.
  func reclaim() -> Int { streams.pointee.reclaim(machine: Machine(host: self)) }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= Host.userBase,
        address - Host.userBase + bytes <= UInt64(host.user.count)
      else { return nil }
      return Int(address - Host.userBase)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { host.user.load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      host.user.storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map { host.user.loadUnaligned(fromByteOffset: $0, as: UInt64.self) }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      host.user.storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
    func load() -> UInt64? { nil }
  }

  struct Ports: IoPorts, ~Copyable {
    let host: Host
    mutating func retainPort(_ koid: UInt64) -> Bool { koid == host.portHeader.pointee.koid }
    mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
      visit(&host.port)
    }
    mutating func releasePort(_ koid: UInt64) {}
    mutating func wakePort(_ koid: UInt64, count: Int) {}
  }

  struct Machine: StreamCallMachine {
    let host: Host
    /// The process the calling thread runs in, which a kernel's machine
    /// reads from its CPU's current thread.
    var caller: UnsafeMutablePointer<ProcessCallState>? = nil
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    var cpuSlot: Int { 0 }
    var threadSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { host.clock }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {}
    func park(_ ticket: SleepTicket) -> WaitEnd { .timeout }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.streams.pointee.destroy(header, machine: self) { return }
      if header.pointee.kind == TarwinKind.memory { host.destroyedMemories += 1 }
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      if let caller,
        let outcome = host.tasks.pointee.objectInfo(
          object, version: version, address: address, bytesAvailable: bytesAvailable,
          caller: caller, machine: self)
      {
        return outcome
      }
      return host.streams.pointee.info(
        object, version: version, address: address, bytesAvailable: bytesAvailable, machine: self)
        ?? .unsupported
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) { host.signalChanges += 1 }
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

    // The stream half.
    func ports() -> Ports { Ports(host: host) }
    func streamBuffer(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> Bool {
      (host.memoryBytes[memory.pointee.koid] ?? 0) >= bytes
    }
    func forwardStream(
      number: UInt64, words: UnsafeBufferPointer<UInt64>, process: UInt64, stream: UInt64,
      port: UInt64
    ) -> StreamOutcome {
      host.forwarded.append((number, Array(words), stream, port))
      return host.serviceAnswer
    }
  }
}

/// What a completion carried.
struct Completion: Equatable {
  var key: UInt64
  var kind: UInt32
  var error: UInt32
  var result0: UInt64
  var result1: UInt64
  var aux: UInt64
  var detail: UInt64
}

/// The device classes of LibTessera §16.1 the tests use.
enum Device {
  static let audioInput: UInt64 = 1
  static let audioOutput: UInt64 = 2
}

/// What `Stream.next` wrote.
struct Event: Equatable {
  var kind: UInt32
  var slot: Int
  var words: [UInt64]
}

/// One process's calls: the providers a kernel dispatches to, over the
/// stream context. It plays both the service holding the device end and the
/// application holding the client end.
struct Caller {
  let host: Host
  var client: StreamCalls<KernelStreamContext<Host.Machine>>
  var device: StreamDeviceCalls<Host.Machine>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>
  var properties: ObjectPropertyCalls<KernelCallContext<Host.Machine>>
  var port: UInt64 = 0
  var key: UInt64 = 100

  init(_ host: Host) {
    self.host = host
    let context = host.context()
    client = StreamCalls(context: context)
    device = StreamDeviceCalls(context: context)
    handles = HandleCalls(context: context.calls)
    properties = ObjectPropertyCalls(context: context.calls)
    port = install(UnsafePointer(host.portHeader), rights: TarwinRights.read | TarwinRights.write)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    handles.context.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  /// The object a name stands for (the tests read its signals).
  mutating func header(_ name: UInt64) -> UnsafePointer<ObjectHeader>? {
    handles.context.withRead { reader, lifecycle -> UnsafePointer<ObjectHeader>? in
      switch reader.pinWithinEpoch(name, kind: TarwinKind.stream, need: 0) {
      case .found(let grant):
        let header = grant.header
        _ = grant.drop { lifecycle.retire($0) }
        return header
      default: return nil
      }
    }
  }
  /// Whether `name` is a handle to an object of `kind` with every right in
  /// `need`.
  mutating func holds(_ name: UInt64, _ kind: UInt32, _ need: UInt64) -> Bool {
    handles.context.withRead { reader, lifecycle -> Bool in
      switch reader.pinWithinEpoch(name, kind: kind, need: need) {
      case .found(let grant):
        _ = grant.drop { lifecycle.retire($0) }
        return true
      default: return false
      }
    }
  }
  mutating func signals(_ name: UInt64) -> UInt32 { header(name)?.pointee.signals ?? 0 }

  func put(_ words: [UInt64], at offset: Int) -> UInt64 {
    for (index, word) in words.enumerated() {
      host.user.storeBytes(of: word, toByteOffset: offset + index * 8, as: UInt64.self)
    }
    return Host.userBase + UInt64(offset)
  }
  func words(at offset: Int, _ count: Int) -> [UInt64] {
    (0..<count).map { host.user.load(fromByteOffset: offset + $0 * 8, as: UInt64.self) }
  }
  func address(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }

  /// A `StreamDescriptor` in user memory.
  func descriptor(
    class deviceClass: UInt64, count: UInt64, size: UInt64, flags: UInt64 = 0, deviceId: UInt64 = 7,
    at offset: Int = 0
  ) -> UInt64 {
    put([deviceClass, deviceId, count | size << 32, flags] + [UInt64](repeating: 0, count: 8), at: offset)
  }

  /// Memory handles for a ring, their names written to user memory.
  mutating func ring(
    count: Int, bytes: UInt64, rights: UInt64? = nil, at offset: Int = 256
  ) -> (address: UInt64, names: [UInt64], headers: [UnsafePointer<ObjectHeader>]) {
    var names: [UInt64] = []
    var headers: [UnsafePointer<ObjectHeader>] = []
    for _ in 0..<count {
      let header = host.memory(bytes: bytes)
      headers.append(header)
      names.append(
        install(
          header,
          rights: rights
            ?? (TarwinRights.read | TarwinRights.write | TarwinRights.map | TarwinRights.transfer)))
      // The handle keeps the object now, as after `Memory.create`.
      _ = header.pointee.release()
    }
    return (put(names, at: offset), names, headers)
  }

  /// Create a stream; answers the device end's name and the client end's.
  mutating func stream(
    class deviceClass: UInt64 = Device.audioInput, count: Int = 4, size: UInt64 = 4096
  ) -> (device: UInt64, client: UInt64, ring: [UInt64]) {
    let ring = ring(count: count, bytes: size)
    let result = call(
      TarwinCall.streamCreate,
      [descriptor(class: deviceClass, count: UInt64(count), size: size), ring.address])
    XCTAssertEqual(result.status, 0)
    return (result.first, result.second, ring.names)
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { words in
      if device.argumentCount(for: number) != nil {
        return device.invoke(number: number, words: words)
      }
      if client.argumentCount(for: number) != nil {
        return client.invoke(number: number, words: words)
      }
      if properties.argumentCount(for: number) != nil {
        return properties.invoke(number: number, words: words)
      }
      return handles.invoke(number: number, words: words)
    }
  }

  /// The error code of a call's status, zero for success.
  mutating func code(_ number: UInt64, _ arguments: [UInt64]) -> UInt32 {
    UInt32(truncatingIfNeeded: call(number, arguments).status)
  }

  func take() -> Completion? {
    host.port.take().map {
      Completion(
        key: $0.key, kind: $0.kind, error: $0.error, result0: $0.result0, result1: $0.result1,
        aux: $0.aux, detail: $0.detail)
    }
  }

  /// `Stream.enqueue` of `slot`; answers the key its completion will carry.
  @discardableResult
  mutating func enqueue(
    _ stream: UInt64, _ slot: UInt64, timestamp: UInt64 = 0, length: UInt64 = 0,
    file: StaticString = #filePath, line: UInt = #line
  ) -> UInt64 {
    key += 1
    let packet = put([timestamp, length, 0, 0], at: 512)
    XCTAssertEqual(
      code(TarwinCall.streamEnqueue, [stream, slot, packet, port, key]), 0, file: file, line: line)
    return key
  }

  /// `Stream.next` of the device end: the event, or nil when there is none.
  mutating func next(_ stream: UInt64) -> Event? {
    let result = call(TarwinCall.streamNext, [stream, address(1024)])
    guard result.status == 0, result.first == 1 else { return nil }
    let words = self.words(at: 1024, 14)
    return Event(
      kind: UInt32(truncatingIfNeeded: words[0]), slot: Int(words[0] >> 32), words: words)
  }

  /// `Stream.complete` of `slot` by the device end.
  mutating func complete(
    _ stream: UInt64, _ slot: UInt64, timestamp: UInt64 = 0, length: UInt64 = 0,
    flags: UInt64 = 0, status: UInt64 = 0
  ) -> UInt32 {
    let packet = put([timestamp, length | (flags << 32), 0, 0], at: 640)
    return code(TarwinCall.streamComplete, [stream, slot, packet, status])
  }

  /// Submit an asynchronous call (its port and key appended) and answer the
  /// key its completion will carry.
  mutating func submit(
    _ number: UInt64, _ arguments: [UInt64], file: StaticString = #filePath, line: UInt = #line
  ) -> UInt64 {
    key += 1
    XCTAssertEqual(code(number, arguments + [port, key]), 0, file: file, line: line)
    return key
  }

  mutating func close(_ name: UInt64) -> Bool {
    call(TarwinCall.handleClose, [name]).status == 0
  }
}

extension Host.Machine: TaskUsageMachine {
  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    ProcessUsage(startTime: 0, cpuTime: 0, residentBytes: 0, mappedBytes: 0)
  }
  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>, of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 { 0 }
  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 { 0 }
}
