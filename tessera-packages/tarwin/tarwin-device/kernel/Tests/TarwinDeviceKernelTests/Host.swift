import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// A machine made of host threads: each test thread is one kernel thread
/// slot, sleeping is a condition wait and the clock is the host's. What the
/// call and device contexts are given is exactly what a kernel gives them:
/// its `CallMachine` routes a slot's destruction and last close to the
/// device space. The hardware behind the registry is the `Board`.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let devices: UnsafeMutablePointer<KernelDeviceSpace>
  let registry: UnsafeMutablePointer<HardwareRegistry>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  /// The registered DeviceRoot resource and another, unregistered resource.
  let deviceRoot: UnsafeMutablePointer<ObjectHeader>
  let otherResource: UnsafeMutablePointer<ObjectHeader>
  let board = Board()
  /// Transparent driver restart: leases are admitted while a budget is set.
  let restarts: UnsafeMutablePointer<KernelDeviceRestarts>
  var restartBudget: DeviceRestartBudget?
  let threadCount: Int

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  private(set) var destroyed: [UInt64] = []
  private(set) var lastClosed: [UInt64] = []
  private(set) var invalidatedNames: [UInt64] = []
  private(set) var signalChanges = 0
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
    slots pool: Int, devices deviceLimit: Int = 64, events: Int = 8, threads: Int = 8,
    cpus: Int = 8, userWords: Int = 64, jobs: Int = 4, processes: Int = 8,
    mappings: Int = 0, buffers: Int = 0, registerRanges: Bool = true, interrupts: Int = 0,
    doorbells: Int = 0
  ) {
    threadCount = threads
    ends = Array(repeating: nil, count: threads)
    blockedTickets = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    devices = .allocate(capacity: 1)
    registry = .allocate(capacity: 1)
    resources = .allocate(capacity: 1)
    restarts = .allocate(capacity: 1)
    deviceRoot = .allocate(capacity: 1)
    otherResource = .allocate(capacity: 1)
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, cpus)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    var index = 1
    while index < events * 2 { index *= 2 }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, index),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: Host.wide, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HardwareRegistry.storageBytes(limit: deviceLimit)!, alignment: 16)
    storage.append(bytes.baseAddress!)
    registry.initialize(to: HardwareRegistry(limit: deviceLimit, storage: bytes)!)
    let kinds = slab(ResourceSlot.self, 16)
    kinds.initialize(repeating: ResourceSlot())
    resources.initialize(to: ResourceDirectory(slots: kinds)!)
    for header in [deviceRoot, otherResource] {
      header.initialize(
        to: ObjectHeader(
          source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
    }
    precondition(resources.pointee.register(deviceRoot.pointee, kind: .deviceRoot) == .created)
    resources.pointee.seal()
    var buckets = 1
    while buckets < pool * 2 { buckets *= 2 }
    restarts.initialize(
      to: KernelDeviceRestarts(
        records: slab(DeviceRestartRecord.self, pool), groupIndex: slab(Int.self, buckets),
        nodeIndex: slab(Int.self, buckets))!)
    guard registerRanges else {
      devices.initialize(
        to: KernelDeviceSpace(
          objects: UnsafePointer(space), koids: UnsafePointer(koids),
          resources: UnsafePointer(resources), registry: registry,
          slotRecords: slab(DeviceSlotRecord.self, pool),
          slotHeaders: slab(ObjectHeader.self, pool),
          slotIndex: slab(Int.self, buckets))!)
      return
    }
    guard doorbells == 0 else {
      devices.initialize(
        to: KernelDeviceSpace(
          objects: UnsafePointer(space), koids: UnsafePointer(koids),
          resources: UnsafePointer(resources), registry: registry,
          slotRecords: slab(DeviceSlotRecord.self, pool),
          slotHeaders: slab(ObjectHeader.self, pool),
          slotIndex: slab(Int.self, buckets),
          rangeHeaders: slab(ObjectHeader.self, pool * KernelDeviceSpace.rangesPerSlot),
          domainHeaders: slab(ObjectHeader.self, pool), domainStates: slab(SlotDomain.self, pool),
          domainEntries: slab(DomainEntry.self, pool * max(mappings, 1)),
          bufferHeaders: slab(ObjectHeader.self, max(buffers, 1)),
          bufferRecords: slab(DmaBufferRecord.self, max(buffers, 1)),
          interruptHeaders: slab(ObjectHeader.self, pool * max(interrupts, 1)),
          interruptRecords: slab(DeviceInterruptRecord.self, pool * max(interrupts, 1)),
          doorbellRecords: slab(DeviceDoorbellRecord.self, pool * doorbells))!)
      return
    }
    guard interrupts == 0 else {
      devices.initialize(
        to: KernelDeviceSpace(
          objects: UnsafePointer(space), koids: UnsafePointer(koids),
          resources: UnsafePointer(resources), registry: registry,
          slotRecords: slab(DeviceSlotRecord.self, pool),
          slotHeaders: slab(ObjectHeader.self, pool),
          slotIndex: slab(Int.self, buckets),
          rangeHeaders: slab(ObjectHeader.self, pool * KernelDeviceSpace.rangesPerSlot),
          domainHeaders: slab(ObjectHeader.self, pool), domainStates: slab(SlotDomain.self, pool),
          domainEntries: slab(DomainEntry.self, pool * max(mappings, 1)),
          bufferHeaders: slab(ObjectHeader.self, max(buffers, 1)),
          bufferRecords: slab(DmaBufferRecord.self, max(buffers, 1)),
          interruptHeaders: slab(ObjectHeader.self, pool * interrupts),
          interruptRecords: slab(DeviceInterruptRecord.self, pool * interrupts))!)
      return
    }
    guard mappings > 0 else {
      devices.initialize(
        to: KernelDeviceSpace(
          objects: UnsafePointer(space), koids: UnsafePointer(koids),
          resources: UnsafePointer(resources), registry: registry,
          slotRecords: slab(DeviceSlotRecord.self, pool),
          slotHeaders: slab(ObjectHeader.self, pool),
          slotIndex: slab(Int.self, buckets),
          rangeHeaders: slab(ObjectHeader.self, pool * KernelDeviceSpace.rangesPerSlot))!)
      return
    }
    devices.initialize(
      to: KernelDeviceSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources), registry: registry,
        slotRecords: slab(DeviceSlotRecord.self, pool), slotHeaders: slab(ObjectHeader.self, pool),
        slotIndex: slab(Int.self, buckets),
        rangeHeaders: slab(ObjectHeader.self, pool * KernelDeviceSpace.rangesPerSlot),
        domainHeaders: slab(ObjectHeader.self, pool), domainStates: slab(SlotDomain.self, pool),
        domainEntries: slab(DomainEntry.self, pool * mappings),
        bufferHeaders: slab(ObjectHeader.self, buffers),
        bufferRecords: slab(DmaBufferRecord.self, buffers))!)
  }

  /// A Memory object of `bytes` bytes, as the memory manager would make it.
  func memory(bytes: UInt64) -> UnsafePointer<ObjectHeader> {
    let header = slab(ObjectHeader.self, 1).baseAddress!
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.read | TarwinRights.write)!)
    let koid = header.pointee.koid
    board.note { $0.memoryBytes[koid] = bytes }
    return UnsafePointer(header)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
  }

  /// The group teardown every path of this machine uses.
  func teardown(announce: Bool = true) -> RestartTeardown<BoardTeardown, BoardRestart> {
    RestartTeardown(
      restarts: UnsafePointer(restarts), inner: BoardTeardown(board: board),
      hardware: BoardRestart(board: board), announce: announce)
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false))!
  }

  func context(_ process: UnsafeMutablePointer<ProcessCallState>, thread: Int, objectWait: Bool = false)
    -> KernelCallContext<Machine>
  {
    KernelCallContext(
      space: UnsafePointer(space), process: process,
      machine: Machine(host: self, threadSlot: thread, cpuSlot: thread, objectWait: objectWait))
  }

  private let userLock = NSLock()
  /// The test threads share one user memory; a call that reads or writes it
  /// takes this around itself. Nothing of the kernel is serialized by it.
  func withUserLock(_ body: () -> Void) {
    userLock.lock()
    body()
    userLock.unlock()
  }

  /// The device raises the interrupt routed to `route`. A masked source
  /// does not reach the kernel; an unmasked one enters its handler, which
  /// `process`'s machine notifies through. True when a driver was told.
  func fire(_ route: Int, _ process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    guard board.note({ $0.unmasked[route] != nil }) else { return false }
    let calls = context(process, thread: 0)
    return devices.pointee.deliver(
      route: route, acknowledgeAndMask: { board.note { $0.unmasked[route] = nil } },
      notify: { publishDeviceSignals(calls, $0) })
  }

  func isBlocked(_ thread: Int) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return blockedTickets[thread] != nil
  }

  func counts() -> (destroyed: [UInt64], lastClosed: [UInt64], invalidated: [UInt64], changes: Int) {
    condition.lock()
    defer { condition.unlock() }
    return (destroyed, lastClosed, invalidatedNames, signalChanges)
  }

  fileprivate func record(_ body: (Host) -> Void) {
    condition.lock()
    body(self)
    condition.unlock()
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, _):
      blockedTickets[ticket.slot] = ticket
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    case .move: break
    }
    condition.unlock()
  }

  fileprivate func park(_ ticket: SleepTicket, queue: UnsafePointer<AddressQueue>) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil {
      let deadline = deadlines[ticket.slot]
      let now = DispatchTime.now().uptimeNanoseconds
      if deadline == .max {
        condition.wait()
      } else if now < deadline {
        _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
      } else {
        // The timer: expiry goes through the wait table, which decides
        // whether the deadline or a wake came first.
        condition.unlock()
        _ = queue.pointee.finish(
          ticket, reason: .timeout, change: { self.schedule($0, deadline: .max) })
        condition.lock()
      }
    }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    blockedTickets[ticket.slot] = nil
    condition.unlock()
    return end
  }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= Host.userBase, address - Host.userBase + bytes <= UInt64(host.wordCount * 8)
      else { return nil }
      return Int(address - Host.userBase)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { UnsafeRawPointer(host.words).load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map {
        UnsafeRawPointer(host.words).loadUnaligned(fromByteOffset: $0, as: UInt64.self)
      }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    let copy: Copy
    let address: UInt64
    let width: UInt32
    var physical: WaitAddress {
      WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
    }
    func load() -> UInt64? {
      var value: UInt64 = 0
      for index in 0..<UInt64(width) {
        guard let byte = copy.loadUserByte(from: address + index) else { return nil }
        value |= UInt64(byte) << (index * 8)
      }
      return value
    }
  }

  struct Machine: DeviceCallMachine {
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    /// Which wait table this thread's call sleeps in; a kernel knows it from
    /// the call it dispatched.
    let objectWait: Bool
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(copy: copy, address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      host.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd {
      host.park(
        ticket,
        queue: objectWait ? host.space.pointee.objectWaits : host.space.pointee.addressWaits)
    }
    /// The owner of every other object here answers version 1 of its topic
    /// with the object's koid.
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome {
      guard version == 1 else { return .unsupported }
      guard bytesAvailable >= 8 else { return .bufferTooSmall(8) }
      return copy.storeUserWord(object.pointee.koid, to: address) ? .written(8) : .fault
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.devices.pointee.destroy(header) { return }
      let koid = header.pointee.koid
      host.record { $0.destroyed.append(koid) }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {
      if kind == TarwinKind.deviceSlot { host.devices.pointee.lastHandleClosed(koid: koid) }
      host.record { $0.lastClosed.append(koid) }
    }
    func invalidated(process: UInt64, name: UInt64) {
      host.record { $0.invalidatedNames.append(name) }
    }
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
      host.record { $0.signalChanges += 1 }
    }
    // The device half: the board is the hardware.
    func configSpace(of node: RegistryNode) -> BoardSpace? {
      host.board.hasConfig(node.id) ? BoardSpace(board: host.board, node: node.id) : nil
    }
    func controlHardware(of node: RegistryNode) -> BoardControl {
      BoardControl(board: host.board, node: node.id)
    }
    var registerPageBytes: UInt64 { 4096 }
    func mapRegisters(
      lease: GroupLease, process: UnsafePointer<ObjectHeader>, base: UInt64, bytes: UInt64,
      cache: DeviceCache
    ) -> MmioMapOutcome {
      host.board.map(
        lease: lease, process: process.pointee.koid, base: base, bytes: bytes, cache: cache)
    }
    func isolate(group: UInt64, epoch: UInt64) -> Bool {
      guard host.board.isolate(group, epoch) else { return false }
      guard let iommu = host.board.note({ $0.iommu }) else { return true }
      return iommu.attach(group: group, epoch: epoch)
    }
    func teardown() -> RestartTeardown<BoardTeardown, BoardRestart> { host.teardown() }
    func slotCreated(lease: GroupLease, koid: UInt64) {
      guard let budget = host.restartBudget else { return }
      var hardware = BoardRestart(board: host.board)
      let admission = host.restarts.pointee.admit(
        lease, koid: koid, budget: budget, hardware: &hardware)
      host.board.note { $0.admissions.append(admission) }
    }
    func dma() -> HostDma { HostDma(board: host.board) }
    func interrupts() -> BoardInterrupts { BoardInterrupts(board: host.board) }
    func firmware() -> BoardFirmware { BoardFirmware(board: host.board) }
    func doorbells() -> BoardDoorbells { BoardDoorbells(board: host.board) }
    func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) {
      host.board.note { $0.recorded.append(lease) }
    }
    func reportDeviceDiagnostic(_ diagnostic: DeviceDiagnostic) {
      host.board.note { $0.diagnostics.append(diagnostic) }
    }
    // The task half of the machine. A test ends a driver process that has no
    // threads, so there is nothing to kick or stop.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a device call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a device call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a device call discarded a thread")
    }
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
      XCTFail("a device call started a thread")
    }
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult {
      XCTFail("a device call changed a thread's scheduling")
      return .unsupported
    }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// Run `body` on its own thread and wait for its result.
final class Running<T>: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var value: T?
  private struct Body: @unchecked Sendable { let run: () -> T }
  /// The body shares kernel storage with the test thread on purpose: that
  /// sharing is what the kernel's own locks and epochs serialize.
  init(_ body: @escaping () -> T) {
    let job = Body(run: body)
    Thread.detachNewThread {
      self.value = job.run()
      self.done.signal()
    }
  }
  func result(file: StaticString = #filePath, line: UInt = #line) -> T? {
    guard done.wait(timeout: .now() + 60) == .success else {
      XCTFail("the thread never returned", file: file, line: line)
      return nil
    }
    return value
  }
}

func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
  let limit = Date(timeIntervalSinceNow: 20)
  while !condition() {
    guard Date() < limit else { return XCTFail("never happened", file: file, line: line) }
    usleep(200)
  }
}
