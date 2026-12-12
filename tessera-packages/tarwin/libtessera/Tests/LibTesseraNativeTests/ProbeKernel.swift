import Foundation
import LibTesseraTarwin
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

// The kernel side of `Probe.attach` (section 27.4) as a process sees it: the
// kernel's entry dispatcher in front of its provider for the call
// (`ProbeAttachCalls`) over its context (`KernelProbeContext`), its Probe
// objects, image slots, map owners and deferred detach (`KernelProbeSpace`),
// its hook points, image parser and manifest matching (`TarwinProbe`), its
// handle calls, object space, task space and sealed resource directory
// (`TarwinCallKernel`).
//
// What stands in for a machine: the device-key check is a model (a
// signature is every byte equal to the low byte of the image's byte sum),
// sealing text and pinning a Memory object's pages are recorded rather than
// done, a Memory object is a buffer the test owns, and a hit is the test
// reaching the hook point; no probe text runs, so what a probe would write
// to a map the test writes through the map owner the kernel bound. User
// memory is this process's address space.
// This file does not import LibTesseraNative, whose domain types carry the
// same names as the kernel's.

final class ProbeKernel: @unchecked Sendable {
  typealias Process = UnsafeMutablePointer<ProcessCallState>
  typealias MapShape = (kind: UInt8, capacity: UInt64, elementSize: UInt64)
  /// The most Probe objects that exist at once.
  static let probePool = 2
  static let cpuCount: UInt64 = 2

  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let probes: UnsafeMutablePointer<KernelProbeSpace>
  let hooks: UnsafeMutablePointer<ProbeHookDirectory>
  let policy: ProbeKernelPolicy
  private let debugHeader: UnsafeMutablePointer<ObjectHeader>
  private let probeHeader: UnsafeMutablePointer<ObjectHeader>
  private let networkHeader: UnsafeMutablePointer<ObjectHeader>
  private var storage: [UnsafeMutableRawPointer] = []
  private let lock = NSLock()
  private var ends: [WaitEnd?] = Array(repeating: nil, count: 4)
  private var backing: [UnsafeRawPointer: UnsafeMutableRawBufferPointer] = [:]
  private var pinned: [UInt64: UnsafeRawPointer] = [:]
  private var nextToken: UInt64 = 1
  private var sealed: Set<UnsafeMutableRawPointer> = []
  /// When set, the signature workspace is in use by another attach.
  var signatureWorkspaceBusy = false
  /// Boot-time per-CPU retired-instruction meter reservations. The model
  /// machine has both of its two CPUs armed unless a test removes one.
  var armedInstructionMeters: UInt64 = 3
  /// Kernel entries, whatever their outcome.
  var entries = 0
  private(set) var caller: Process! = nil

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  private static let limits = JobLimits(
    processes: 4, threadsPerProcess: 8, handlesPerProcess: 256, footprint: .max, cpuShare: 100,
    maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0, killOnClose: false)

  init(architecture: UInt8) {
    let jobs = 2, processes = 4, events = 2, waiters = 4, points = 8, pool = ProbeKernel.probePool
    let imageBytes = 16_384
    let isa = ProbeArchitecture(rawValue: architecture)!
    policy = ProbeKernelPolicy(
      architecture: isa, hardening: ProbeHardeningPolicy.minimumWord(for: isa),
      train: ProbeTrainVersion(year: 26, month: 11, week: 1), cpus: ProbeKernel.cpuCount,
      byteQuota: 1 << 24)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    resources = .allocate(capacity: 1)
    probes = .allocate(capacity: 1)
    hooks = .allocate(capacity: 1)
    debugHeader = .allocate(capacity: 1)
    probeHeader = .allocate(capacity: 1)
    networkHeader = .allocate(capacity: 1)
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, waiters)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      storage.append(UnsafeMutableRawPointer(queue))
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, waiters)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, 4),
        waitPins: slab(WaitPin.self, waiters), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: ProbeKernel.limits, jobNodes: nodes,
        jobMembers: members, jobSlots: slab(JobSlot.self, jobs * 2),
        jobHeaders: slab(ObjectHeader.self, jobs * 2), jobOfNode: slab(Int.self, jobs),
        processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)

    // The resource registry as boot leaves it: the Probe and Network
    // resources and one other registered, then sealed.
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
      storage.append(UnsafeMutableRawPointer(header))
    }
    resources.pointee.seal()

    let pointStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(ProbeHookDirectory.storageBytes(capacity: UInt64(points))!), alignment: 64)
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
    caller = launch()
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    space.deallocate()
    tasks.deallocate()
    resources.deallocate()
    probes.deallocate()
    hooks.deallocate()
    koids.deallocate()
  }

  fileprivate func machine() -> Machine { Machine(kernel: self) }

  private func launch() -> Process {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, 96), salt: 5,
      machine: machine())!
  }

  private func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    caller.pointee.withTable(space: UnsafePointer(space), machine: machine()) { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  private func object(_ kind: UInt32, rights: UInt64 = TarwinRights.defaultCreated)
    -> UnsafePointer<ObjectHeader>
  {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: koids.pointee, ownerJob: 1, kind: kind, maximumRights: rights)!)
    storage.append(UnsafeMutableRawPointer(header))
    return UnsafePointer(header)
  }

  /// A hook point of family `hook`, registered as at startup.
  func point(hook: UInt8) -> UInt64 { hooks.pointee.register(ProbeHook(rawValue: hook)!)! }

  /// The caller's handle to the `Probe` resource, as the trace service
  /// holds it, or one without the right the attach needs.
  func probeResource(inspect: Bool = true) -> UInt64 {
    install(
      UnsafePointer(probeHeader), rights: inspect ? TarwinRights.inspect : TarwinRights.transfer)
  }
  func debugResource() -> UInt64 {
    install(UnsafePointer(debugHeader), rights: TarwinRights.inspect)
  }
  /// The caller's handle to the `Network` resource, as the network service
  /// holds it, or one without the right filter attachment needs.
  func networkResource(inspect: Bool = true) -> UInt64 {
    install(
      UnsafePointer(networkHeader), rights: inspect ? TarwinRights.inspect : TarwinRights.transfer)
  }
  /// A resource-typed object that boot never registered.
  func counterfeitResource() -> UInt64 {
    install(
      object(TarwinKind.resource, rights: ResourceDirectory.maximumRights),
      rights: TarwinRights.inspect)
  }
  /// A handle to an object that is no Memory.
  func event() -> UInt64 { install(object(TarwinKind.event), rights: TarwinRights.defaultCreated) }

  /// A Memory object of `bytes` bytes, every byte set so that what the
  /// kernel clears shows, with the caller's handle to it and its mapping.
  func memory(bytes: Int, writable: Bool = true) -> (
    handle: UInt64, mapping: UnsafeMutableRawBufferPointer
  ) {
    let header = object(TarwinKind.memory)
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: 0xa5)
    storage.append(buffer.baseAddress!)
    backing[UnsafeRawPointer(header)] = buffer
    let rights =
      writable ? TarwinRights.defaultCreated : TarwinRights.defaultCreated & ~TarwinRights.write
    return (install(header, rights: rights), buffer)
  }

  /// A probe image as the compile service emits it for hook family `hook`
  /// at `point`, declaring `maps`, followed by its signature: the device's
  /// when `sign` is set, otherwise one the device key did not make.
  func image(hook: UInt8, point: UInt64, maps: [MapShape], sign: Bool = true) -> [UInt8] {
    var bytes = makeProbeImage(
      architecture: policy.architecture, hook: ProbeHook(rawValue: hook)!, point: point,
      maps: maps.map {
        ProbeMapShape(
          kind: ProbeMapKind(rawValue: $0.kind)!, capacity: $0.capacity,
          elementSize: $0.elementSize)
      })
    let sum = bytes.reduce(UInt8(0)) { $0 &+ $1 }
    bytes += [UInt8](
      repeating: sign ? sum : sum &+ 1, count: Int(ProbeDeviceSignatureLayout.bytes))
    return bytes
  }

  /// A signed image with one byte of its text changed afterwards.
  func tampered(_ image: [UInt8]) -> [UInt8] {
    var changed = image
    changed[0x1004] ^= 1
    return changed
  }

  var attachedCount: Int { probes.pointee.probeCount }
  var pinnedMaps: Int { lock.withLock { pinned.count } }
  var sealedImages: Int { lock.withLock { sealed.count } }

  /// The timer tick: destroyed probes are detached and their slots return.
  func tick() {
    probes.pointee.settle(machine: machine())
    probes.pointee.reclaim()
  }

  /// One hit at the tracepoint `point`. `body` runs inside the hit with
  /// the loaded image the hook entered; nil when no probe is entered.
  private func hit<R>(_ point: UInt64, _ body: (ProbeLoadedImage) -> R) -> R? {
    var result: R? = nil
    hooks.pointee.point(point)!.pointee.observe(
      cpu: 0, context: { ProbeContext.tracepoint(wordCount: 1, word: { _ in 7 }) },
      meter: { 0 },
      enter: { image, _ in
        result = body(UnsafePointer<ProbeLoadedImage>(bitPattern: UInt(image))!.pointee)
        return 0
      })
    return result
  }

  /// Whether a hit at `point` enters a probe.
  func entered(_ point: UInt64) -> Bool { hit(point) { _ in true } ?? false }

  /// The probe at `point` emits `record` to its ring map `map`. False when
  /// nothing is attached, the map is no ring, or the ring is full.
  func emit(_ record: [UInt8], at point: UInt64, map: Int) -> Bool {
    hit(point) { loaded in
      guard map < loaded.maps.count, case .ring(let ring, let head, let tail) = loaded.maps[map].map
      else { return false }
      return ring.pointee.emit(
        hook: .tracepoint, bytes: record.count,
        consumed: tail.pointee.load(ordering: .acquiring), read: { record[$0] },
        publish: { head.pointee.store($0, ordering: .releasing) })
    } ?? false
  }

  /// The probe at `point` stores `value` in element `index` of its array
  /// map `map`.
  func store(_ value: UInt64, at point: UInt64, map: Int, index: UInt64) -> Bool {
    hit(point) { loaded in
      guard map < loaded.maps.count, case .elements(let elements) = loaded.maps[map].map else {
        return false
      }
      return elements.pointee.store(
        hook: .tracepoint, cpu: 0, index: index, elementOffset: 0, width: 8,
        read: { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    } ?? false
  }

  fileprivate func schedule(_ event: AddressChange) {
    lock.withLock {
      switch event {
      case .block(let ticket, _, _): ends[ticket.slot] = nil
      case .move: break
      case .ready(let ticket, _, _, let reason): ends[ticket.slot] = reason
      }
    }
  }

  struct Machine: ProbeCallMachine {
    let kernel: ProbeKernel
    var threadSlot: Int { 0 }
    var cpuSlot: Int { 0 }
    var copy: ObjectKernel.Copy { ObjectKernel.Copy() }
    var userRange: Range<UInt64> { 4096..<(1 << 47) }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (ObjectKernel.Word) -> R) -> R?
    {
      let word = ObjectKernel.Word(address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) { kernel.schedule(event) }
    /// No call here sleeps: a wait that is not satisfied ends at once.
    func park(_ ticket: SleepTicket) -> WaitEnd {
      _ = kernel.space.pointee.addressWaits.pointee.finish(
        ticket, reason: .timeout, change: { kernel.schedule($0) })
      return .timeout
    }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    /// A Probe's last reference went: the probe space queues its detach.
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      _ = kernel.probes.pointee.destroy(header)
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    // The probe half.
    func probeImageStanding(image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer)
      -> ProbeImageStanding
    {
      if kernel.signatureWorkspaceBusy { return .busy }
      let sum = image.reduce(UInt8(0)) { $0 &+ $1 }
      return signature.allSatisfy { $0 == sum } ? .authentic : .refused
    }
    func sealProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool {
      kernel.lock.withLock { kernel.sealed.insert(text.baseAddress!).inserted }
    }
    func unsealProbeText(_ text: UnsafeMutableRawBufferPointer) {
      let was = kernel.lock.withLock { kernel.sealed.remove(text.baseAddress!) }
      precondition(was != nil, "unsealed text that was not sealed")
    }
    func pinProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory? {
      kernel.lock.withLock {
        guard let buffer = kernel.backing[UnsafeRawPointer(memory)], UInt64(buffer.count) >= bytes
        else { return nil }
        let token = kernel.nextToken
        kernel.nextToken += 1
        kernel.pinned[token] = UnsafeRawPointer(memory)
        return ProbeMapMemory(token: token, bytes: buffer)
      }
    }
    func unpinProbeMap(_ token: UInt64) {
      let was = kernel.lock.withLock { kernel.pinned.removeValue(forKey: token) }
      precondition(was != nil, "unpinned a map that was not pinned")
    }
    func probeMapKey() -> (UInt64, UInt64) { (0x1234_5678_9abc_def0, 0x0fed_cba9_8765_4321) }
    func probeInstructionMetersArmed(cpus: UInt64) -> Bool {
      guard cpus <= 64 else { return false }
      let mask = cpus == 64 ? UInt64.max : (UInt64(1) << cpus) - 1
      return kernel.armedInstructionMeters & mask == mask
    }
    // The task half: no call routed here creates, stops or reclasses a thread.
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
}

/// The trap of one thread of the caller: the entry dispatcher in front of
/// the kernel's `Probe.attach` and handle providers. After a close the
/// kernel settles the probe space, as its close path does.
struct ProbeGate: NativeGate {
  let isa: CallISA
  let kernel: ProbeKernel

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    kernel.entries += 1
    let machine = kernel.machine()
    let calls = KernelCallContext(
      space: UnsafePointer(kernel.space), process: kernel.caller, machine: machine)
    var provider = CallProviderRouter(
      first: ProbeAttachCalls(
        context: KernelProbeContext(calls: calls, space: UnsafePointer(kernel.probes))),
      second: HandleCalls(context: calls))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: machine.userRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    if number == TarwinCall.handleClose { kernel.probes.pointee.settle(machine: machine) }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

// The architecture port's report of the hit running on this CPU, which the
// kernel's helper entry points link against. No probe text runs here.
@_cdecl("tarwin_probe_current_frame")
func tarwinProbeCurrentFrame() -> UnsafeMutableRawPointer? { nil }
