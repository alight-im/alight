import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinGPUKernel
import Synchronization
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// The host machine of tarwin-device/kernel's tests (a test target cannot be
/// imported), with the fence space, Memory objects and a scheduler's QoS
/// added. A machine made of host threads: each test thread is one kernel thread
/// slot, sleeping is a condition wait and the clock is the host's. What the
/// call and device contexts are given is exactly what a kernel gives them:
/// its `CallMachine` routes a slot's destruction and last close to the
/// device space. The hardware behind the registry is the `Board`.
/// The invariant job charge of one host process, consumed from the same
/// footprint ceiling as any variable memory terms: the backing arrays the
/// job tree counts as the process's fixed footprint from attachment on
/// (four thread slots and the handle cells), plus the occupied
/// member-registry slot's kernel memory (Tarwin §13.13). Scenarios whose
/// arithmetic exact-fits a job ceiling add this per process to the ceiling
/// so their variable-term arithmetic is unchanged.
func fixedJobCharge(handles: Int) -> UInt64 {
  UInt64(4 * MemoryLayout<ThreadSlot>.stride + handles * MemoryLayout<HandleCell>.stride)
    + UInt64(MemoryLayout<JobMember>.stride)
}

/// The variable footprint terms of the host's lifecycle model.
struct HostFootprintTerms: Equatable {
  var gpu: UInt64 = 0
  var memory: UInt64 = 0
}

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
  let fences: UnsafeMutablePointer<KernelFenceSpace>
  let doorbells: UnsafeMutablePointer<KernelDoorbellSpace>
  /// The host composition's fixed backing-evidence table. Doorbell tests can
  /// either register real table evidence or use the board's deliberately
  /// variable enumeration dictionary for negative and adaptive cases.
  var doorbellBackingTable: GpuDoorbellBackingTable!
  let deviceMemory: UnsafeMutablePointer<KernelDeviceMemorySpace>
  let addresses: UnsafeMutablePointer<KernelAddressReservationSpace>
  /// The footprint of every process: the kernel's ledger over the job tree.
  let footprints: UnsafeMutablePointer<KernelGpuFootprints>
  /// Memory objects: each a header and a run of words the Memory owner pins.
  private(set) var memories: [UInt64: (words: UnsafeMutablePointer<Atomic<UInt64>>, count: Int)] = [:]
  private(set) var pins: [UInt64: Int] = [:]
  private var nextPin: UInt64 = 1
  /// The scheduler's QoS of each thread slot and what was donated per fence.
  var qos: [UInt32]
  private(set) var donations: [UInt64: [UInt32]] = [:]
  /// The group each donation named, and the group each thread slot
  /// registered to handle completions for.
  private(set) var donationGroups: [UInt64: UInt64] = [:]
  private(set) var completionThreads: [Int: UInt64] = [:]
  /// The fence-signal trace events the kernel was handed, per fence.
  private(set) var signalEvents: [UInt64: [UInt64]] = [:]
  /// The lifecycle-model footprint terms of each live process, by process
  /// koid: tarwin-mm's variable memory term and the GPU term. The immutable
  /// backing term is recovered from the process key rather than duplicated.
  private var footprintTerms: [UInt64: HostFootprintTerms] = [:]
  private let footprintLock = NSLock()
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

  static func limits(footprint: UInt64) -> JobLimits {
    JobLimits(
      processes: 1 << 20, threadsPerProcess: 4096, handlesPerProcess: 1 << 20,
      footprint: footprint, cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0,
      entitlements: .max, denials: 0, killOnClose: false)
  }

  init(
    slots slotPool: Int, devices deviceLimit: Int = 64, events: Int = 8, threads: Int = 8,
    cpus: Int = 8, userWords: Int = 64, jobs: Int = 4, processes: Int = 8, fences fencePool: Int = 8,
    waiters: Int = 4, doorbells doorbellPool: Int = 8, deviceMemory memoryPool: Int = 16,
    rootFootprint: UInt64 = .max, addressTables: Int = 4, addressesPerProcess: Int = 8,
    addressGrants: Int = 16, addressGranule: UInt64 = 1 << 21
  ) {
    addresses = .allocate(capacity: 1)
    footprints = .allocate(capacity: 1)
    doorbells = .allocate(capacity: 1)
    deviceMemory = .allocate(capacity: 1)
    qos = Array(repeating: 0, count: threads)
    fences = .allocate(capacity: 1)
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
        space: UnsafePointer(space), rootLimits: Host.limits(footprint: rootFootprint),
        jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)
    var footprintRecords = 2
    while footprintRecords < processes * 4 { footprintRecords *= 2 }
    footprints.initialize(
      to: KernelGpuFootprints(
        tasks: tasks, records: slab(GpuFootprintRecord.self, footprintRecords))!)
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
    while buckets < slotPool * 2 { buckets *= 2 }
    devices.initialize(
      to: KernelDeviceSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources), registry: registry,
        slotRecords: slab(DeviceSlotRecord.self, slotPool), slotHeaders: slab(ObjectHeader.self, slotPool),
        slotIndex: slab(Int.self, buckets),
        rangeHeaders: slab(ObjectHeader.self, slotPool * KernelDeviceSpace.rangesPerSlot))!)
    var waitIndex = 2
    while waitIndex < waiters * 2 { waitIndex *= 2 }
    var sleepIndex = 2
    while sleepIndex < threads * 2 { sleepIndex *= 2 }
    let state = UnsafeMutablePointer<FencePoolState>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(state))
    let pool = KernelFences(
      koids: UnsafePointer(koids),
      storage: FencePoolStorage(
        state: state, slots: slab(FenceSlot.self, fencePool),
        headers: slab(ObjectHeader.self, fencePool),
        waiters: slab(FenceWait.self, fencePool * waiters),
        priorities: slab(UInt64.self, fencePool * waiters),
        waiterIndex: slab(FenceWaitIndex.self, fencePool * waitIndex),
        owners: slab(FenceOwner.self, slotPool), sleeps: slab(FenceSleep.self, threads),
        sleepIndex: slab(Int.self, sleepIndex)))!
    fences.initialize(
      to: KernelFenceSpace(
        objects: UnsafePointer(space), devices: UnsafePointer(devices), fences: pool,
        slotBindings: slab(FenceSlotBinding.self, slotPool), groupIndex: slab(Int.self, buckets),
        fenceRecords: slab(FenceRecord.self, fencePool),
        threadTickets: slab(SleepTicket?.self, threads))!)
    var doorbellBuckets = 1
    while doorbellBuckets < doorbellPool * 2 { doorbellBuckets *= 2 }
    doorbells.initialize(
      to: KernelDoorbellSpace(
        devices: UnsafePointer(devices), grants: slab(DoorbellGrantRecord.self, doorbellPool),
        index: slab(Int.self, doorbellBuckets * 3))!)
    var memoryBuckets = 1
    while memoryBuckets < memoryPool * 2 { memoryBuckets *= 2 }
    deviceMemory.initialize(
      to: KernelDeviceMemorySpace(
        devices: UnsafePointer(devices),
        records: slab(DeviceMemorySpaceRecord.self, memoryPool),
        index: slab(Int.self, memoryBuckets * 4))!)
    var addressBuckets = 1
    while addressBuckets < addressGrants * 2 { addressBuckets *= 2 }
    addresses.initialize(
      to: KernelAddressReservationSpace(
        devices: UnsafePointer(devices), tasks: tasks, pageBytes: 4096,
        granuleBytes: addressGranule,
        tables: slab(AddressReservationTable.self, addressTables),
        records: slab(GpuAddressReservationRecord.self, addressTables * addressesPerProcess),
        grants: slab(AddressReservationGrant.self, addressGrants),
        index: slab(Int.self, addressBuckets * 4))!)
    doorbellBackingTable = GpuDoorbellBackingTable(
      entries: slab(
        GpuDoorbellBackingEntry.self, slotPool * KernelDeviceSpace.rangesPerSlot))
  }

  /// A Memory object of `words` words; the caller installs its handle.
  func memory(words count: Int) -> UnsafePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    let words = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: count)
    for index in 0..<count { (words + index).initialize(to: Atomic(0)) }
    storage.append(UnsafeMutableRawPointer(header))
    storage.append(UnsafeMutableRawPointer(words))
    record { $0.memories[header.pointee.koid] = (words, count) }
    return UnsafePointer(header)
  }
  /// The word a device or a CPU reads: word `index` of a Memory object.
  func word(_ memory: UnsafePointer<ObjectHeader>, _ index: Int) -> UInt64 {
    condition.lock()
    defer { condition.unlock() }
    return memories[memory.pointee.koid]!.words[index].load(ordering: .sequentiallyConsistent)
  }
  func pinCount() -> Int {
    condition.lock()
    defer { condition.unlock() }
    return pins.count
  }
  /// How many fences had a signal traced, and every traced value.
  func signaledKoids() -> Int {
    condition.lock()
    defer { condition.unlock() }
    return signalEvents.count
  }
  func signaledValues() -> [UInt64] {
    condition.lock()
    defer { condition.unlock() }
    return signalEvents.values.flatMap { $0 }.sorted()
  }
  func donatedGroup(_ koid: UInt64) -> UInt64? {
    condition.lock()
    defer { condition.unlock() }
    return donationGroups[koid]
  }
  func completionGroup(thread: Int) -> UInt64? {
    condition.lock()
    defer { condition.unlock() }
    return completionThreads[thread]
  }
  func donated(_ koid: UInt64) -> [UInt32] {
    condition.lock()
    defer { condition.unlock() }
    return donations[koid] ?? []
  }
  /// The thread in `slot` must stop: what `CallMachine.stop` does to a
  /// sleeping thread.
  func interrupt(_ thread: Int) -> Bool {
    space.pointee.interrupt(
      slot: thread, machine: Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false))
  }
  func reclaimFences() -> Int {
    fences.pointee.reclaim(
      machine: Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false))
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false))!
  }

  /// Publish one changed term in the host's lifecycle model, or change no
  /// term. The lock is held across the job-tree write so two owners cannot
  /// publish overlapping totals computed from one another's stale term.
  private func publishFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, gpu: UInt64?, memory: UInt64?
  ) -> Bool {
    footprintLock.lock()
    defer { footprintLock.unlock() }
    let key = process.pointee.koid
    var terms = footprintTerms[key] ?? HostFootprintTerms()
    if let gpu { terms.gpu = gpu }
    if let memory { terms.memory = memory }
    let (variable, variableOverflow) = terms.gpu.addingReportingOverflow(terms.memory)
    let (total, fixedOverflow) = variable.addingReportingOverflow(process.pointee.member.fixedFootprint)
    guard !variableOverflow, !fixedOverflow,
      tasks.pointee.setFootprint(of: process, to: total)
    else { return false }
    if terms.gpu == 0, terms.memory == 0 {
      footprintTerms[key] = nil
    } else {
      footprintTerms[key] = terms
    }
    return true
  }

  /// The lifecycle model's memory-package term publication used by the
  /// tests. False means the process is gone or the composed total is over
  /// its job's ceiling; in either case the previous terms are intact.
  func setMemoryBytes(of client: UnsafePointer<ObjectHeader>, to bytes: UInt64) -> Bool {
    guard let process = tasks.pointee.process(of: client) else { return false }
    return publishFootprint(of: process, gpu: nil, memory: bytes)
  }

  /// The two variable terms the lifecycle model last published for `client`.
  func publishedFootprintTerms(of client: UnsafePointer<ObjectHeader>) -> HostFootprintTerms {
    guard let process = tasks.pointee.process(of: client) else { return HostFootprintTerms() }
    footprintLock.lock()
    defer { footprintLock.unlock() }
    return footprintTerms[process.pointee.koid] ?? HostFootprintTerms()
  }

  /// The publisher edge `KernelGpuFootprints` uses. The exact GPU term is
  /// committed only after the composed lifecycle total enters the job tree.
  func publishGpuFootprint(
    of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64
  ) -> DeviceMemoryCharge {
    if publishFootprint(of: process, gpu: bytes, memory: nil) { return .charged }
    return tasks.pointee.standing(of: process) == nil ? .clientExiting : .overLimit
  }

  /// Process teardown drops the model's terms with the member itself; the
  /// job tree's detach is what removes their bytes from the job.
  func endFootprintPublication(of process: UnsafeMutablePointer<ProcessCallState>) {
    footprintLock.lock()
    footprintTerms[process.pointee.koid] = nil
    footprintLock.unlock()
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

  struct Machine: DoorbellCallMachine, FenceCallMachine, GpuDeviceMemoryServiceMachine,
    GpuDoorbellBackingServiceMachine, AddressReservationCallMachine, GpuFootprintPublisher
  {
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
    var waitPriority: UInt32 { host.qos[threadSlot] }
    func donate(fence koid: UInt64, group: UInt64, priority: UInt32) {
      host.record {
        $0.donations[koid, default: []].append(priority)
        $0.donationGroups[koid] = group
      }
    }
    func completionThread(group: UInt64, register: Bool) -> UInt32 {
      var status: UInt32 = 0
      host.record {
        if !register {
          $0.completionThreads[threadSlot] = nil
        } else if let other = $0.completionThreads[threadSlot], other != group {
          status = 22
        } else {
          $0.completionThreads[threadSlot] = group
        }
      }
      return status
    }
    func fenceGroupTerminated(group: UInt64) {
      host.record {
        let leaving = $0.completionThreads.compactMap { $0.value == group ? $0.key : nil }
        for thread in leaving { $0.completionThreads[thread] = nil }
      }
    }
    func fenceSignaled(fence koid: UInt64, value: UInt64) {
      host.record { $0.signalEvents[koid, default: []].append(value) }
    }
    func pinFenceWord(memory: UnsafePointer<ObjectHeader>, offset: UInt64) -> FenceWordPin {
      let koid = memory.pointee.koid
      var result = FenceWordPin.refused(1)
      host.record {
        guard let (words, count) = $0.memories[koid], offset / 8 < UInt64(count) else { return }
        let pin = $0.nextPin
        $0.nextPin += 1
        $0.pins[pin] = Int(offset / 8)
        result = .pinned(words + Int(offset / 8), pin: pin)
      }
      return result
    }
    func unpinFenceWord(_ pin: UInt64) {
      host.record { XCTAssertNotNil($0.pins.removeValue(forKey: pin), "a pin was released twice") }
    }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.fences.pointee.destroy(header, machine: self) { return }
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
    func configSpace(of node: RegistryNode) -> BoardConfig? {
      host.board.hasConfig(node.id) ? BoardConfig(board: host.board, node: node.id) : nil
    }
    func controlHardware(of node: RegistryNode) -> BoardControl {
      BoardControl(board: host.board, node: node.id)
    }
    // This board's functions enumerate no register aperture (`function` in
    // Board.swift), so there is no span a register mapping could cover.
    var registerPageBytes: UInt64 { 4096 }
    func mapRegisters(
      lease: GroupLease, process: UnsafePointer<ObjectHeader>, base: UInt64, bytes: UInt64,
      cache: DeviceCache
    ) -> MmioMapOutcome {
      XCTFail("a fence test mapped device registers")
      return .unsupported
    }
    // The doorbell half: the board is the address spaces and the enumeration.
    var doorbellTranslation: DoorbellTranslationFacts { host.board.note { $0.doorbellTranslation } }
    var gpuDoorbellBackings: GpuDoorbellBackingTable { host.doorbellBackingTable }
    func doorbellBacking(lease: GroupLease, node: RegistryNode, apertureIndex: Int, offset: UInt64)
      -> DoorbellBacking?
    {
      if let registered = gpuDoorbellBackings.backing(
        lease: lease, node: node, apertureIndex: apertureIndex, offset: offset)
      { return registered }
      let key = DoorbellPageKey(
        identity: node.device.identity, aperture: apertureIndex, offset: offset)
      return host.board.note { $0.doorbellPages[key] }
    }
    func mapDoorbell(
      _ mapping: KernelDoorbellMapping, client: UnsafePointer<ObjectHeader>,
      enforcement: DoorbellEnforcement
    ) -> DoorbellMapOutcome {
      XCTAssertEqual(mapping.process, client.pointee.koid)
      return host.board.note {
        if let refusal = $0.doorbellMapRefusal { return refusal }
        $0.doorbellMaps.append(mapping)
        $0.doorbellEnforcements.append(enforcement)
        return .mapped
      }
    }
    func unmapDoorbell(_ mapping: KernelDoorbellMapping, client: UnsafePointer<ObjectHeader>)
      -> Bool
    {
      host.board.note {
        guard !$0.doorbellUnmapsPending else { return false }
        guard let at = $0.doorbellMaps.lastIndex(of: mapping) else {
          XCTFail("a doorbell that was never mapped was unmapped")
          return true
        }
        $0.doorbellMaps.swapAt(at, $0.doorbellMaps.count - 1)
        $0.doorbellMaps.removeLast()
        return true
      }
    }
    // The kernel's generator: a sequence the board steps, or nothing ready.
    func addressReservationWord() -> UInt64? {
      host.board.note { state -> UInt64? in
        guard !state.addressWordsDry else { return nil }
        state.addressSeed &+= 0x9e37_79b9_7f4a_7c15
        var word = state.addressSeed
        word = (word ^ (word >> 30)) &* 0xbf58_476d_1ce4_e5b9
        word = (word ^ (word >> 27)) &* 0x94d0_49bb_1331_11eb
        return word ^ (word >> 31)
      }
    }
    // The device memory half: the footprint ledger owns the GPU term, the
    // host's lifecycle model composes it with memory and backing, and the
    // board is the address spaces.
    var gpuDeviceMemoryFootprints: UnsafePointer<KernelGpuFootprints> {
      UnsafePointer(host.footprints)
    }
    var gpuDeviceMemoryPublisher: Machine { self }
    func publishGpuFootprint(
      of process: UnsafeMutablePointer<ProcessCallState>, to bytes: UInt64
    ) -> DeviceMemoryCharge {
      if let refusal = host.board.note({ $0.memoryChargeRefusal }) { return refusal }
      return host.publishGpuFootprint(of: process, to: bytes)
    }
    func mapDeviceMemory(_ mapping: KernelDeviceMemoryMapping, client: UnsafePointer<ObjectHeader>)
      -> DeviceMemoryMapOutcome
    {
      XCTAssertEqual(mapping.process, client.pointee.koid)
      return host.board.note {
        if let refusal = $0.memoryMapRefusal { return refusal }
        $0.nextMemoryAddress += mapping.bytes
        let address = $0.nextMemoryAddress
        $0.memoryMaps[mapping.name] = BoardMemoryMap(mapping: mapping, address: address)
        return .mapped(address)
      }
    }
    func unmapDeviceMemory(_ mapping: KernelDeviceMemoryMapping, client: UnsafePointer<ObjectHeader>)
      -> Bool
    {
      host.board.note {
        guard !$0.memoryUnmapsPending else { return false }
        guard let made = $0.memoryMaps.removeValue(forKey: mapping.name) else {
          XCTFail("device memory that was never mapped was unmapped")
          return true
        }
        XCTAssertEqual(made.address, mapping.address)
        XCTAssertEqual(made.mapping.process, client.pointee.koid)
        return true
      }
    }
    func isolate(group: UInt64, epoch: UInt64) -> Bool { host.board.isolate(group, epoch) }
    func teardown() -> HostTeardown {
      HostTeardown(
        base: BoardTeardown(board: host.board),
        lifecycle: KernelGpuLifecycle(
          fences: UnsafePointer(host.fences), memory: UnsafePointer(host.deviceMemory),
          doorbells: UnsafePointer(host.doorbells), addresses: UnsafePointer(host.addresses)),
        machine: self)
    }
    func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) {
      host.board.note { $0.recorded.append(lease) }
    }
    // The task half of the machine. A test ends a driver process that has no
    // threads, so there is nothing to kick or stop.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a device call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
      gpuDeviceMemoryProcessTerminated(process.pointee.header)
      host.endFootprintPublication(of: process)
      _ = KernelGpuLifecycle(
        fences: UnsafePointer(host.fences), memory: UnsafePointer(host.deviceMemory),
        doorbells: UnsafePointer(host.doorbells), addresses: UnsafePointer(host.addresses)
      ).withdrawClient(client: process.pointee.header, machine: self)
    }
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

/// The test machine's teardown is exactly the production GPU composition
/// adapter over the board teardown, so slot and hot-unplug tests exercise
/// the same ordering a kernel image registers.
typealias HostTeardown = KernelGpuGroupTeardown<BoardTeardown, Host.Machine>
