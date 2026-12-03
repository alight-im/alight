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
/// event and step 3's stop of every process.
public protocol SoftRebootLifecycle {
  mutating func deliverTermination(deadline: UInt64)
  func applicationsPending() -> Bool
  mutating func waitForApplications(until deadline: UInt64)
  mutating func stopProcesses()
}

/// DeviceKit as soft reboot uses it (step 3).
public protocol SoftRebootDevices {
  /// Quiesce every device; false when one would not stop.
  mutating func quiesceDevices() -> Bool
}

/// The hosted machine's physical memory: the region of its reset domain,
/// which a jump into the next kernel leaves as it is, at physical address
/// `base`.
public struct HostedPhysicalMemory {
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
  Lifecycle: SoftRebootLifecycle, Devices: SoftRebootDevices, Store: BootSetStore, Port: TpmPort
>: SoftRebootPlatform {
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
  /// Where the next kernel's image was placed, once it was.
  public private(set) var placedKernel: PhysicalExtent?
  private let signature = HeldSignature()
  private var random = SystemRandomNumberGenerator()

  /// Why the machine did not make the jump the sequence asked for; nil when
  /// it did or none was asked.
  public var refusal: HostedKernelEntryRefusal? { hardware.refusal }

  /// `reserved` is the memory kept for soft reboot and `bootSetSize` the
  /// size the train's manifest signs for its boot set. The event log is the
  /// `logCapacity` bytes at `carried.logAddress`, of which `carried.logSize`
  /// hold events. Nil when the reserved range, the carried map, the log or
  /// this kernel's image is not memory of the machine, or the range cannot
  /// hold the boot set.
  public init?(
    machine: HostedMachine, memory: HostedPhysicalMemory, reserved: PhysicalExtent,
    carried: BootInfo, ownImage: PhysicalExtent, pageSize: UInt64, bootSetSize: UInt64,
    logCapacity: UInt64, port: consuming Port, initialSystemPCR: InlineArray<32, UInt8>,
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

  public mutating func unloadBootSet() {
    memory.bytes(layout.bootSet)?.initializeMemory(as: UInt8.self, repeating: 0)
    signature.drop()
  }

  public mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool {
    measurements.extendPCR12(bootSet: bootSet, digest: digest)
  }

  public mutating func quiesceDevices() -> Bool { devices.quiesceDevices() }
  public mutating func stopProcesses() { lifecycle.stopProcesses() }
  public mutating func maskInterrupts() { hardware.maskInterrupts() }
  public mutating func parkSecondaryCPUs() -> Bool { hardware.parkSecondaryCPUs() }

  public mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer) -> SoftRebootHandoff? {
    guard let image = kernelImage(ofBootSet: bootSet), image.size != 0,
      let whole = memory.bytes(reserved),
      let oldMap = memory.bytes(
        PhysicalExtent(base: carried.mapAddress, length: carried.mapCount * 32))
    else { return nil }
    var entropy = InlineArray<8, UInt64>(repeating: 0)
    for i in 0..<8 { entropy[i] = random.next() }
    guard
      let kernel = layout.placingKernel(
        size: UInt64(image.size), alignment: pageSize, slide: entropy[0]),
      let placed = memory.bytes(kernel)
    else { return nil }
    placed.copyMemory(
      from: UnsafeRawBufferPointer(rebasing: bootSet[image.offset..<(image.offset + image.size)]))
    placedKernel = kernel
    return composeSoftRebootHandoff(
      reserved: whole, layout: layout, oldMap: UnsafeRawBufferPointer(oldMap),
      oldCount: carried.mapCount, kernel: kernel, released: ownImage,
      kernelVirtual: 0xffff_ffff_8000_0000 + (entropy[1] & 0x3ff) << 21, pageSize: pageSize,
      options: carried.options, logAddress: carried.logAddress, logSize: measurements.logUsed,
      entropy: entropy)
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
/// `initialPCR`, and the image this kernel runs is that boot set's kernel.
public func acceptHostedSoftReboot(
  memory: HostedPhysicalMemory, currentTrain: TarwinTrainVersion,
  trainHistory: UnsafeBufferPointer<TarwinTrainVersion>, softRebootPCR: InlineArray<32, UInt8>,
  initialPCR: InlineArray<32, UInt8>
) -> HostedSoftRebootArrivalResult {
  guard let entry = memory.domain.takeKernelEntry() else { return .refused(.noEntry) }
  guard entry.blockAddress & 4095 == 0,
    let block = memory.bytes(PhysicalExtent(base: entry.blockAddress, length: 4096))
  else { return .refused(.blockOutsideMemory) }
  // Where the map is comes from the block; the range is checked against the
  // machine's memory before it is read, and the reader checks it again.
  let mapAddress = UInt64(littleEndian: block.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
  let mapCount = UInt64(littleEndian: block.loadUnaligned(fromByteOffset: 24, as: UInt64.self))
  guard mapCount != 0, mapCount < 1 << 20,
    let map = memory.bytes(PhysicalExtent(base: mapAddress, length: mapCount * 32))
  else { return .refused(.blockOutsideMemory) }
  guard
    let info = unsafe readHandoff(
      block: UnsafeRawBufferPointer(block), at: entry.blockAddress,
      map: UnsafeRawBufferPointer(map), at: mapAddress, currentTrain: currentTrain,
      trainHistory: trainHistory)
  else { return .refused(.handoff) }
  guard info.security & 0x10 != 0 else { return .refused(.notSoftReboot) }
  guard info.bootSetSize != 0, info.logSize != 0,
    let bootSet = memory.bytes(PhysicalExtent(base: info.bootSet, length: info.bootSetSize)),
    let log = memory.bytes(PhysicalExtent(base: info.logAddress, length: info.logSize))
  else { return .refused(.bootSetOutsideMemory) }

  let events = UnsafeRawBufferPointer(log)
  guard let format = EventLogFormat(events) else { return .refused(.measurement) }
  var at = format.firstEvent
  var last: EventLogFormat.Entry?
  while at < events.count, let event = format.event(events, at: at) {
    last = event
    at = event.payload.upperBound
  }
  guard at == events.count, let last, last.pcr == 12,
    Digest256(events, at: last.sha256) == SHA256.hash(UnsafeRawBufferPointer(bootSet)),
    let replayed = replayMeasuredPCR(events, index: 12, initial: initialPCR)
  else { return .refused(.measurement) }
  for i in 0..<32 where replayed[i] != softRebootPCR[i] { return .refused(.measurement) }

  guard let image = kernelImage(ofBootSet: UnsafeRawBufferPointer(bootSet)), image.size != 0,
    let running = memory.bytes(
      PhysicalExtent(base: info.kernelPhysical, length: UInt64(image.size)))
  else { return .refused(.kernelImage) }
  for i in 0..<image.size where running[i] != bootSet[image.offset + i] {
    return .refused(.kernelImage)
  }
  return .accepted(
    HostedSoftRebootArrival(
      entry: entry, info: info,
      kernel: PhysicalExtent(base: info.kernelPhysical, length: UInt64(image.size))))
}

/// The same for the kernel that owns `window`, by default the window this
/// build states from `TARWIN-CHANGES.md` (UP-039): the kernel of the build's
/// train accepting an entry from the trains that train's log records.
public func acceptHostedSoftReboot(
  memory: HostedPhysicalMemory, window: TrainWindow = runningTrainWindow,
  softRebootPCR: InlineArray<32, UInt8>, initialPCR: InlineArray<32, UInt8>
) -> HostedSoftRebootArrivalResult {
  window.withHistory {
    acceptHostedSoftReboot(
      memory: memory, currentTrain: window.current, trainHistory: $0,
      softRebootPCR: softRebootPCR, initialPCR: initialPCR)
  }
}
