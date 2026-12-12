import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// A machine around the native call context and the probe space, as a
/// kernel composes them: its `CallMachine` routes a Probe's destruction to
/// the probe space; the test owns the hook points, the memory objects that
/// back maps, and a model of the device-key check (a signature is every
/// byte equal to the low byte of the image's byte sum).
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let probes: UnsafeMutablePointer<KernelProbeSpace>
  let hooks: UnsafeMutablePointer<ProbeHookDirectory>
  let policy: ProbeKernelPolicy
  var backing: [UnsafeRawPointer: UnsafeMutableRawBufferPointer] = [:]
  var pinned: [UInt64: UnsafeRawPointer] = [:]
  var nextToken: UInt64 = 1
  var sealed: Set<UnsafeMutableRawPointer> = []
  var standing: ProbeImageStanding? = nil
  var userImageAccesses = 0
  var imageStandingChecks = 0
  var armedInstructionMeters: UInt64 = 0
  let debug: UnsafePointer<ObjectHeader>
  let probe: UnsafePointer<ObjectHeader>
  let network: UnsafePointer<ObjectHeader>

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var blockedTickets: [SleepTicket?]
  private var deadlines: [UInt64]
  private var storage: [UnsafeMutableRawPointer] = []
  private(set) var destroyedElsewhere = 0
  private(set) var remoteReaps = 0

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
    probes pool: Int = 4, points: Int = 8, cpuCount: Int = 2, imageBytes: Int = 16384,
    byteQuota: UInt64 = 1 << 20, threads: Int = 8, userWords: Int = 4096, processes: Int = 8
  ) {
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
    resources = .allocate(capacity: 1)
    probes = .allocate(capacity: 1)
    hooks = .allocate(capacity: 1)
    policy = ProbeKernelPolicy(
      architecture: .x64, hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
      train: ProbeTrainVersion(year: 26, month: 11, week: 2), cpus: UInt64(cpuCount),
      byteQuota: byteQuota)
    armedInstructionMeters = cpuCount >= 64 ? UInt64.max : (UInt64(1) << UInt64(cpuCount)) - 1
    let debugHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    let probeHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    let networkHeader = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    debug = UnsafePointer(debugHeader)
    probe = UnsafePointer(probeHeader)
    network = UnsafePointer(networkHeader)
    let jobs = 4
    let events = 8
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, max(cpuCount, threads))
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, 16),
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

    // The resource registry, sealed as at the end of boot, with the Debug
    // resource and one other.
    let slots = slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    resources.initialize(to: ResourceDirectory(slots: slots)!)
    for (header, kind) in [
      (debugHeader, TarwinResourceKind.debug), (probeHeader, .probe), (networkHeader, .network),
    ] {
      header.initialize(
        to: ObjectHeader(
          source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)!)
      precondition(resources.pointee.register(header.pointee, kind: kind) == .created)
    }
    resources.pointee.seal()

    let pointBytes = Int(ProbeHookDirectory.storageBytes(capacity: UInt64(points))!)
    let pointStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: pointBytes, alignment: 64)
    storage.append(pointStorage.baseAddress!)
    hooks.initialize(to: ProbeHookDirectory(storage: pointStorage)!)
    let cells = UnsafeMutableRawBufferPointer.allocate(
      byteCount: pool * 64 * KernelProbeSpace.cellBytes, alignment: 8)
    let images = UnsafeMutableRawBufferPointer.allocate(
      byteCount: pool * imageBytes, alignment: 4096)
    storage.append(cells.baseAddress!)
    storage.append(images.baseAddress!)
    probes.initialize(
      to: KernelProbeSpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids),
        resources: UnsafePointer(resources), hooks: UnsafePointer(hooks), policy: policy,
        records: slab(ProbeRecord.self, pool), headers: slab(ObjectHeader.self, pool),
        loaded: slab(ProbeLoadedImage.self, pool), bindings: slab(ProbeMapBinding.self, pool * 64),
        locks: slab(ProbeMapLock.self, pool * 64), cells: cells, images: images)!)
    storage.append(UnsafeMutableRawPointer(mutating: debug))
    storage.append(UnsafeMutableRawPointer(mutating: probe))
    storage.append(UnsafeMutableRawPointer(mutating: network))
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
  }

  func machine(cpu: Int = 0, routesProbes: Bool = true) -> Machine {
    Machine(host: self, threadSlot: cpu, cpuSlot: cpu, routesProbes: routesProbes)
  }

  /// An object of `kind` the host owns; the caller installs handles to it.
  func object(_ kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated) -> UnsafePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: 1, kind: kind, maximumRights: rights)!)
    storage.append(UnsafeMutableRawPointer(header))
    return UnsafePointer(header)
  }

  func process(handles: Int) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      machine: machine())!
  }

  /// A memory object of `bytes` bytes the host owns.
  func memory(bytes: Int) -> UnsafePointer<ObjectHeader> {
    let header = object(TarwinKind.memory)
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    storage.append(buffer.baseAddress!)
    backing[UnsafeRawPointer(header)] = buffer
    return header
  }
  func bytes(of memory: UnsafePointer<ObjectHeader>) -> UnsafeMutableRawBufferPointer {
    backing[UnsafeRawPointer(memory)]!
  }
  /// The timer tick.
  func tick() {
    probes.pointee.settle(machine: machine())
    probes.pointee.reclaim()
  }

  func read<T>(_ body: (Host) -> T) -> T {
    condition.lock()
    defer { condition.unlock() }
    return body(self)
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
      if address >= Host.userBase + 64 * 8 { host.userImageAccesses += 1 }
      return index(address, 1).map { UnsafeRawPointer(host.words).load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      if address >= Host.userBase + 64 * 8 { host.userImageAccesses += 1 }
      return index(address, 8).map {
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


  struct Machine: ProbeCallMachine {
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    let routesProbes: Bool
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
      host.park(ticket, queue: host.space.pointee.addressWaits)
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if routesProbes, host.probes.pointee.destroy(header) { return }
      host.record { $0.destroyedElsewhere += 1 }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    // The probe half.
    func probeImageStanding(image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer)
      -> ProbeImageStanding
    {
      host.imageStandingChecks += 1
      if let standing = host.standing { return standing }
      let sum = image.reduce(UInt8(0)) { $0 &+ $1 }
      return signature.allSatisfy { $0 == sum } ? .authentic : .refused
    }
    func sealProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool {
      host.sealed.insert(text.baseAddress!)
      return true
    }
    func unsealProbeText(_ text: UnsafeMutableRawBufferPointer) {
      XCTAssertNotNil(host.sealed.remove(text.baseAddress!), "unsealed text that was not sealed")
    }
    func pinProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory? {
      guard let buffer = host.backing[UnsafeRawPointer(memory)], UInt64(buffer.count) >= bytes
      else { return nil }
      let token = host.nextToken
      host.nextToken += 1
      host.pinned[token] = UnsafeRawPointer(memory)
      return ProbeMapMemory(token: token, bytes: buffer)
    }
    func unpinProbeMap(_ token: UInt64) {
      XCTAssertNotNil(host.pinned.removeValue(forKey: token), "unpinned a map that was not pinned")
    }
    func probeMapKey() -> (UInt64, UInt64) { (0x1234_5678_9abc_def0, 0x0fed_cba9_8765_4321) }
    func probeInstructionMetersArmed(cpus population: UInt64) -> Bool {
      let cpus = host.policy.cpus
      guard population == cpus, cpus <= 64 else { return false }
      let mask = cpus == 64 ? UInt64.max : (UInt64(1) << cpus) - 1
      return host.armedInstructionMeters & mask == mask
    }
    // The task half: these tests run no thread calls.
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a probe call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a probe call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// One process as its threads see the kernel: `Probe.attach` and the
/// generic handle calls over one call context.
struct Client {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var calls: KernelCallContext<Host.Machine>
  var probes: ProbeAttachCalls<KernelProbeContext<Host.Machine>>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>

  init(_ host: Host, handles count: Int = 96) {
    self.host = host
    process = host.process(handles: count)
    calls = KernelCallContext(
      space: UnsafePointer(host.space), process: process, machine: host.machine())
    probes = ProbeAttachCalls(
      context: KernelProbeContext(calls: calls, space: UnsafePointer(host.probes)))
    handles = HandleCalls(context: calls)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }
  /// The `Probe` resource as the trace service holds it.
  mutating func probeResource() -> UInt64 {
    install(host.probe, rights: TarwinRights.transfer | TarwinRights.inspect)
  }
  /// The `Network` resource as the network service holds it.
  mutating func networkResource(inspect: Bool = true) -> UInt64 {
    install(
      host.network, rights: inspect ? TarwinRights.transfer | TarwinRights.inspect : TarwinRights.transfer)
  }
  /// A handle to a new memory object of `bytes` bytes.
  mutating func memory(bytes: Int, rights: UInt64 = TarwinRights.defaultCreated)
    -> (name: UInt64, object: UnsafePointer<ObjectHeader>)
  {
    let header = host.memory(bytes: bytes)
    return (install(header, rights: rights), header)
  }
  /// `Probe.attach` of `image` (with its signature) at `point`, the image
  /// and the map names placed in the caller's memory.
  mutating func attach(
    resource: UInt64, hook: ProbeHook, point: UInt64, image: [UInt8], maps: [UInt64] = [],
    length: UInt64? = nil, network: UInt64 = 0
  ) -> CallResult {
    let mapsAt = Host.userBase
    let imageAt = Host.userBase + 64 * 8
    let user = UnsafeMutableRawPointer(host.words)
    for (index, name) in maps.enumerated() { host.words[index] = name }
    precondition(64 * 8 + image.count <= host.wordCount * 8)
    image.withUnsafeBytes { user.advanced(by: 64 * 8).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return probes.call(
      TarwinCall.probeAttach,
      [
        resource, UInt64(hook.rawValue), point, imageAt, length ?? UInt64(image.count), mapsAt,
        UInt64(maps.count), network,
      ])
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(handles.call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }
}

func status(_ code: UInt64) -> UInt64 { code == 0 ? 0 : code | 1 << 32 }

// The architecture port's report of the hit running on this CPU, which the
// helper entry points link against. These tests enter no probe text.
@_cdecl("tarwin_probe_current_frame")
func tarwinProbeCurrentFrame() -> UnsafeMutableRawPointer? { nil }
