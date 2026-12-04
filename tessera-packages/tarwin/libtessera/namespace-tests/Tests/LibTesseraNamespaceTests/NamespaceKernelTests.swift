import Foundation
import LibTesseraNative
import LibTesseraTarwin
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
import Testing

// Section 31 row "Namespace" against the kernel's own `Node`, `File` and
// `Watch` objects over a mounted TRFS volume (section 20.4): the file space
// (`KernelFileSpace`), the file context (`KernelFileContext`) and the volume
// are the kernel's, reached through the entry dispatcher and the providers
// for the namespace calls (`NamespaceCalls`) and the file calls
// (`FileIoCalls`). The test supplies what no kernel composition links to the
// file space yet: the media (host memory), the completion port's queue, the
// bytes of a Memory object, and the Namespace service's answers for shared
// containers and display paths.

/// Sparse media in host memory.
final class NamespaceDisk: TrfsMedia {
  let blocks: UInt64
  var cells = [UInt64: Data]()
  init(blocks: UInt64) { self.blocks = blocks }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, dst.count == 4096 else { return false }
    if let cell = cells[block] {
      cell.copyBytes(to: dst)
    } else {
      dst.initializeMemory(as: UInt8.self, repeating: 0)
    }
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, src.count == 4096 else { return false }
    cells[block] = Data(src)
    return true
  }
  func flush() -> Bool { true }
}

/// No file-system server is mounted here.
struct NoServerLink: FsServerLink {
  func grant(_ share: FsShare) -> Bool { false }
  func revoke(input: UInt64, output: UInt64) -> Bool { true }
  func notify() {}
  func wait() -> Bool { false }
}

/// A kernel around one mounted TRFS volume for one process.
final class NamespaceKernel {
  static let volume: UInt64 = 9
  static let mount: UInt64 = 3
  let koids: UnsafeMutablePointer<KoidSource>
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let namespaceResource: UnsafeMutablePointer<ObjectHeader>
  let files: UnsafeMutablePointer<KernelFileSpace>
  let fileMemory: UnsafeMutablePointer<KernelFileMemory>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  var process: UnsafeMutablePointer<ProcessCallState>!
  let portHeader: UnsafeMutablePointer<ObjectHeader>
  var queue: CompletionPort
  var mounted: KernelMount<NamespaceDisk>?
  /// The completion port, as the process names it.
  var port = Handle.invalid
  /// The key of the last asynchronous call.
  var key: UInt64 = 100
  /// Memory objects by koid: their bytes.
  var memories: [UInt64: UnsafeMutableRawBufferPointer] = [:]
  /// What the Namespace service told the kernel.
  var containers: [String: SharedContainerLookup] = [:]
  var paths: [UInt64: String] = [:]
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

  init(objects: Int = 64, watches: Int = 4, queueBytes: Int = 1024, bounce: Int = 8192) {
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    resources = .allocate(capacity: 1)
    namespaceResource = .allocate(capacity: 1)
    files = .allocate(capacity: 1)
    fileMemory = .allocate(capacity: 1)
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
    let kinds = slab(ResourceSlot.self, 16)
    kinds.initialize(repeating: ResourceSlot())
    resources.initialize(to: ResourceDirectory(slots: kinds)!)
    namespaceResource.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
        maximumRights: ResourceDirectory.maximumRights)!)
    precondition(resources.pointee.register(namespaceResource.pointee, kind: .namespace) == .created)
    resources.pointee.seal()
    func buckets(_ entries: Int) -> Int {
      var count = 1
      while count < entries * 2 { count *= 2 }
      return count
    }
    let lockFiles = 4
    let waiters = 4
    files.initialize(
      to: KernelFileSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources),
        objectRecords: slab(FileObjectRecord.self, objects),
        objectHeaders: slab(ObjectHeader.self, objects),
        objectIndex: slab(Int.self, buckets(objects)),
        lockSlots: slab(FileLockSlot.self, lockFiles), lockIndex: slab(Int.self, buckets(lockFiles)),
        lockSegments: slab(TrfsLockSegment.self, lockFiles * 8),
        lockWaiters: slab(TrfsLockWaiter.self, lockFiles * waiters),
        lockPending: slab(FileLockPending.self, lockFiles * waiters),
        watchSlots: slab(FileWatchSlot.self, watches), watchIndex: slab(Int.self, buckets(watches)),
        watchBytes: slab(UInt8.self, watches * queueBytes * 2))!)
    fileMemory.initialize(
      to: KernelFileMemory(records: slab(FileMemoryRecord.self, 8), index: slab(Int.self, 8))!)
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

    let disk = NamespaceDisk(blocks: 1 << 16)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    storage.append(scratch.baseAddress!)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    precondition(volume.formatBlank())
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: KernelMount<NamespaceDisk>.scratchBytes(bounce: bounce), alignment: 16)
    storage.append(bytes.baseAddress!)
    mounted = KernelMount(
      volume: volume, namespace: TrfsNamespace(volume: Self.volume, mount: Self.mount)!,
      fileSizeLimit: 1 << 30, scratch: bytes)!
  }

  deinit {
    mounted = nil
    for pointer in storage { pointer.deallocate() }
    for (_, memory) in memories { memory.deallocate() }
    for pointer in [
      UnsafeMutableRawPointer(space), UnsafeMutableRawPointer(resources),
      UnsafeMutableRawPointer(namespaceResource), UnsafeMutableRawPointer(files),
      UnsafeMutableRawPointer(fileMemory), UnsafeMutableRawPointer(tasks),
      UnsafeMutableRawPointer(koids), UnsafeMutableRawPointer(portHeader),
    ] { pointer.deallocate() }
  }

  func calls(objectWait: Bool = false) -> KernelCallContext<Machine> {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(kernel: self, objectWait: objectWait))
  }

  func context(objectWait: Bool = false) -> KernelFileContext<Machine> {
    KernelFileContext(
      calls: calls(objectWait: objectWait), files: UnsafePointer(files),
      memory: UnsafePointer(fileMemory))
  }

  func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> Handle {
    var context = calls()
    return Handle(
      raw: context.withWriter { table, _ in
        guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
        return name
      })
  }

  /// The root Node of the mount, as the holder of the `Namespace` resource
  /// mints it (section 20.4).
  func root(rights: Rights? = nil) -> Handle {
    let resource = install(
      UnsafePointer(namespaceResource), rights: ResourceDirectory.maximumRights)
    var context = context()
    return Handle(
      raw: context.mintRoot(
        resource: resource.raw, volume: Self.volume, mount: Self.mount,
        rights: rights?.rawValue ?? KernelFileSpace.nodeMaximumRights
      ).first)
  }

  /// A Memory object of `bytes` bytes held by the process.
  func memory(bytes: Int) -> (handle: Handle, bytes: UnsafeMutableRawBufferPointer) {
    let header = slab(ObjectHeader.self, 1).baseAddress!
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.read | TarwinRights.write)!)
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    memories[header.pointee.koid] = buffer
    return (install(UnsafePointer(header), rights: TarwinRights.read | TarwinRights.write), buffer)
  }

  func tessera(_ isa: CallISA) -> LibTessera<NamespaceGate> {
    LibTessera(gate: NamespaceGate(kernel: self, isa: isa))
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
    let kernel: NamespaceKernel
    mutating func retainPort(_ koid: UInt64) -> Bool { koid == kernel.portHeader.pointee.koid }
    mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
      visit(&kernel.queue)
    }
    mutating func releasePort(_ koid: UInt64) {}
    mutating func wakePort(_ koid: UInt64, count: Int) {}
  }

  struct Machine: FileCallMachine {
    let kernel: NamespaceKernel
    let objectWait: Bool
    var copy: HostCopy { HostCopy() }
    var userRange: Range<UInt64> { 4096..<(1 << 47) }
    var cpuSlot: Int { 0 }
    var threadSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (HostWord) -> R) -> R?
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
    /// A Node, File or Watch goes back to the file space; the lock waits of
    /// a closed File complete as the space says.
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      var ports = Ports(kernel: kernel)
      let now = monotonic()
      _ = kernel.files.pointee.destroy(header) { reservation, code in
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

    // The file half.
    func ports() -> Ports { Ports(kernel: kernel) }
    func withMount<R>(
      volume: UInt64, mount: UInt64, _ body: (inout KernelMount<NamespaceDisk>) -> R
    ) -> R? {
      guard volume == NamespaceKernel.volume, mount == NamespaceKernel.mount,
        var taken = kernel.mounted.take()
      else { return nil }
      let result = body(&taken)
      kernel.mounted = consume taken
      return result
    }
    func withServer<R>(
      volume: UInt64, mount: UInt64, _ body: (inout KernelServerMount<NoServerLink>) -> R
    ) -> R? { nil }
    func flushFileMemory(_ memory: UInt64) -> Bool { true }
    /// The Memory owner's half: the object's bytes.
    func copyMemory(
      _ memory: UnsafePointer<ObjectHeader>, offset: UInt64, bytes: UnsafeMutableRawBufferPointer,
      store: Bool
    ) -> Bool {
      guard let buffer = kernel.memories[memory.pointee.koid], offset <= UInt64(buffer.count),
        UInt64(bytes.count) <= UInt64(buffer.count) - offset
      else { return false }
      let span = UnsafeMutableRawBufferPointer(
        rebasing: buffer[Int(offset)..<Int(offset) + bytes.count])
      if store {
        span.copyMemory(from: UnsafeRawBufferPointer(bytes))
      } else {
        bytes.copyMemory(from: UnsafeRawBufferPointer(span))
      }
      return true
    }
    func sharedContainer(id: UnsafeRawBufferPointer, process: UInt64) -> SharedContainerLookup {
      kernel.containers[String(decoding: id, as: UTF8.self)] ?? .notFound
    }
    func displayPath(
      volume: UInt64, mount: UInt64, object: UInt64, into out: UnsafeMutableRawBufferPointer
    ) -> Int? {
      guard let path = kernel.paths[object], path.utf8.count <= out.count else { return nil }
      out.copyBytes(from: path.utf8)
      return path.utf8.count
    }
  }
}

/// The trap: the entry dispatcher in front of the namespace and file
/// providers and the handle and wait providers.
struct NamespaceGate: NativeGate {
  let kernel: NamespaceKernel
  let isa: CallISA
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    let wait = number == TarwinSyscall.TarwinCall.objectWait
    let objects = kernel.calls(objectWait: wait)
    let files = kernel.context(objectWait: wait)
    // The namespace and file calls with more words than the ISA has argument
    // registers pass an argument block, copied in by the composition.
    let range = objects.machine.userRange
    var provider = CallProviderRouter(
      first: UserCopyProvider(
        domain: NamespaceCalls(context: files), primitive: HostCopy(), userRange: range),
      second: CallProviderRouter(
        first: UserCopyProvider(
          domain: FileIoCalls(context: files), primitive: HostCopy(), userRange: range),
        second: CallProviderRouter(
          first: HandleCalls(context: objects), second: ObjectWaitCalls(context: objects))))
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

private var everyNamespaceISA: [CallISA] { [.aarch64, .x64, .rv64] }

private struct NoCompletion: Error {}

/// A name's bytes for the length of `body`.
private func named<R>(_ text: String, _ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
  var copy = Array(text.utf8)
  if copy.isEmpty { copy.reserveCapacity(1) }
  return try copy.withUnsafeBytes(body)
}

extension LibTessera where G == NamespaceGate {
  private var kernel: NamespaceKernel { gate.kernel }

  /// The completion of the asynchronous call `body` makes with the port and
  /// key it is given: its error thrown, or the record.
  fileprivate mutating func finish(
    _ body: (inout LibTessera<NamespaceGate>, Handle, UInt64) throws -> Void
  ) throws -> Completion {
    let kernel = self.kernel
    kernel.key += 1
    try body(&self, kernel.port, kernel.key)
    guard let done = kernel.take() else { throw NoCompletion() }
    #expect(done.key == kernel.key)
    return try done.get()
  }

  fileprivate mutating func create(
    _ directory: Handle, _ name: String, _ kind: CreateKind = .file,
    options: CreateOptions = [], rights: Rights = .same
  ) throws -> Handle {
    try named(name) { name in
      let done = try finish { tessera, port, key in
        try tessera.nodeCreate(
          directory: directory, name: name, kind: kind, options: options, rights: rights,
          port: port, key: key)
      }
      #expect(done.kind == .namespace)
      return Handle(raw: done.result0)
    }
  }

  fileprivate mutating func lookup(_ base: Handle, _ path: String, rights: Rights = .same) throws
    -> Handle
  {
    try named(path) { path in
      let done = try finish { tessera, port, key in
        try tessera.nodeLookup(base: base, path: path, rights: rights, port: port, key: key)
      }
      return Handle(raw: done.result0)
    }
  }

  fileprivate mutating func info(_ node: Handle) throws -> NodeInfo {
    var record = [UInt8](repeating: 0, count: NodeInfo.byteCount)
    return try record.withUnsafeMutableBytes { out in
      _ = try finish { tessera, port, key in
        try tessera.nodeInfo(node, out: out, port: port, key: key)
      }
      return NodeInfo(wire: UnsafeRawBufferPointer(out))
    }
  }

  fileprivate mutating func open(_ node: Handle, _ mode: OpenMode) throws -> Handle {
    let done = try finish { tessera, port, key in
      try tessera.fileOpen(node, mode: mode, port: port, key: key)
    }
    return Handle(raw: done.result0)
  }

  /// Write `pieces` as one gather list; the bytes written.
  fileprivate mutating func write(_ file: Handle, _ pieces: [[UInt8]], at offset: UInt64) throws
    -> Int
  {
    let stores = pieces.map { piece -> UnsafeMutableRawBufferPointer in
      let store = UnsafeMutableRawBufferPointer.allocate(byteCount: max(piece.count, 1), alignment: 8)
      store.copyBytes(from: piece)
      return store
    }
    defer { for store in stores { store.deallocate() } }
    let list = zip(stores, pieces).map { store, piece in
      Buffer(UnsafeRawBufferPointer(rebasing: store[0..<piece.count]))
    }
    let done = try list.withUnsafeBufferPointer { list in
      try finish { tessera, port, key in
        try tessera.fileWriteAt(file, offset: offset, buffers: list, port: port, key: key)
      }
    }
    return Int(done.result0)
  }

  /// Read into buffers of `counts` bytes as one scatter list; the bytes read.
  fileprivate mutating func read(_ file: Handle, _ counts: [Int], at offset: UInt64) throws
    -> [UInt8]
  {
    let stores = counts.map {
      UnsafeMutableRawBufferPointer.allocate(byteCount: max($0, 1), alignment: 8)
    }
    defer { for store in stores { store.deallocate() } }
    let list = zip(stores, counts).map { store, count in
      Buffer(UnsafeRawBufferPointer(rebasing: store[0..<count]))
    }
    let done = try list.withUnsafeBufferPointer { list in
      try finish { tessera, port, key in
        try tessera.fileReadAt(file, offset: offset, buffers: list, port: port, key: key)
      }
    }
    var all: [UInt8] = []
    for (store, count) in zip(stores, counts) { all += Array(store[0..<count]) }
    return Array(all[0..<Int(done.result0)])
  }

  /// Every entry of `directory`, read in pieces of `pieceBytes`, and the
  /// number of pieces.
  fileprivate mutating func list(_ directory: Handle, pieceBytes: Int) throws -> (
    entries: [(name: String, kind: UInt8, nodeId: UInt64)], pieces: Int
  ) {
    var entries: [(name: String, kind: UInt8, nodeId: UInt64)] = []
    var cursor: UInt64 = 0
    var pieces = 0
    var bytes = [UInt8](repeating: 0, count: pieceBytes)
    repeat {
      try bytes.withUnsafeMutableBytes { out in
        let done = try finish { tessera, port, key in
          try tessera.nodeList(directory: directory, cursor: cursor, out: out, port: port, key: key)
        }
        var walk = DirEntryIterator(
          UnsafeRawBufferPointer(rebasing: out[0..<Int(done.result0)]))
        var walked = 0
        while let entry = walk.next() {
          entries.append((string(entry.name), entry.kind, entry.nodeId))
          walked += (DirEntry.headerByteCount + entry.name.count + 7) & ~7
        }
        #expect(walked == Int(done.result0), "only whole entries are returned")
        cursor = done.result1
      }
      pieces += 1
    } while cursor != 0 && pieces < 1000
    return (entries, pieces)
  }

  /// The events queued on `watch`: (mask, name, cookie, node).
  fileprivate mutating func events(_ watch: Handle) throws -> [(
    mask: UInt16, name: String, cookie: UInt16, nodeId: UInt64
  )] {
    var bytes = [UInt8](repeating: 0, count: 2048)
    return try bytes.withUnsafeMutableBytes { out in
      let count = try watchRead(watch, out: out)
      var walk = WatchEventIterator(UnsafeRawBufferPointer(rebasing: out[0..<count]))
      var all: [(mask: UInt16, name: String, cookie: UInt16, nodeId: UInt64)] = []
      while let event = walk.next() {
        all.append((event.mask, string(event.name), event.cookie, event.nodeId))
      }
      return all
    }
  }

  fileprivate mutating func raised(_ signal: Signals, on handle: Handle) -> Bool {
    (try? objectWait(handle, signals: signal, deadline: 0))?.contains(signal) ?? false
  }
}

/// The code `body` is refused with, at the call or in its completion.
private func code(_ body: () throws -> Void, sourceLocation: SourceLocation = #_sourceLocation)
  -> ErrorCode?
{
  do {
    try body()
    Issue.record("the call was accepted", sourceLocation: sourceLocation)
    return nil
  } catch let error as TesseraError {
    return error.code
  } catch {
    Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
    return nil
  }
}

@Test func aCreatedNodeIsFoundByPathAndDescribed() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let docs = try tessera.create(root, "docs", .directory)
    let made = try tessera.create(docs, "a.txt")
    let found = try tessera.lookup(root, "docs/a.txt")
    #expect(found != made)
    let viaCreate = try tessera.info(made)
    let viaLookup = try tessera.info(found)
    #expect(NodeKind(rawValue: viaCreate.kind) == .file)
    #expect(viaCreate.nodeId == viaLookup.nodeId)
    #expect(viaCreate.volumeId == viaLookup.volumeId)
    #expect(viaCreate.size == 0)
    let directory = try tessera.info(docs)
    #expect(NodeKind(rawValue: directory.kind) == .directory)
    #expect(directory.nodeId != viaCreate.nodeId)
    // The empty path names the base itself.
    #expect(try tessera.info(try tessera.lookup(docs, "")).nodeId == directory.nodeId)

    #expect(code { _ = try tessera.lookup(root, "docs/missing") } == .notFound)
    #expect(code { _ = try tessera.lookup(root, "docs/a.txt/x") } == .notDirectory)
    #expect(code { _ = try tessera.create(docs, "a.txt", options: .exclusive) } == .alreadyExists)
    // A path that would leave its base never reaches the kernel.
    let before = tessera.gate.entries
    #expect(code { _ = try tessera.lookup(docs, "../docs") } == .invalidPath)
    #expect(code { _ = try tessera.create(docs, "a/b") } == .invalidPath)
    #expect(tessera.gate.entries == before)
    #expect(kernel.take() == nil)
  }
}

@Test func aLookupNeverWidensRightsAndAFileCarriesItsNodesRights() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    _ = try tessera.create(root, "f")
    let narrow = try tessera.lookup(root, "f", rights: [.read, .inspect, .duplicate])
    #expect(try tessera.info(narrow).rights.contains(.write) == false)
    #expect(code { _ = try tessera.lookup(narrow, "", rights: .write) } == .accessDenied)
    // Opening for writing needs Write on the Node: refused at the call, with
    // no completion.
    #expect(code { _ = try tessera.open(narrow, .write) } == .accessDenied)
    #expect(kernel.take() == nil)
    let reader = try tessera.open(narrow, .read)
    #expect(code { _ = try tessera.write(reader, [[1, 2, 3, 4]], at: 0) } == .accessDenied)
    // A Node is not a File.
    #expect(code { _ = try tessera.read(narrow, [4], at: 0) } == .wrongType)
    #expect(code { _ = try tessera.fileInfo(narrow) } == .wrongType)
    #expect(kernel.take() == nil)
  }
}

@Test func writtenBytesAreReadBackThroughScatterListsAndAppendsLandAtTheEnd() throws {
  for isa in everyNamespaceISA {
    // Two buffers, longer together than the kernel's bounce buffer.
    let kernel = NamespaceKernel(bounce: 4096)
    var tessera = kernel.tessera(isa)
    let node = try tessera.create(kernel.root(), "data")
    let file = try tessera.open(node, [.read, .write])
    let payload = (0..<10_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
    #expect(
      try tessera.write(file, [Array(payload[0..<6000]), Array(payload[6000...])], at: 0)
        == 10_000)
    #expect(try tessera.read(file, [100, 3000, 9000], at: 0) == payload)
    #expect(try tessera.read(file, [16], at: 9990) == Array(payload[9990...]))
    #expect(try tessera.read(file, [16], at: 20_000).isEmpty)
    #expect(try tessera.write(file, [[1, 2, 3]], at: fileAppendOffset) == 3)
    #expect(try tessera.read(file, [8], at: 9_999) == [payload[9_999], 1, 2, 3])

    let info = try tessera.fileInfo(file)
    #expect(info.size == 10_003)
    #expect(info.mode.contains([.read, .write]))
    let described = try tessera.info(node)
    #expect(described.size == 10_003)
    #expect(info.nodeId == described.nodeId)
    #expect(info.volumeId == described.volumeId)
  }
}

@Test func aFileMovesBytesToAndFromAMemoryObject() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let file = try tessera.open(try tessera.create(kernel.root(), "m"), [.read, .write])
    let memory = kernel.memory(bytes: 8192)
    for index in 0..<8192 { memory.bytes[index] = UInt8(truncatingIfNeeded: index &* 13 &+ 1) }
    // Seven words: through the argument block where the registers end.
    let wrote = try tessera.finish { tessera, port, key in
      try tessera.fileWriteMemory(
        file, offset: 10, memory: memory.handle, memoryOffset: 100, length: 5000, port: port,
        key: key)
    }
    #expect(wrote.result0 == 5000)
    #expect(try tessera.read(file, [6000], at: 10) == Array(memory.bytes[100..<5100]))
    #expect(try tessera.fileInfo(file).size == 5010)

    let target = kernel.memory(bytes: 8192)
    let read = try tessera.finish { tessera, port, key in
      try tessera.fileReadMemory(
        file, offset: 10, memory: target.handle, memoryOffset: 4096, length: 4096, port: port,
        key: key)
    }
    #expect(read.result0 == 4096)
    #expect(Array(target.bytes[4096..<8192]) == Array(memory.bytes[100..<4196]))
    #expect(target.bytes[0..<4096].allSatisfy { $0 == 0 })
    // A span outside the object moves nothing.
    #expect(
      code {
        _ = try tessera.finish { tessera, port, key in
          try tessera.fileReadMemory(
            file, offset: 0, memory: target.handle, memoryOffset: 8000, length: 4096, port: port,
            key: key)
        }
      } != nil)
    // A File is not a Memory object.
    #expect(
      code {
        _ = try tessera.finish { tessera, port, key in
          try tessera.fileReadMemory(
            file, offset: 0, memory: file, memoryOffset: 0, length: 16, port: port, key: key)
        }
      } == .wrongType)
  }
}

@Test func aListingPagesThroughEveryEntryOnce() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let directory = try tessera.create(root, "d", .directory)
    var expected: [String: UInt64] = [:]
    for index in 0..<40 {
      let name = "entry-\(index)" + String(repeating: "x", count: index % 7)
      let node = try tessera.create(directory, name, index % 5 == 0 ? .directory : .file)
      expected[name] = try tessera.info(node).nodeId
      try tessera.handleClose(node)
    }
    let listing = try tessera.list(directory, pieceBytes: 400)
    #expect(listing.entries.count == 40)
    #expect(Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.name, $0.nodeId) }) == expected)
    #expect(listing.pieces > 1)
    let kinds = Dictionary(uniqueKeysWithValues: listing.entries.map { ($0.name, $0.kind) })
    #expect(kinds["entry-0"] == UInt8(NodeKind.directory.rawValue))
    #expect(kinds["entry-1x"] == UInt8(NodeKind.file.rawValue))
    // One piece holds them all when it is large enough.
    #expect(try tessera.list(directory, pieceBytes: 8192).pieces == 1)
    // A buffer no entry fits in.
    #expect(code { _ = try tessera.list(directory, pieceBytes: 16) } != nil)
    // Listing needs Enumerate.
    let blind = try tessera.lookup(root, "d", rights: [.read, .traverse])
    #expect(code { _ = try tessera.list(blind, pieceBytes: 400) } == .accessDenied)
    #expect(kernel.take() == nil)
  }
}

@Test func namespaceChangesReachTheWatchesOfTheirDirectory() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let a = try tessera.create(root, "a", .directory)
    let b = try tessera.create(root, "b", .directory)
    let onA = try tessera.nodeWatch(a, mask: [.created, .deleted, .modified, .renamed])
    let onRoot = try tessera.nodeWatch(
      root, mask: [.created, .deleted, .modified, .renamed, .recursive])
    let onB = try tessera.nodeWatch(b, mask: [.created, .deleted, .modified, .renamed])
    #expect(try tessera.events(onA).isEmpty)
    let raised1 = tessera.raised(.readable, on: onA)
    #expect(!raised1)

    let made = try tessera.create(a, "new.txt")
    let nodeId = try tessera.info(made).nodeId
    let raised2 = tessera.raised(.readable, on: onA)
    #expect(raised2)
    let created = try tessera.events(onA)
    #expect(created.map(\.name) == ["new.txt"])
    #expect(created.first.map { WatchMask(rawValue: UInt32($0.mask)) } == .created)
    #expect(created.first?.nodeId == nodeId)
    let raised3 = tessera.raised(.readable, on: onA)
    #expect(!raised3, "a drained Watch is not readable")
    // The recursive watch above sees it; the sibling's watch does not.
    #expect(try tessera.events(onRoot).map(\.name) == ["new.txt"])
    #expect(try tessera.events(onB).isEmpty)

    _ = try named("new.txt") { from in
      try named("moved.txt") { to in
        try tessera.finish { tessera, port, key in
          // Nine words: through the argument block on every instruction set.
          try tessera.nodeRename(
            fromDirectory: a, fromName: from, toDirectory: b, toName: to, port: port, key: key)
        }
      }
    }
    let left = try tessera.events(onA)
    let arrived = try tessera.events(onB)
    #expect(left.map { WatchMask(rawValue: UInt32($0.mask)) } == [.renamed])
    #expect(arrived.map(\.name) == ["moved.txt"])
    #expect(left.first?.cookie != 0)
    #expect(left.first?.cookie == arrived.first?.cookie, "both halves of a rename share a cookie")
    #expect(left.first?.nodeId == nodeId)
    #expect(arrived.first?.nodeId == nodeId)
    #expect(try tessera.info(try tessera.lookup(root, "b/moved.txt")).nodeId == nodeId)
    #expect(code { _ = try tessera.lookup(root, "a/new.txt") } == .notFound)

    func delete(_ tessera: inout LibTessera<NamespaceGate>) throws {
      _ = try named("moved.txt") { name in
        try tessera.finish { tessera, port, key in
          try tessera.nodeDelete(directory: b, name: name, port: port, key: key)
        }
      }
    }
    try delete(&tessera)
    #expect(
      try tessera.events(onB).map { WatchMask(rawValue: UInt32($0.mask)) } == [.deleted])
    #expect(code { try delete(&tessera) } == .notFound)
    #expect(try tessera.events(onB).isEmpty, "a failed change posts nothing")

    // A mask that selects no event never reaches the kernel.
    let before = tessera.gate.entries
    #expect(code { _ = try tessera.nodeWatch(b, mask: .recursive) } == .invalidArgument)
    #expect(tessera.gate.entries == before)
    // A closed Watch gives its queue back: watches can be made again.
    for _ in 0..<12 { try tessera.handleClose(try tessera.nodeWatch(b, mask: .created)) }
  }
}

@Test func aWatchThatLosesEventsSaysSoOnce() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel(queueBytes: 96)
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let watch = try tessera.nodeWatch(root, mask: [.created, .deleted])
    for index in 0..<12 { _ = try tessera.create(root, "file-number-\(index)") }
    let raised4 = tessera.raised(.overrun, on: watch)
    #expect(raised4)
    #expect(code { _ = try tessera.events(watch) } != nil)
    #expect(try tessera.events(watch).isEmpty)
    let raised5 = tessera.raised(.overrun, on: watch)
    #expect(!raised5)
    _ = try tessera.create(root, "after")
    #expect(try tessera.events(watch).map(\.name) == ["after"])
  }
}

@Test func aWriteTellsTheWatchOfItsFile() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let node = try tessera.create(kernel.root(), "w")
    let watch = try tessera.nodeWatch(node, mask: .modified)
    let file = try tessera.open(node, [.read, .write])
    #expect(try tessera.events(watch).isEmpty)
    #expect(try tessera.write(file, [[9, 9]], at: 0) == 2)
    #expect(try tessera.events(watch).map { WatchMask(rawValue: UInt32($0.mask)) } == [.modified])
    _ = try tessera.finish { tessera, port, key in
      try tessera.fileResize(file, size: 1, port: port, key: key)
    }
    #expect(try tessera.events(watch).count == 1)
    _ = try tessera.read(file, [2], at: 0)
    #expect(try tessera.events(watch).isEmpty)
  }
}

@Test func aConflictingLockWaitsForTheUnlockOrTheClose() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let node = try tessera.create(kernel.root(), "l")
    let first = try tessera.open(node, [.read, .write])
    let second = try tessera.open(node, [.read, .write])
    let third = try tessera.open(node, [.read, .write])
    _ = try tessera.finish { tessera, port, key in
      try tessera.fileLock(first, offset: 0, length: 100, mode: .exclusive, port: port, key: key)
    }
    try tessera.fileLock(
      second, offset: 50, length: 10, mode: .exclusive, port: kernel.port, key: 7)
    #expect(kernel.take() == nil, "the lock is held by another File")
    try tessera.fileLock(third, offset: 60, length: 10, mode: .shared, port: kernel.port, key: 8)
    #expect(kernel.take() == nil)
    // The waiter that closes its File is told so; the other gets the lock.
    try tessera.handleClose(third)
    let cancelled = kernel.take()
    #expect(cancelled?.key == 8)
    #expect(cancelled?.error?.code == .cancelled)
    try tessera.fileUnlock(first, offset: 0, length: 100)
    let granted = kernel.take()
    #expect(granted?.key == 7)
    #expect(granted?.error == nil)
    #expect(granted?.kind == .io)
    // Shared locks of two Files overlap.
    try tessera.fileUnlock(second, offset: 50, length: 10)
    for file in [first, second] {
      _ = try tessera.finish { tessera, port, key in
        try tessera.fileLock(file, offset: 0, length: 10, mode: .shared, port: port, key: key)
      }
    }
  }
}

@Test func resizeAllocateCloneAndSyncChangeWhatAFileHolds() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let source = try tessera.open(try tessera.create(root, "s"), [.read, .write])
    let copy = try tessera.open(try tessera.create(root, "c"), [.read, .write])
    let text = bytes("the quick brown fox")
    #expect(try tessera.write(source, [text], at: 0) == text.count)
    for options in [SyncOptions.data, .all] {
      _ = try tessera.finish { tessera, port, key in
        try tessera.fileSync(source, options: options, port: port, key: key)
      }
    }
    _ = try tessera.finish { tessera, port, key in
      try tessera.fileClone(copy, source: source, port: port, key: key)
    }
    #expect(try tessera.read(copy, [64], at: 0) == text)
    // The clone is its own file from then on.
    _ = try tessera.write(source, [bytes("THE")], at: 0)
    #expect(try tessera.read(copy, [3], at: 0) == bytes("the"))
    func resize(_ tessera: inout LibTessera<NamespaceGate>, _ file: Handle, _ size: UInt64) throws {
      _ = try tessera.finish { tessera, port, key in
        try tessera.fileResize(file, size: size, port: port, key: key)
      }
    }
    try resize(&tessera, copy, 9)
    #expect(try tessera.read(copy, [64], at: 0) == bytes("the quick"))
    try resize(&tessera, copy, 12)
    #expect(try tessera.read(copy, [64], at: 0) == bytes("the quick") + [0, 0, 0])
    _ = try tessera.finish { tessera, port, key in
      try tessera.fileAllocate(
        copy, offset: 4, length: 5, options: .zeroRange, port: port, key: key)
    }
    #expect(try tessera.read(copy, [9], at: 0) == bytes("the ") + [0, 0, 0, 0, 0])
    // A read-only File changes nothing.
    let reader = try tessera.open(try tessera.lookup(root, "c"), .read)
    #expect(code { try resize(&tessera, reader, 0) } == .accessDenied)
    #expect(kernel.take() == nil)
    #expect(try tessera.fileInfo(reader).size == 12)
    // Opening with `truncate` empties the file.
    let emptied = try tessera.open(try tessera.lookup(root, "c"), [.write, .truncate])
    #expect(try tessera.fileInfo(emptied).size == 0)
    // A directory holds no data to open.
    let directory = try tessera.create(root, "dir", .directory)
    #expect(code { _ = try tessera.open(directory, .read) } == .isDirectory)
  }
}

@Test func deletingRespectsContentsAndTheDirectorysRights() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let directory = try tessera.create(root, "full", .directory)
    _ = try tessera.create(directory, "inner")
    func delete(
      _ tessera: inout LibTessera<NamespaceGate>, from: Handle, options: DeleteOptions = []
    ) throws {
      _ = try named("full") { name in
        try tessera.finish { tessera, port, key in
          try tessera.nodeDelete(
            directory: from, name: name, options: options, port: port, key: key)
        }
      }
    }
    #expect(code { try delete(&tessera, from: root) } != nil)
    _ = try tessera.lookup(root, "full/inner")
    // Without Delete on the directory handle the call is refused.
    let weak = try tessera.lookup(root, "", rights: [.read, .traverse])
    #expect(code { try delete(&tessera, from: weak, options: .recursive) } == .accessDenied)
    #expect(kernel.take() == nil)
    try delete(&tessera, from: root, options: .recursive)
    #expect(code { _ = try tessera.lookup(root, "full") } == .notFound)
  }
}

@Test func anAttributeChangeTheVolumeCannotStoreIsRefusedInItsCompletion() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let node = try tessera.create(kernel.root(), "stamped")
    let before = try tessera.info(node)
    // The call is accepted and its answer arrives on the port: a TRFS volume
    // stores neither timestamps nor attribute bits, so the answer is a refusal.
    let entries = tessera.gate.entries
    let refusal = code {
      _ = try tessera.finish { tessera, port, key in
        try tessera.nodeSetAttributes(
          node, attributes: NodeAttributes(mask: 1 << 1, modified: before.modified &+ 1_000),
          port: port, key: key)
      }
    }
    #expect(refusal == .unsupported)
    #expect(tessera.gate.entries == entries + 1)
    let after = try tessera.info(node)
    #expect(after.modified == before.modified)
    #expect(after.nodeId == before.nodeId)
    #expect(after.size == before.size)
    #expect(kernel.take() == nil)
  }
}

@Test func sharedContainersAndDisplayPathsComeFromTheNamespaceService() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel()
    var tessera = kernel.tessera(isa)
    let root = kernel.root()
    let object = try tessera.info(try tessera.create(root, "shared", .directory)).nodeId
    kernel.containers["group.docs"] = .found(
      FileRoot(
        volume: NamespaceKernel.volume, mount: NamespaceKernel.mount, object: object,
        rights: TarwinRights.read | TarwinRights.enumerate | TarwinRights.traverse
          | TarwinRights.inspect))
    kernel.containers["group.secret"] = .notEntitled
    func container(
      _ tessera: inout LibTessera<NamespaceGate>, _ id: String, _ rights: Rights
    ) throws -> Handle {
      try named(id) { id in
        Handle(
          raw: try tessera.finish { tessera, port, key in
            try tessera.sharedContainerOpen(id: id, rights: rights, port: port, key: key)
          }.result0)
      }
    }
    let opened = try container(&tessera, "group.docs", .same)
    #expect(try tessera.info(opened).nodeId == object)
    // The container's rights bound the handle: nothing can be created in it.
    #expect(code { _ = try tessera.create(opened, "x") } == .accessDenied)
    #expect(code { _ = try container(&tessera, "group.docs", .write) } == .accessDenied)
    #expect(code { _ = try container(&tessera, "group.secret", .same) } == .notEntitled)
    #expect(code { _ = try container(&tessera, "group.none", .same) } == .notFound)

    kernel.paths[object] = "Shared Documents"
    var text = [UInt8](repeating: 0, count: 256)
    let length = try text.withUnsafeMutableBytes { out in
      try tessera.finish { tessera, port, key in
        try tessera.nodeDisplayPath(opened, out: out, port: port, key: key)
      }.result0
    }
    #expect(String(decoding: text[0..<Int(length)], as: UTF8.self) == "Shared Documents")
    // A node the service has given no path for has none to show.
    #expect(
      code {
        try text.withUnsafeMutableBytes { out in
          _ = try tessera.finish { tessera, port, key in
            try tessera.nodeDisplayPath(root, out: out, port: port, key: key)
          }
        }
      } == .unsupported)
  }
}

@Test func closedHandlesReturnTheirObjectsToTheFileSpace() throws {
  for isa in everyNamespaceISA {
    let kernel = NamespaceKernel(objects: 8)
    var tessera = kernel.tessera(isa)
    let node = try tessera.create(kernel.root(), "n")
    // Far more opens than the space has objects: each close gives one back.
    for _ in 0..<200 { try tessera.handleClose(try tessera.open(node, .read)) }
    // With every object in use the open fails and leaks nothing.
    var held: [Handle] = []
    var refusal: ErrorCode?
    while held.count <= 16 {
      do {
        held.append(try tessera.open(node, .read))
      } catch let error as TesseraError {
        refusal = error.code
        break
      }
    }
    #expect(refusal == .outOfMemory)
    #expect(!held.isEmpty)
    try tessera.handleClose(held[0])
    _ = try tessera.open(node, .read)
  }
}
