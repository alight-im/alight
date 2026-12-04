// Tarwin §29.3 on the hosted machine: the soft-reboot sequence's platform
// composed from the hosted architecture port (the machine's clock, interrupt
// mask, CPU parking and the jump), this package's reserved-memory layout,
// boot-set store and measurements, and the lifecycle and device services of
// the system that runs on it; and what the kernel that was entered checks
// before it trusts how it was entered (step 4). Hosted code: it allocates.

import TarwinArchHostedMachine
import TarwinBoot
import TarwinUpdate
import TarwinUpdateAuthority

/// The lifecycle service as soft reboot uses it: step 1's `Terminating`
/// event, step 3's stop of every process and its undo.
public protocol SoftRebootLifecycle {
  mutating func deliverTermination(deadline: UInt64)
  func applicationsPending() -> Bool
  mutating func waitForApplications(until deadline: UInt64)
  mutating func stopProcesses()
  /// Let the stopped processes run again; false while some stay stopped.
  mutating func resumeProcesses() -> Bool
}

/// The hosted machine's physical memory: the region of its reset domain,
/// which a jump into the next kernel leaves as it is, at physical address
/// `base`.
public struct HostedPhysicalMemory: SoftRebootPhysicalMemory {
  public let domain: HostedResetDomain
  public let base: UInt64

  /// Nil when the domain keeps no memory or `base` is not a page address
  /// the region fits above.
  public init?(domain: HostedResetDomain, base: UInt64) {
    let bytes = UInt64(domain.reservedRegion.count)
    guard bytes != 0, base != 0, base & 4095 == 0, bytes <= UInt64.max - base else { return nil }
    self.domain = domain
    self.base = base
  }

  public var extent: PhysicalExtent {
    PhysicalExtent(base: base, length: UInt64(domain.reservedRegion.count))
  }

  /// The memory at `range`; nil when any of it is outside the machine.
  public func bytes(_ range: PhysicalExtent) -> UnsafeMutableRawBufferPointer? {
    guard extent.contains(range) else { return nil }
    let start = Int(range.base - base)
    return UnsafeMutableRawBufferPointer(
      rebasing: domain.reservedRegion[start..<(start + Int(range.length))])
  }
}

/// Where a loaded boot set's detached signature is kept until the archive
/// has been verified.
final class HeldSignature {
  var bytes: UnsafeMutableRawBufferPointer?
  func hold(_ signature: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer {
    drop()
    let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: max(signature.count, 1), alignment: 8)
    copy.copyMemory(from: signature)
    bytes = copy
    return UnsafeRawBufferPointer(rebasing: copy[0..<signature.count])
  }
  func drop() {
    bytes?.deallocate()
    bytes = nil
  }
  deinit { drop() }
}

/// `SoftRebootPlatform` on a hosted machine.
public struct HostedSoftRebootPlatform<
  Lifecycle: SoftRebootLifecycle, Devices: SoftRebootDevices & ~Copyable, Store: BootSetStore,
  Port: TpmPort
>: SoftRebootPlatform, ~Copyable {
  public var hardware: HostedSoftRebootHardware
  public let memory: HostedPhysicalMemory
  public let layout: SoftRebootLayout
  /// The block this kernel was started with; its map and event log are in
  /// `memory`.
  public let carried: BootInfo
  /// This kernel's own image, which the next kernel receives as usable.
  public let ownImage: PhysicalExtent
  let reserved: PhysicalExtent
  public let pageSize: UInt64
  public var lifecycle: Lifecycle
  public var devices: Devices
  public var store: Store
  public var measurements: UpdateMeasurements<Port>
  /// The processors as a kernel image is admitted to them.
  public let processor: SoftRebootProcessor
  /// The kernel image step 2 admitted, until it is installed or the boot
  /// set is unloaded.
  private var admitted: AdmittedSoftRebootKernel?
  /// Why step 2 refused the boot set's kernel image, when it did.
  public private(set) var kernelRefusal: SoftRebootKernelRefusal?
  /// Where the next kernel's image was installed, once it was.
  public private(set) var placedKernel: PlacedSoftRebootKernel?
  private let signature = HeldSignature()
  private var random = SystemRandomNumberGenerator()
  /// The interrupt state `maskInterrupts` found, until it is put back.
  private var interruptState: UInt64?

  /// Why the machine did not make the jump the sequence asked for; nil when
  /// it did or none was asked.
  public var refusal: HostedKernelEntryRefusal? { hardware.refusal }

  /// `reserved` is the memory kept for soft reboot and `bootSetSize` the
  /// size the train's manifest signs for its boot set. The event log is the
  /// `logCapacity` bytes at `carried.logAddress`, of which `carried.logSize`
  /// hold events. `processor` is what `tarboot` established of the
  /// processors at boot, which the next kernel image is admitted against;
  /// its feature set must stay valid while this value is used. Nil when the reserved range, the carried map, the log or
  /// this kernel's image is not memory of the machine, or the range cannot
  /// hold the boot set.
  public init?(
    machine: HostedMachine, memory: HostedPhysicalMemory, reserved: PhysicalExtent,
    carried: BootInfo, ownImage: PhysicalExtent, pageSize: UInt64, bootSetSize: UInt64,
    logCapacity: UInt64, processor: SoftRebootProcessor, port: consuming Port, initialSystemPCR: InlineArray<32, UInt8>,
    initialSoftRebootPCR: InlineArray<32, UInt8>, lifecycle: consuming Lifecycle,
    devices: consuming Devices, store: consuming Store, parkBound: UInt64 = 1_000_000_000
  ) {
    guard machine.resetDomain === memory.domain, memory.extent.contains(reserved),
      memory.extent.contains(ownImage), carried.mapCount != 0, carried.mapCount < 1 << 20,
      memory.bytes(PhysicalExtent(base: carried.mapAddress, length: carried.mapCount * 32)) != nil,
      carried.logSize <= logCapacity,
      let log = memory.bytes(PhysicalExtent(base: carried.logAddress, length: logCapacity)),
      // Every edit splits at most one entry in three.
      let layout = SoftRebootLayout(
        reserved: reserved, bootSetSize: bootSetSize, mapEntries: carried.mapCount + 8,
        pageSize: pageSize)
    else { return nil }
    hardware = HostedSoftRebootHardware(machine: machine, parkBound: parkBound)
    self.memory = memory
    self.layout = layout
    self.reserved = reserved
    self.carried = carried
    self.ownImage = ownImage
    self.pageSize = pageSize
    self.processor = processor
    self.lifecycle = lifecycle
    self.devices = devices
    self.store = store
    measurements = UpdateMeasurements(
      port: port, log: log, used: carried.logSize, initialSystemPCR: initialSystemPCR,
      initialSoftRebootPCR: initialSoftRebootPCR)
  }

  public func now() -> UInt64 { hardware.now() }

  public mutating func deliverTermination(deadline: UInt64) {
    lifecycle.deliverTermination(deadline: deadline)
  }
  public func applicationsPending() -> Bool { lifecycle.applicationsPending() }
  public mutating func waitForApplications(until deadline: UInt64) {
    lifecycle.waitForApplications(until: deadline)
  }

  public mutating func loadBootSet(slot: BootSlot) -> BootSetObjects? {
    guard let room = memory.bytes(layout.bootSet) else { return nil }
    var loaded: BootSetObjects?
    let signature = self.signature
    let read = store.read(slot: slot) { stored in
      // A set of another size than the manifest signs is still loaded when
      // it fits, so that the sequence finds it corrupt rather than absent.
      guard stored.archive.count != 0, stored.archive.count <= room.count else { return false }
      room.copyMemory(from: stored.archive)
      loaded = BootSetObjects(
        archive: UnsafeRawBufferPointer(rebasing: room[0..<stored.archive.count]),
        signature: signature.hold(stored.signature))
      return true
    }
    return read ? loaded : nil
  }

  public mutating func admitKernelImage(
    bootSet: BootSetObjects, train: TarwinTrainVersion,
    signed: (_ kernel: UnsafeRawBufferPointer) -> Bool
  ) -> Bool {
    admitted = nil
    switch admitSoftRebootKernel(
      bootSet: bootSet.archive, train: train, processor: processor, signed: signed)
    {
    case .admitted(let kernel):
      admitted = kernel
      kernelRefusal = nil
      return true
    case .refused(let why):
      kernelRefusal = why
      return false
    }
  }

  public mutating func unloadBootSet() {
    admitted = nil
    memory.bytes(layout.bootSet)?.initializeMemory(as: UInt8.self, repeating: 0)
    signature.drop()
  }

  public mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool {
    measurements.extendPCR12(bootSet: bootSet, digest: digest)
  }

  public mutating func quiesceDevices() -> Bool { devices.quiesceDevices() }
  public mutating func stopProcesses() { lifecycle.stopProcesses() }
  public mutating func maskInterrupts() {
    let found = hardware.machine.maskInterrupts()
    if interruptState == nil { interruptState = found }
  }
  public mutating func parkSecondaryCPUs() -> Bool { hardware.parkSecondaryCPUs() }

  /// The machine resumes the CPUs this CPU parked; a parking that failed
  /// has already let its CPUs go, and there is then nothing to resume.
  public mutating func releaseSecondaryCPUs() { hardware.machine.resumeSecondaryCPUs() }
  public mutating func unmaskInterrupts() {
    guard let found = interruptState.take() else { return }
    hardware.machine.restoreInterrupts(found)
  }
  public mutating func resumeProcesses() -> Bool { lifecycle.resumeProcesses() }
  public mutating func resumeDevices() -> Bool { devices.resumeDevices() }

  public mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer, options: UInt64) -> SoftRebootHandoff? {
    guard let admitted, let whole = memory.bytes(reserved),
      let oldMap = memory.bytes(
        PhysicalExtent(base: carried.mapAddress, length: carried.mapCount * 32))
    else { return nil }
    var entropy = InlineArray<8, UInt64>(repeating: 0)
    for i in 0..<8 { entropy[i] = random.next() }
    // The two bases come from words the next kernel never sees.
    guard
      let placed = placeSoftRebootKernel(
        admitted, bootSet: bootSet, layout: layout, memory: memory,
        physicalWord: random.next(), virtualWord: random.next())
    else { return nil }
    placedKernel = placed
    return composeSoftRebootHandoff(
      reserved: whole, layout: layout, oldMap: UnsafeRawBufferPointer(oldMap),
      oldCount: carried.mapCount, kernel: placed.physical, released: ownImage,
      kernelVirtual: placed.virtualBase, pageSize: pageSize, options: options,
      logAddress: carried.logAddress, logSize: measurements.logUsed, entropy: entropy)
  }

  /// The hosted machine has no trampoline to run: its jump is the machine's
  /// own, made only from the entry state of §6.6. A host thread cannot be
  /// ended here, so this returns; the caller executes nothing more of the
  /// old kernel.
  public mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) {
    signature.drop()
    hardware.enterKernel(blockAddress: blockAddress, quiesceStarted: quiesceStarted)
  }
}

/// The two ways a hosted machine leaves its kernel through firmware
/// (UP-050): both are the machine's warm reset, which keeps the reserved
/// memory and the slot state for the boot that follows.
extension HostedSoftRebootPlatform: TrainSwitchPlatform where Devices: ~Copyable {
  public mutating func restartThroughFirmware() -> FirmwareRestart {
    guard devices.quiesceDevices() else { return devices.resumeDevices() ? .refused : .stopped }
    // After the devices: the DeviceKit manager that stopped them is a
    // process.
    lifecycle.stopProcesses()
    if hardware.machine.reset(.warm) {
      signature.drop()
      return .accepted
    }
    // The machine had already reset; nothing here stopped it.
    let processes = lifecycle.resumeProcesses()
    let devices = devices.resumeDevices()
    return processes && devices ? .refused : .stopped
  }

  public mutating func resetMachine() {
    signature.drop()
    hardware.machine.reset(.warm)
  }
}

/// Why a kernel does not accept the way it was entered.
public enum HostedSoftRebootArrivalRefusal: Equatable, Sendable {
  /// The boot came through firmware, or the entry was already read.
  case noEntry
  /// The block or the map it names is not memory of the machine.
  case blockOutsideMemory
  /// The block is not a valid one, or its producer is outside this train's
  /// window (§33.4).
  case handoff
  /// The block does not say it came from a soft reboot.
  case notSoftReboot
  /// The boot set or the event log it names is not memory of the machine.
  case bootSetOutsideMemory
  /// The last measurement is not PCR 12 extended with the boot set in
  /// memory, or the log does not replay to the TPM's PCR 12.
  case measurement
  /// The image at the kernel's address is not the boot set's kernel.
  case kernelImage
}

/// A soft reboot as the kernel it entered found it.
public struct HostedSoftRebootArrival {
  public let entry: HostedKernelEntry
  public let info: BootInfo
  /// This kernel's image.
  public let kernel: PhysicalExtent

  /// §29.3 step 4: whether system services were running, at
  /// `servicesRunning` on the machine counter, within the target after the
  /// previous kernel began quiescing.
  public func withinTarget(servicesRunning: UInt64) -> Bool {
    softRebootWithinTarget(quiesceStarted: entry.quiesceStarted, servicesRunning: servicesRunning)
  }
}

public enum HostedSoftRebootArrivalResult {
  case accepted(HostedSoftRebootArrival)
  case refused(HostedSoftRebootArrivalRefusal)
}

/// What the kernel of `currentTrain` does first when it was entered without
/// a reset (§29.3 step 4): read the entry once, read the boot information
/// block with the checks of a boot through `tarboot` and the 52-train window
/// of `trainHistory`, and hold what it was handed to what was measured: the
/// boot set in memory is the one PCR 12 was last extended with, the event
/// log replays to `softRebootPCR` (PCR 12 as the TPM reports it) from
/// `initialPCR`, and the code this kernel runs is that of the boot set's
/// kernel image as an installation for `machine`, this kernel's ELF machine,
/// leaves it.
public func acceptHostedSoftReboot(
  memory: HostedPhysicalMemory, machine: UInt16, currentTrain: TarwinTrainVersion,
  trainHistory: UnsafeBufferPointer<TarwinTrainVersion>, softRebootPCR: InlineArray<32, UInt8>,
  initialPCR: InlineArray<32, UInt8>
) -> HostedSoftRebootArrivalResult {
  guard let entry = memory.domain.takeKernelEntry() else { return .refused(.noEntry) }
  // The checks are the ones every entered kernel makes (UP-045).
  switch acceptSoftReboot(
    blockAddress: entry.blockAddress, memory: memory, currentTrain: currentTrain,
    trainHistory: trainHistory, softRebootPCR: softRebootPCR, initialPCR: initialPCR,
    installedMachine: machine)
  {
  case .accepted(let arrival):
    return .accepted(
      HostedSoftRebootArrival(entry: entry, info: arrival.info, kernel: arrival.kernel))
  case .refused(let why):
    switch why {
    case .blockOutsideMemory: return .refused(.blockOutsideMemory)
    case .handoff: return .refused(.handoff)
    case .notSoftReboot: return .refused(.notSoftReboot)
    case .bootSetOutsideMemory: return .refused(.bootSetOutsideMemory)
    case .measurement: return .refused(.measurement)
    case .kernelImage: return .refused(.kernelImage)
    }
  }
}

/// The same for the kernel that owns `window`, by default the window this
/// build states from `TARWIN-CHANGES.md` (UP-039): the kernel of the build's
/// train accepting an entry from the trains that train's log records.
public func acceptHostedSoftReboot(
  memory: HostedPhysicalMemory, machine: UInt16, window: TrainWindow = runningTrainWindow,
  softRebootPCR: InlineArray<32, UInt8>, initialPCR: InlineArray<32, UInt8>
) -> HostedSoftRebootArrivalResult {
  window.withHistory {
    acceptHostedSoftReboot(
      memory: memory, machine: machine, currentTrain: window.current, trainHistory: $0,
      softRebootPCR: softRebootPCR, initialPCR: initialPCR)
  }
}

extension HostedSoftRebootPlatform: Copyable where Devices: Copyable {}
