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
/// `GpuFenceServiceMachine` witnesses for a concrete composition.
struct ProbeMachine: GpuFenceServiceMachine, GpuSharedVirtualServiceMachine,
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
  var gpuSharedVirtualInvalidation: GpuSharedVirtualInvalidation { invalidation }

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
  func fenceSignaled(fence koid: UInt64, value: UInt64) {}

  func configSpace(of node: RegistryNode) -> ProbeConfig? { nil }
  func controlHardware(of node: RegistryNode) -> ProbeHardware { ProbeHardware() }
  func isolate(group: UInt64, epoch: UInt64) -> Bool { false }
  func teardown() -> ProbeTeardown { ProbeTeardown() }
  func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) {}
}

// Invariant: Every pointer is the caller's pinned, initialized storage.
public func probe(
  graph: UnsafePointer<WaitDonation>,
  memory: UnsafePointer<MemoryComposition>,
  donation: FenceDonation,
  pins: FenceWordPins,
  entries: UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>,
  iommu: UnsafeMutablePointer<ProbeIommu>,
  random: UnsafeMutablePointer<KernelRandom>,
  randomGate: UnsafePointer<KernelSpinLock>,
  object: UnsafePointer<ObjectHeader>,
  lent: UnsafeMutablePointer<UInt8>
) -> UInt32 {
  let invalidation = GpuSharedVirtualInvalidation(entries: entries)
  let machine = ProbeMachine(
    donation: donation, pins: pins, scheduler: ProbeScheduler(lent: lent),
    graph: graph, memory: memory, invalidation: invalidation, random: random,
    randomGate: randomGate)
  var status = machine.completionThread(group: 7, register: true)
  let invalidate: GpuSharedVirtualInvalidate = { raw, group, pasid, base, size in
    unsafe raw.assumingMemoryBound(to: ProbeIommu.self).pointee.invalidateRange(
      group: group, pasid: pasid, base: base, size: size)
  }
  if !invalidation.register(
    group: 7, context: UnsafeMutableRawPointer(iommu), invalidate: invalidate)
  { status &+= 1 }
  if !machine.invalidateDeviceTranslations(device: 7, pasid: 1, base: 0, size: 4096) {
    status &+= 2
  }
  machine.donate(fence: 9, group: 7, priority: 5)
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
  return status
}
