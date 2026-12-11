import Foundation
import TRFS
import TRFSKernel
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// Sparse media in host memory.
final class MemoryDisk: TrfsMedia {
  let blocks: UInt64
  var cells = [UInt64: Data]()
  var reads = 0, writes = 0, durableWrites = 0
  var discardAccepted = false
  var discards: [(first: UInt64, count: UInt64)] = []
  init(blocks: UInt64) { self.blocks = blocks }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, dst.count == 4096 else { return false }
    reads += 1
    if let cell = cells[block] {
      cell.copyBytes(to: dst)
    } else {
      dst.initializeMemory(as: UInt8.self, repeating: 0)
    }
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, src.count == 4096 else { return false }
    writes += 1
    cells[block] = Data(src)
    return true
  }
  func flush() -> Bool { true }
  @discardableResult func discard(_ first: UInt64, count: UInt64) -> Bool {
    guard count != 0, first < blocks, count <= blocks - first else { return false }
    discards.append((first: first, count: count))
    return discardAccepted
  }
  func writeDurable(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    durableWrites += 1
    return write(block, from: src)
  }
}

/// The server-mount link the harness mounts with: the in-memory link behind
/// the production watch-event routing adapter a composition uses.
typealias ServerWatchLink = KernelServerWatchLink<MemoryServerLink, CallHost.Machine>

/// A kernel around one mounted volume, for one calling thread: a process
/// with a handle table, a completion port, user memory, memory objects and
/// the file space, wired as a kernel wires them (`destroy` of a Node, File
/// or Watch goes to the file space).
final class CallHost {
  static let userBase: UInt64 = 0x1_0000
  static let volume: UInt64 = 9
  static let mount: UInt64 = 3
  let user: UnsafeMutableRawBufferPointer
  let objects: Host
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let process: UnsafeMutablePointer<ProcessCallState>
  let portHeader: UnsafeMutablePointer<ObjectHeader>
  var port: CompletionPort
  var mounted: KernelMount<MemoryDisk>?
  /// A file-system server's volume, when a test mounted one (`serve`).
  var served: KernelServerMount<ServerWatchLink>?
  var memories: [UInt64: UnsafeMutableRawBufferPointer] = [:]
  var containers: [String: SharedContainerLookup] = [:]
  var paths: [UInt64: String] = [:]
  let memory: UnsafeMutablePointer<KernelFileMemory>
  private(set) var disk: MemoryDisk! = nil
  var diskReads: Int { disk.reads }
  var diskWrites: Int { disk.writes }
  var diskDurableWrites: Int { disk.durableWrites }
  /// What the kernel does when a file call asks for a file memory's changed
  /// pages to be written back: a test with a pager sets it.
  var flushMemory: ((UInt64) -> Bool)?
  var signalChanges = 0
  private var storage: [UnsafeMutableRawPointer] = []
  func keep(_ pointer: UnsafeMutableRawPointer) { storage.append(pointer) }
  /// What the server's link saw, once `serve` mounted one, and the copied
  /// link a composition's watch pump can wait on outside the mount lock.
  var links: MemoryServerLink.State?
  var serverLink: MemoryServerLink?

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
    objects count: Int = 64, handles: Int = 64, userBytes: Int = 1 << 16, portSlots: Int = 16,
    bounce: Int = 8192, blocks: UInt64 = 1 << 16, watches: Int = 4, queueBytes: Int = 256,
    fileSizeLimit: UInt64 = 1 << 30, versions: Int = 8
  ) {
    memory = .allocate(capacity: 1)
    let versionRecords = UnsafeMutableBufferPointer<FileMemoryRecord>.allocate(capacity: versions)
    let versionIndex = UnsafeMutableBufferPointer<Int>.allocate(
      capacity: max(1, versions).nextPowerOfTwo)
    memory.initialize(to: KernelFileMemory(records: versionRecords, index: versionIndex)!)
    user = .allocate(byteCount: userBytes, alignment: 8)
    user.initializeMemory(as: UInt8.self, repeating: 0)
    objects = Host(objects: count, watches: watches, queueBytes: queueBytes)
    tasks = .allocate(capacity: 1)
    portHeader = .allocate(capacity: 1)
    portHeader.initialize(
      to: ObjectHeader(
        source: objects.koids.pointee, ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.read | TarwinRights.write)!)
    let slots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: portSlots)
    slots.initialize(repeating: PortSlot())
    port = CompletionPort(storage: slots)!
    // Stored properties must be set before `self` is used.
    let nodes = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
    nodes.initialize(repeating: JobNode())
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
    members.initialize(repeating: JobMember())
    func make<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    }
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(objects.space), rootLimits: CallHost.wide, jobNodes: nodes,
        jobMembers: members, jobSlots: make(JobSlot.self, 4),
        jobHeaders: make(ObjectHeader.self, 4), jobOfNode: make(Int.self, 2),
        processSlots: make(ProcessSlot.self, 4), processHeaders: make(ObjectHeader.self, 4),
        processStates: make(ProcessCallState.self, 4), processOfMember: make(Int.self, 2))!)
    objects.space.pointee.bind(tasks: tasks)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
    threads.initialize(repeating: ThreadSlot())
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: handles)
    process = tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: threads, cells: cells, salt: 5,
      machine: Idle())!
    storage.append(UnsafeMutableRawPointer(slots.baseAddress!))
    let disk = MemoryDisk(blocks: blocks)
    self.disk = disk
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    storage.append(scratch.baseAddress!)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    precondition(volume.formatBlank())
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: KernelMount<MemoryDisk>.scratchBytes(bounce: bounce), alignment: 16)
    storage.append(bytes.baseAddress!)
    mounted = KernelMount(
      volume: volume, namespace: TrfsNamespace(volume: CallHost.volume, mount: CallHost.mount)!,
      fileSizeLimit: fileSizeLimit, scratch: bytes)!
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    for (_, memory) in memories { memory.deallocate() }
    user.deallocate()
  }

  var files: UnsafeMutablePointer<KernelFileSpace> { objects.files }

  func context() -> KernelFileContext<Machine> {
    KernelFileContext(
      calls: KernelCallContext(
        space: UnsafePointer(objects.space), process: process, machine: Machine(host: self)),
      files: UnsafePointer(objects.files), memory: UnsafePointer(memory))
  }

  /// A Memory object of `bytes` bytes.
  func memory(bytes: Int) -> UnsafePointer<ObjectHeader> {
    let header = slab(ObjectHeader.self, 1).baseAddress!
    header.initialize(
      to: ObjectHeader(
        source: objects.koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.read | TarwinRights.write)!)
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    memories[header.pointee.koid] = buffer
    return UnsafePointer(header)
  }

  struct Copy: UserCopyPrimitive {
    let host: CallHost
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= CallHost.userBase,
        address - CallHost.userBase + bytes <= UInt64(host.user.count)
      else { return nil }
      return Int(address - CallHost.userBase)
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
    let host: CallHost
    mutating func retainPort(_ koid: UInt64) -> Bool { koid == host.portHeader.pointee.koid }
    mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
      visit(&host.port)
    }
    mutating func releasePort(_ koid: UInt64) {}
    mutating func wakePort(_ koid: UInt64, count: Int) {}
  }

  /// The machine of a call that never runs: a process is created with it.
  struct Idle: CallMachine {
    var copy: NoCopy { NoCopy() }
    struct NoCopy: UserCopyPrimitive {
      func loadUserByte(from address: UInt64) -> UInt8? { nil }
      func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
      func loadUserWord(from address: UInt64) -> UInt64? { nil }
      func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool { false }
    }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    var cpuSlot: Int { 0 }
    var threadSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { 0 }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {}
    func park(_ ticket: SleepTicket) -> WaitEnd { .timeout }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {}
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
  }

  struct Machine: FileCallMachine {
    let host: CallHost
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    var cpuSlot: Int { 0 }
    var threadSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {}
    func park(_ ticket: SleepTicket) -> WaitEnd { .timeout }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      var ports = Ports(host: host)
      let now = monotonic()
      _ = host.files.pointee.destroy(header) { reservation, code in
        reservation.finish(at: now, ports: &ports) {
          var packet = PortPacket()
          packet.error = code
          packet.subsystem = 1
          return packet
        }
      }
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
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

    // The file half.
    func ports() -> Ports { Ports(host: host) }
    func withMount<R>(
      volume: UInt64, mount: UInt64, _ body: (inout KernelMount<MemoryDisk>) -> R
    ) -> R? {
      guard volume == CallHost.volume, mount == CallHost.mount, var taken = host.mounted.take()
      else { return nil }
      let result = body(&taken)
      host.mounted = consume taken
      return result
    }
    func withServer<R>(
      volume: UInt64, mount: UInt64, _ body: (inout KernelServerMount<ServerWatchLink>) -> R
    ) -> R? {
      guard volume == MemoryServer.volume, mount == MemoryServer.epoch,
        var taken = host.served.take()
      else { return nil }
      let result = body(&taken)
      host.served = consume taken
      return result
    }
    func flushFileMemory(_ memory: UInt64) -> Bool { host.flushMemory?(memory) ?? true }
    func copyMemory(
      _ memory: UnsafePointer<ObjectHeader>, offset: UInt64, bytes: UnsafeMutableRawBufferPointer,
      store: Bool
    ) -> Bool {
      guard let buffer = host.memories[memory.pointee.koid],
        offset <= UInt64(buffer.count), UInt64(bytes.count) <= UInt64(buffer.count) - offset
      else { return false }
      let span = UnsafeMutableRawBufferPointer(rebasing: buffer[Int(offset)..<Int(offset) + bytes.count])
      if store {
        span.copyMemory(from: UnsafeRawBufferPointer(bytes))
      } else {
        bytes.copyMemory(from: UnsafeRawBufferPointer(span))
      }
      return true
    }
    func sharedContainer(id: UnsafeRawBufferPointer, process: UInt64) -> SharedContainerLookup {
      host.containers[String(decoding: id, as: UTF8.self)] ?? .notFound
    }
    func displayPath(
      volume: UInt64, mount: UInt64, object: UInt64, into out: UnsafeMutableRawBufferPointer
    ) -> Int? {
      guard let path = host.paths[object] else { return nil }
      out.copyBytes(from: path.utf8)
      return path.utf8.count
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
}

/// One process's calls: the providers a kernel dispatches to, over the file
/// context, with the handles a launcher would have installed.
struct Caller {
  let host: CallHost
  var namespace: NamespaceCalls<KernelFileContext<CallHost.Machine>>
  var io: FileIoCalls<KernelFileContext<CallHost.Machine>>
  var handles: HandleCalls<KernelCallContext<CallHost.Machine>>
  var port: UInt64 = 0
  var resource: UInt64 = 0
  var key: UInt64 = 100

  init(_ host: CallHost) {
    self.host = host
    let context = host.context()
    namespace = NamespaceCalls(context: context)
    io = FileIoCalls(context: context)
    handles = HandleCalls(context: context.calls)
    port = install(UnsafePointer(host.portHeader), rights: TarwinRights.read | TarwinRights.write)
    resource = install(
      UnsafePointer(host.objects.namespace), rights: ResourceDirectory.maximumRights)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    namespace.context.calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  /// The header a File handle names, as the memory calls pin it for a map.
  mutating func header(of file: UInt64) -> UnsafePointer<ObjectHeader> {
    namespace.context.calls.withRead { reader, lifecycle in
      guard case .found(let grant) = reader.pinWithinEpoch(file, kind: TarwinKind.file, need: 0)
      else { preconditionFailure("not a File handle") }
      let header = grant.header
      grant.drop { lifecycle.retire($0) }
      return header
    }
  }

  /// The root Node of the mount, as the Namespace service gets it.
  mutating func root(rights: UInt64 = KernelFileSpace.nodeMaximumRights) -> UInt64 {
    namespace.context.mintRoot(
      resource: resource, volume: CallHost.volume, mount: CallHost.mount, rights: rights
    ).first
  }

  /// Put bytes in user memory at `offset` and answer their address.
  func put(_ bytes: [UInt8], at offset: Int) -> UInt64 {
    host.user.baseAddress!.advanced(by: offset).copyMemory(from: bytes, byteCount: bytes.count)
    return CallHost.userBase + UInt64(offset)
  }
  func put(_ text: String, at offset: Int) -> UInt64 { put(Array(text.utf8), at: offset) }
  func bytes(at offset: Int, _ count: Int) -> [UInt8] {
    Array(UnsafeRawBufferPointer(rebasing: host.user[offset..<offset + count]))
  }
  func address(_ offset: Int) -> UInt64 { CallHost.userBase + UInt64(offset) }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { words in
      if namespace.argumentCount(for: number) != nil {
        return namespace.invoke(number: number, words: words)
      }
      if io.argumentCount(for: number) != nil { return io.invoke(number: number, words: words) }
      return handles.invoke(number: number, words: words)
    }
  }

  func take() -> Completion? {
    host.port.take().map {
      Completion(
        key: $0.key, kind: $0.kind, error: $0.error, result0: $0.result0, result1: $0.result1)
    }
  }

  /// Submit an asynchronous call (its port and key appended) and take its
  /// completion.
  mutating func submit(
    _ number: UInt64, _ arguments: [UInt64], file: StaticString = #filePath, line: UInt = #line
  ) -> Completion {
    key += 1
    let status = call(number, arguments + [port, key]).status
    XCTAssertEqual(status, 0, "submission refused", file: file, line: line)
    guard status == 0, let done = take() else {
      return Completion(key: 0, kind: 0, error: .max, result0: 0, result1: 0)
    }
    XCTAssertEqual(done.key, key, file: file, line: line)
    return done
  }

  mutating func close(_ name: UInt64) -> Bool {
    call(TarwinCall.handleClose, [name]).status == 0
  }
}

extension Int {
  var nextPowerOfTwo: Int {
    var value = 1
    while value < self { value <<= 1 }
    return value
  }
}
