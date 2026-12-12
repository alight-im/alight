import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPUDonation
import TarwinGPUKernel
import TarwinGPUMemory
import TarwinKernelRandom
import TarwinMM
import TarwinObject
import TarwinObjectCalls
import TarwinRandomCore
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinWaitDonation

// Uses the machine composition's default witnesses with one concrete machine,
// so the freestanding compile specializes them and checks the specialized
// code for allocation. `check-embedded.sh` compiles this; it is not part of
// the package.

struct ProbeCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { false }
}

struct ProbeWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

struct ProbeIommu: GpuSharedVirtualHardware {
  mutating func attach(group: UInt64, pasid: UInt32, process: UInt64) -> Bool { true }
  mutating func retire(_ step: SvaStep, group: UInt64, pasid: UInt32) -> SvaCompletion { .complete }
  mutating func invalidateRange(group: UInt64, pasid: UInt32, base: UInt64, size: UInt64) -> Bool {
    group != 0 && pasid != 0 && size != 0
  }
}

struct ProbeProcessTables {
  let root: UInt64
}

struct ProbeSvaDomain {
  let id: UInt16
}

struct ProbeSvaBinding {
  let requester: UInt32
}

/// An inert translation unit used only to specialize the backend-neutral
/// adapter's embedded code. It has no hardware state because the probe never
/// runs; the real backends supply these operations in TarwinDevice.
struct ProbeSvaTranslation: DmaTranslation, SvaTranslation {
  typealias Domain = ProbeSvaDomain
  typealias Binding = ProbeSvaBinding
  typealias ProcessTables = ProbeProcessTables

  var aperture: DeviceRange { DeviceRange(base: 4096, length: 1 << 32) }
  var pageBytes: UInt64 { 4096 }
  var domainLimit: UInt16 { 1 }
  var deviceCaches: Bool { true }
  var sharedContextInvalidationScope: SvaContextInvalidationScope { .domain }

  mutating func makeDomain(id: UInt16) -> ProbeSvaDomain? { ProbeSvaDomain(id: id) }
  mutating func bind(_ domain: borrowing ProbeSvaDomain, requester: UInt32, deviceCache: Bool)
    -> ProbeSvaBinding?
  { ProbeSvaBinding(requester: requester) }
  mutating func activate(_ binding: inout ProbeSvaBinding) -> Bool { true }
  mutating func retire(_ binding: inout ProbeSvaBinding) -> Bool { true }
  mutating func leaf(_ domain: borrowing ProbeSvaDomain, iova: UInt64) -> DmaLeaf { .vacant }
  mutating func mapPage(
    _ domain: borrowing ProbeSvaDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool { false }
  mutating func detach(_ domain: borrowing ProbeSvaDomain, iova: UInt64, frame: UInt64) -> Bool {
    false
  }
  mutating func drainDetached(_ domain: borrowing ProbeSvaDomain, iova: UInt64, frame: UInt64)
    -> Bool
  { false }
  mutating func releaseDetached(_ domain: borrowing ProbeSvaDomain, iova: UInt64, frame: UInt64)
    -> Bool
  { false }
  mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8) -> Bool {
    true
  }

  func sharedPasidBits(of domain: borrowing ProbeSvaDomain) -> UInt8 { 8 }
  mutating func installSharedContext(
    _ domain: borrowing ProbeSvaDomain, pasid: UInt32, tables: ProbeProcessTables
  ) -> SvaContextKey? {
    pasid == 0 ? nil : SvaContextKey(addressSpace: tables.root)
  }
  mutating func detachSharedContext(_ domain: borrowing ProbeSvaDomain, pasid: UInt32) -> Bool {
    true
  }
  mutating func invalidateSharedContext(
    _ domain: borrowing ProbeSvaDomain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool { requester == nil }
  mutating func invalidateSharedContextPage(
    _ domain: borrowing ProbeSvaDomain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool { true }
  mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool { true }
  mutating func releaseSharedContext(_ domain: borrowing ProbeSvaDomain, pasid: UInt32) -> Bool {
    true
  }
}

struct ProbeDmaPins: DmaMemoryPins {
  mutating func bytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? { nil }
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 { 0 }
  mutating func frame(pin: UInt64, page: UInt64) -> UInt64? { nil }
  mutating func unpin(_ pin: UInt64) -> Bool { false }
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool { false }
  mutating func releasePeerConsent(_ consent: UInt64) -> Bool { false }
  mutating func randomWord() -> UInt64? { nil }
}

struct ProbeSharedTables: GpuSharedProcessTableProvider {
  typealias Tables = ProbeProcessTables
  mutating func pinSharedProcessTables(of process: UInt64) -> ProbeProcessTables? {
    ProbeProcessTables(root: process)
  }
  mutating func releaseSharedProcessTables(
    of process: UInt64, tables: ProbeProcessTables
  ) -> SvaCompletion { .complete }
}

struct ProbeSharedLane: GpuSharedVirtualDeviceLane {
  mutating func stopSharedVirtualPageRequests(group: UInt64, pasid: UInt32) -> SvaCompletion {
    .complete
  }
  mutating func drainSharedVirtualWrites(group: UInt64, pasid: UInt32) -> SvaCompletion {
    .complete
  }
}

struct ProbeConfig: SlotConfigSpace {
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    ConfigPolicy(writable: 0, plainReadWrite: false)
  }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply { .unsupported }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool { false }
}

struct ProbeHardware: DevicePowerHardware, DeviceResetHardware {
  mutating func configurePowerDomain(for target: DevicePowerState) -> DeviceControlCompletion {
    .unsupported
  }
  mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    .unsupported
  }
  mutating func readBusPower() -> DevicePowerRead { .uncertain }
  mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion { .unsupported }
  mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion { .unsupported }
}

struct ProbeTeardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { true }
}

func probeFenceSignalReport(
  _ context: UnsafeMutableRawPointer, _ cpu: UInt64, _ fence: UInt64, _ value: UInt64
) {
  unsafe context.assumingMemoryBound(to: UInt8.self).pointee = UInt8(
    truncatingIfNeeded: cpu ^ fence ^ value)
}

struct ProbeScheduler: DonationScheduler {
  let lent: UnsafeMutablePointer<UInt8>
  // Invariant: `lent` is the caller's pinned cell.
  func baseClass(of thread: UInt64) -> UInt8? { thread == 0 ? nil : 1 }
  // Invariant: As above.
  func lend(_ thread: UInt64, class inherited: UInt8?) {
    unsafe lent.pointee = inherited ?? 0
  }
}

/// A concrete call machine whose unrelated hooks are inert. The probe never
/// runs; its purpose is to make the compiler specialize the production
/// `GpuFenceServiceMachine` and `GpuFenceTraceServiceMachine` witnesses for
/// a concrete composition.
struct ProbeMachine: GpuFenceTraceServiceMachine, GpuSharedVirtualFaultServiceMachine,
  GpuAddressReservationServiceMachine
{
  typealias Copy = ProbeCopy
  typealias Word = ProbeWord
  typealias GpuFenceScheduler = ProbeScheduler
  typealias Config = ProbeConfig
  typealias Hardware = ProbeHardware
  typealias Teardown = ProbeTeardown
  typealias Dma = NoDeviceDma
  typealias Interrupts = NoDeviceInterrupts
  typealias Firmware = NoDeviceFirmware
  typealias Doorbells = NoDeviceDoorbells

  let donation: FenceDonation
  let pins: FenceWordPins
  let scheduler: ProbeScheduler
  let graph: UnsafePointer<WaitDonation>
  let memory: UnsafePointer<MemoryComposition>
  let invalidation: GpuSharedVirtualInvalidation
  let trace: GpuFenceSignalTraceEdge
  let random: UnsafeMutablePointer<KernelRandom>
  let randomGate: UnsafePointer<KernelSpinLock>

  var copy: ProbeCopy { ProbeCopy() }
  var userRange: Range<UInt64> { 0..<1 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }
  var waitPriority: UInt32 { 0 }

  var gpuFenceDonation: FenceDonation { donation }
  var gpuFenceScheduler: ProbeScheduler { scheduler }
  var gpuFenceWordPins: FenceWordPins { pins }
  var gpuFenceWorkerThread: UInt64 { 1 }
  var gpuFenceSignalTrace: GpuFenceSignalTraceEdge { trace }
  var gpuSharedVirtualInvalidation: GpuSharedVirtualInvalidation { invalidation }

  func gpuSharedMemorySpace(ofObjectProcess process: UInt64) -> UInt64? { nil }

  func gpuSharedVirtualDeviceEpoch(device: UInt64, pasid: UInt32, process: UInt64) -> UInt64? {
    nil
  }

  func serviceSharedVirtualDeviceFault(
    _ request: DevicePageRequest,
    publishDevice: @escaping GpuSharedVirtualDevicePublish,
    fileReadAhead: FileReadAheadContext?,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> GpuSharedVirtualFaultAttempt? { nil }

  func serviceSharedVirtualDeviceFaultWaitingForMemory(
    _ request: DevicePageRequest,
    publishDevice: @escaping GpuSharedVirtualDevicePublish,
    fileReadAhead: FileReadAheadContext?,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> ObjectFaultResolution? { nil }

  // Invariant: `random` and `randomGate` are pinned initialized storage for
  // the machine's life; the token operations are the concrete port's inert
  // freestanding-probe operations.
  func withGpuAddressReservationRandom<R>(
    _ body: (UnsafeMutablePointer<KernelRandom>, RandomEpoch?) -> R
  ) -> R {
    let ticket = unsafe randomGate.pointee.lockInterrupts(mask: { 0 })
    let result = body(random, .physical)
    unsafe randomGate.pointee.unlockInterrupts(ticket, restore: { _ in })
    return result
  }

  // Invariant: `graph` is pinned initialized storage for the machine's life.
  func withGpuFenceWaitDonation<R>(_ body: (borrowing WaitDonation) -> R) -> R {
    unsafe body(graph.pointee)
  }

  // Invariant: `memory` is pinned initialized storage for the machine's life.
  func withGpuFenceMemoryComposition<R>(_ body: (borrowing MemoryComposition) -> R) -> R {
    unsafe body(memory.pointee)
  }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (ProbeWord) -> R) -> R? { nil }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {}
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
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
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { .unsupported }

  func configSpace(of node: RegistryNode) -> ProbeConfig? { nil }
  func controlHardware(of node: RegistryNode) -> ProbeHardware { ProbeHardware() }
  func isolate(group: UInt64, epoch: UInt64) -> Bool { false }
  func teardown() -> ProbeTeardown { ProbeTeardown() }
  func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) {}
}

typealias ProbeIommuDma = IommuDma<ProbeSvaTranslation, ProbeDmaPins>
typealias ProbeIommuAdapter = GpuIommuSharedVirtualHardware<
  ProbeSvaTranslation, ProbeDmaPins, ProbeSharedTables, ProbeSharedLane
>

func probePublishOperation(
  _ context: UnsafeMutableRawPointer,
  publication: GpuSharedVirtualDevicePublication,
  publishSharedTable: () -> Bool
) -> GpuSharedVirtualDevicePublicationProof? {
  guard publishSharedTable() else { return nil }
  return GpuSharedVirtualDevicePublicationProof(
    consumer: publication.consumer, pageBase: publication.pageBase,
    permission: publication.permission)
}

func probeDevicePublishOperation(
  _ publication: GpuSharedVirtualDevicePublication,
  publishSharedTable: () -> Bool
) -> GpuSharedVirtualDevicePublicationProof? {
  guard publishSharedTable() else { return nil }
  return GpuSharedVirtualDevicePublicationProof(
    consumer: publication.consumer, pageBase: publication.pageBase,
    permission: publication.permission)
}

// Invariant: Every pointer is the caller's pinned, initialized storage.
func probe(
  graph: UnsafePointer<WaitDonation>,
  memory: UnsafePointer<MemoryComposition>,
  donation: FenceDonation,
  pins: FenceWordPins,
  entries: UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>,
  publicationEntries: UnsafeMutableBufferPointer<GpuSharedVirtualPublicationEntry>,
  iommu: UnsafeMutablePointer<ProbeIommu>,
  random: UnsafeMutablePointer<KernelRandom>,
  randomGate: UnsafePointer<KernelSpinLock>,
  object: UnsafePointer<ObjectHeader>,
  lent: UnsafeMutablePointer<UInt8>,
  svaRecords: UnsafeMutableBufferPointer<IommuGroupRecord<ProbeSvaTranslation>>,
  svaRequesters: UnsafeMutableBufferPointer<IommuRequesterRecord<ProbeSvaTranslation>>,
  svaIndex: UnsafeMutableBufferPointer<Int32>,
  svaKeys: IommuSvaKeys,
  svaSlots: UnsafeMutableBufferPointer<GpuSharedProcessSlot<ProbeProcessTables>>,
  svaTables: UnsafeMutablePointer<ProbeSharedTables>,
  svaLane: UnsafeMutablePointer<ProbeSharedLane>,
  processEntries: UnsafeMutableBufferPointer<GpuSharedVirtualProcessSpaceEntry>,
  processIndex: UnsafeMutableBufferPointer<Int32>,
  processMemoryIndex: UnsafeMutableBufferPointer<Int32>,
  processState: UnsafeMutablePointer<GpuSharedVirtualProcessSpaceState>,
  svaStorage: UnsafeMutableRawBufferPointer
) -> UInt32 {
  let invalidation = GpuSharedVirtualInvalidation(entries: entries)
  let machine = ProbeMachine(
    donation: donation, pins: pins, scheduler: ProbeScheduler(lent: lent),
    graph: graph, memory: memory, invalidation: invalidation,
    trace: GpuFenceSignalTraceEdge(
      context: UnsafeMutableRawPointer(lent), report: probeFenceSignalReport),
    random: random, randomGate: randomGate)
  machine.fenceSignaled(fence: 7, value: 1)
  var status = machine.completionThread(group: 7, register: true)
  let invalidate: GpuSharedVirtualInvalidate = { raw, group, pasid, base, size in
    unsafe raw.assumingMemoryBound(to: ProbeIommu.self).pointee.invalidateRange(
      group: group, pasid: pasid, base: base, size: size)
  }
  if !invalidation.register(
    group: 7, context: UnsafeMutableRawPointer(iommu), invalidate: invalidate)
  { status &+= 1 }
  let publicationTable = GpuSharedVirtualPublication(entries: publicationEntries)
  if !publicationTable.register(
    group: 7, context: UnsafeMutableRawPointer(iommu), publish: probePublishOperation)
  { status &+= 256 }
  if let object = MemoryObjectHandle(coordinationObject: 1, generation: 1) {
    let publication = GpuSharedVirtualDevicePublication(
      consumer: .devicePageRequest(device: 7, pasid: 1, addressSpace: 0x1000),
      pageBase: 0, object: object, objectPage: 0, permission: .readOnly,
      cachePolicy: .writeBack, largePage: nil)
    if publicationTable.publish(publication, publishSharedTable: { true }) == nil {
      status &+= 512
    }
  } else {
    status &+= 1024
  }
  if !machine.invalidateDeviceTranslations(device: 7, pasid: 1, base: 0, size: 4096) {
    status &+= 2
  }
  if let domain = SvaDomain(group: 7, capacity: 1, storage: svaStorage),
    machine.serviceSharedVirtualDevicePage(
      domain: domain, objectProcess: 9, address: 0, access: .read,
      publishDevice: probeDevicePublishOperation)
  { status &+= 32768 }
  machine.donate(fence: 9, group: 7, priority: 5)
  if let processSpaces = GpuSharedVirtualProcessSpaces(
    entries: processEntries, index: processIndex, memoryIndex: processMemoryIndex,
    state: processState)
  {
    if !processSpaces.register(process: 9, memorySpace: 1 << 32) { status &+= 2048 }
    if processSpaces.gpuSharedMemorySpace(ofObjectProcess: 9) != 1 << 32 { status &+= 4096 }
    if !processSpaces.withdraw(process: 9, memorySpace: 1 << 32) { status &+= 8192 }
  } else {
    status &+= 16384
  }
  if machine.addressReservationWord() == nil { status &+= 4 }
  _ = machine.gpuFenceLendingScheduler.baseClass(of: 1)
  machine.gpuFenceLendingScheduler.lend(1, class: nil)
  status &+= machine.completionThread(group: 0, register: false)
  switch machine.pinFenceWord(memory: object, offset: 0) {
  case .pinned(_, let pin):
    machine.unpinFenceWord(pin)
  case .refused(let code):
    status &+= code
  }
  if let domains = IommuDomains(
    records: svaRecords, requesters: svaRequesters, index: svaIndex)
  {
    var dma = ProbeIommuDma(
      domains: domains, unit: ProbeSvaTranslation(), pins: ProbeDmaPins())
    withUnsafeMutablePointer(to: &dma) { dma in
      if var adapter = ProbeIommuAdapter(
        lease: GroupLease(node: 1, group: 7, process: 1, epoch: 1),
        dma: dma, keys: svaKeys, tables: svaTables, lane: svaLane, slots: svaSlots)
      {
        if !adapter.attach(group: 7, pasid: 1, process: 0x1000) { status &+= 8 }
        if adapter.retire(.stoppingRequests, group: 7, pasid: 1) != .complete { status &+= 16 }
        if !adapter.invalidateRange(group: 7, pasid: 1, base: 0, size: 4096) { status &+= 32 }
      } else {
        status &+= 64
      }
    }
  } else {
    status &+= 128
  }
  return status
}
