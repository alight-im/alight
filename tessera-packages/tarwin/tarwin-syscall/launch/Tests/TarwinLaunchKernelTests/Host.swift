import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// A kernel around the launch space: processes with handle tables, one
/// completion port, user memory, the registered `Launch` resource and
/// objects of any kind, wired as a kernel wires them.
final class Host {
  static let userBase: UInt64 = 0x1_0000
  let user: UnsafeMutableRawBufferPointer
  let koids: UnsafeMutablePointer<KoidSource>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let launches: UnsafeMutablePointer<KernelLaunchSpace>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let portHeader: UnsafeMutablePointer<ObjectHeader>
  var port: CompletionPort
  /// The `Launch` resource and one that is not it.
  var launchResource: UnsafePointer<ObjectHeader>!
  var otherResource: UnsafePointer<ObjectHeader>!
  /// The koids of the objects that were destroyed.
  var destroyed: Set<UInt64> = []
  /// Processes without `tessera.process.launch`.
  var unentitled: Set<UInt64> = []
  var requestsAnnounced = 0
  var clock: UInt64 = 1000
  /// Test-only concurrency edge: terminate this process from inside the
  /// next user-memory store, reproducing the interleaving in which the
  /// termination walk passes a launch record while `Launch.next` owns it in
  /// the delivering state.
  var terminateOnWrite: UnsafeMutablePointer<ProcessCallState>?
  private var storage: [UnsafeMutableRawPointer] = []

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  init(
    records: Int = 4, perProcess: UInt32 = 2, userBytes: Int = 1 << 16, portSlots: Int = 64
  ) {
    user = .allocate(byteCount: userBytes, alignment: 8)
    user.initializeMemory(as: UInt8.self, repeating: 0)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    launches = .allocate(capacity: 1)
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
    let pool = slab(LaunchRecord.self, records)
    for index in pool.indices { pool.initializeElement(at: index, to: LaunchRecord()) }
    let cells = records * KernelLaunchSpace.handlesPerRequest
    launches.initialize(
      to: KernelLaunchSpace(
        records: pool, grants: slab(ObjectGrant.self, cells), words: slab(UInt64.self, cells * 2),
        perProcess: perProcess)!)
    let limits = JobLimits(
      processes: 1 << 20, threadsPerProcess: 4096, handlesPerProcess: 1 << 20, footprint: .max,
      cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0,
      killOnClose: false)
    let nodes = slab(JobNode.self, 2)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, 8)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: limits, jobNodes: nodes,
        jobMembers: members, jobSlots: slab(JobSlot.self, 4),
        jobHeaders: slab(ObjectHeader.self, 4), jobOfNode: slab(Int.self, 2),
        processSlots: slab(ProcessSlot.self, 16), processHeaders: slab(ObjectHeader.self, 16),
        processStates: slab(ProcessCallState.self, 16), processOfMember: slab(Int.self, 8))!)
    space.pointee.bind(tasks: tasks)

    let slots = slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    let directory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    directory.initialize(to: ResourceDirectory(slots: slots)!)
    launchResource = make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    otherResource = make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    precondition(directory.pointee.register(launchResource.pointee, kind: .launch) == .created)
    precondition(directory.pointee.register(otherResource.pointee, kind: .power) == .created)
    directory.pointee.seal()
    tasks.pointee.bind(resources: UnsafePointer(directory))
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    user.deallocate()
  }

  /// A process in the root job with room for `handles` handles.
  func process(handles: Int = 64) -> UnsafeMutablePointer<ProcessCallState> {
    let threads = slab(ThreadSlot.self, 2)
    threads.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads, cells: slab(HandleCell.self, handles), salt: 5,
      machine: Machine(host: self))!
  }

  /// An object of `kind`, with the creator's reference.
  func make(_ kind: UInt32, rights: UInt64 = TarwinRights.genericMask) -> UnsafePointer<ObjectHeader> {
    let header = slab(ObjectHeader.self, 1).baseAddress!
    header.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: 1, kind: kind, maximumRights: rights)!)
    return UnsafePointer(header)
  }

  func context(_ process: UnsafeMutablePointer<ProcessCallState>) -> KernelLaunchContext<Machine> {
    KernelLaunchContext(
      calls: KernelCallContext(
        space: UnsafePointer(space), process: process, machine: Machine(host: self)),
      tasks: tasks, launches: launches)
  }

  func end(_ process: UnsafeMutablePointer<ProcessCallState>) {
    // The composition shape a kernel uses: the machine the task space calls
    // is the launch-aware termination adapter over the machine that serves
    // the calls.
    let machine = LaunchTerminationMachine(
      base: Machine(host: self), space: UnsafePointer(space), tasks: tasks, launches: launches)
    tasks.pointee.terminate(process, cause: TaskExit(.killed, code: 0), machine: machine)
  }

  func take() -> Completion? {
    port.take().map {
      Completion(
        key: $0.key, kind: $0.kind, error: $0.error, result0: $0.result0, result1: $0.result1,
        aux: $0.aux)
    }
  }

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
      if let process = host.terminateOnWrite {
        host.terminateOnWrite = nil
        host.end(process)
      }
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map { host.user.loadUnaligned(fromByteOffset: $0, as: UInt64.self) }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      host.user.storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      if let process = host.terminateOnWrite {
        host.terminateOnWrite = nil
        host.end(process)
      }
      return true
    }
  }

  struct Word: PinnedWaitWord {
    var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
    func load() -> UInt64? { nil }
  }

  struct Ports: IoPorts {
    let host: Host
    mutating func retainPort(_ koid: UInt64) -> Bool { koid == host.portHeader.pointee.koid }
    mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
      visit(&host.port)
    }
    mutating func releasePort(_ koid: UInt64) {}
    mutating func wakePort(_ koid: UInt64, count: Int) {}
  }

  struct Machine: LaunchCallMachine {
    let host: Host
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
      host.destroyed.insert(header.pointee.koid)
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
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

    // The launch half.
    func ports() -> Ports { Ports(host: host) }
    func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
      !host.unentitled.contains(process.pointee.koid)
    }
    func launchRequested() { host.requestsAnnounced += 1 }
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
}

/// What `Launch.next` wrote.
struct Request {
  var id: UInt64
  var parent: UInt64
  var job: UInt64
  var flags: UInt32
  var stackSize: UInt64
  var name: String
  var entries: [(tag: UInt32, rights: UInt32, handle: UInt64)]
  func handle(tag: UInt32) -> UInt64? { entries.first { $0.tag == tag }?.handle }
}

/// One process's calls: the providers a kernel dispatches to, over the
/// launch context. Each caller uses its own part of user memory.
struct Caller {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var launch: ProcessLaunchCalls<KernelLaunchContext<Host.Machine>>
  var service: LaunchServiceCalls<Host.Machine>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>
  /// Where in user memory this caller's records start.
  let memory: Int
  var port: UInt64 = 0
  var key: UInt64 = 100

  init(_ host: Host, handles count: Int = 64, memory: Int = 0) {
    self.host = host
    self.memory = memory
    process = host.process(handles: count)
    let context = host.context(process)
    launch = ProcessLaunchCalls(context: context)
    service = LaunchServiceCalls(context: context)
    handles = HandleCalls(context: context.calls)
    port = install(UnsafePointer(host.portHeader), rights: TarwinRights.read | TarwinRights.write)
  }

  /// A handle to `header`; the object is the handle's from now on when
  /// `owned` (as after a create call).
  mutating func install(
    _ header: UnsafePointer<ObjectHeader>, rights: UInt64, owned: Bool = false
  ) -> UInt64 {
    let name = handles.context.withWriter { table, _ -> UInt64 in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
    if owned, name != 0 { _ = header.pointee.release() }
    return name
  }

  /// A fresh object of `kind` and this caller's handle to it.
  mutating func object(
    _ kind: UInt32, rights: UInt64 = TarwinRights.read | TarwinRights.write | TarwinRights.transfer
  ) -> (name: UInt64, koid: UInt64) {
    let maximumRights =
      kind == TarwinKind.process ? TarwinObjectRights.processObjectCeiling : TarwinRights.genericMask
    let header = host.make(kind, rights: maximumRights)
    return (install(header, rights: rights, owned: true), header.pointee.koid)
  }

  /// The koid and rights behind `name`, or nil when it names nothing of
  /// `kind`.
  mutating func held(_ name: UInt64, _ kind: UInt32 = 0) -> (koid: UInt64, rights: UInt64)? {
    handles.context.withRead { reader, lifecycle -> (koid: UInt64, rights: UInt64)? in
      switch reader.pinWithinEpoch(name, kind: kind, need: 0) {
      case .found(let grant):
        let found = (grant.header.pointee.koid, grant.rights)
        _ = grant.drop { lifecycle.retire($0) }
        return found
      default: return nil
      }
    }
  }

  /// How many handles the process has.
  mutating func handleCount() -> Int {
    handles.context.withWriter { table, _ in table.count }
  }

  func address(_ offset: Int) -> UInt64 { Host.userBase + UInt64(memory + offset) }
  func put(_ words: [UInt64], at offset: Int) {
    for (index, word) in words.enumerated() {
      host.user.storeBytes(of: word, toByteOffset: memory + offset + index * 8, as: UInt64.self)
    }
  }
  func word(_ offset: Int) -> UInt64 {
    host.user.loadUnaligned(fromByteOffset: memory + offset, as: UInt64.self)
  }

  /// `Process.launch`: the status code, and the key of its completion.
  mutating func launch(
    _ executable: UInt64, name: String = "helper", arguments: UInt64 = 0,
    entries: [(tag: UInt32, rights: UInt32, handle: UInt64)] = [], flags: UInt32 = 0,
    job: UInt64 = 0, stackSize: UInt64 = 0, port: UInt64? = nil
  ) -> (code: UInt32, key: UInt64) {
    let bytes = Array(name.utf8)
    for (index, byte) in bytes.enumerated() {
      host.user.storeBytes(of: byte, toByteOffset: memory + 64 + index, as: UInt8.self)
    }
    var words: [UInt64] = []
    for entry in entries {
      words.append(UInt64(entry.tag) | UInt64(entry.rights) << 32)
      words.append(entry.handle)
    }
    put(words, at: 128)
    put(
      [
        address(64), UInt64(bytes.count), arguments, address(128),
        UInt64(entries.count) | UInt64(flags) << 32, job, stackSize, 0,
      ], at: 0)
    key += 1
    let arguments: [UInt64] = [executable, address(0), port ?? self.port, key]
    let result = arguments.withUnsafeBufferPointer {
      launch.invoke(number: TarwinCall.processLaunch, words: $0)
    }
    return (UInt32(truncatingIfNeeded: result.status), key)
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { service.invoke(number: number, words: $0) }
  }

  /// `Launch.next`: the request, or the call's error code.
  mutating func next(_ resource: UInt64) -> (request: Request?, code: UInt32) {
    let capacity = UInt64(KernelLaunchSpace.maximumRequestBytes)
    let result = call(TarwinCall.launchNext, [resource, address(0), capacity])
    guard result.status == 0, result.first != 0 else {
      return (nil, UInt32(truncatingIfNeeded: result.status))
    }
    let count = Int(word(24) >> 32)
    XCTAssertEqual(result.first, UInt64(128 + count * 16))
    let length = Int(word(40))
    let name = (0..<length).map {
      host.user.load(fromByteOffset: memory + 48 + $0, as: UInt8.self)
    }
    return (
      Request(
        id: word(0), parent: word(8), job: word(16), flags: UInt32(truncatingIfNeeded: word(24)),
        stackSize: word(32), name: String(decoding: name, as: UTF8.self),
        entries: (0..<count).map {
          let first = word(128 + $0 * 16)
          return (
            UInt32(truncatingIfNeeded: first), UInt32(truncatingIfNeeded: first >> 32),
            word(136 + $0 * 16)
          )
        }), 0
    )
  }

  /// `Launch.complete`.
  mutating func complete(
    _ resource: UInt64, _ id: UInt64, status: UInt64 = 0, process: UInt64 = 0, channel: UInt64 = 0
  ) -> CallResult {
    call(TarwinCall.launchComplete, [resource, id, status, process, channel])
  }
}
