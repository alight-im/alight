// §28.4 rule 3's USB boot-device half. The debug image carries its own
// dependency-free xHCI and Bulk-Only panic writer because the running USB
// storage service and its driver package are gone on a stopped machine and
// are higher-layer user-space code. This file is the debug-image composition
// boundary around that writer: it adapts register, work-area, partition,
// limit and transfer-buffer contracts to the `PolledBlockDevice` contract of
// `writeKernelDump` without adding allocation, threads, locks or another
// storage policy.

/// `PolledDeviceAccess` as the register-and-delay composition of the USB
/// panic writer. Widths other than the xHCI word width are not used by the
/// writer; the bridge keeps them out of the type rather than approximating
/// sub-word register effects.
public struct PolledUsbRegisterAccess<Access: PolledDeviceAccess>:
  PolledUSBStorageRegisters
{
  public let access: Access

  public init(access: Access) { self.access = access }

  public func load32(_ address: UInt64) -> UInt32 {
    access.load(address, width: 4)
  }

  public func store32(_ address: UInt64, _ value: UInt32) {
    access.store(address, width: 4, value)
  }

  public func stall(microseconds: UInt64) {
    access.stall(microseconds: microseconds)
  }
}

/// Conversion of the dump writer's bounded-wait facts into the USB writer's
/// bounded-wait facts. Both are the same machine policy; carrying the values
/// explicitly prevents either package from silently imposing the other's
/// default on a panic path whose timing is composition evidence.
public func polledUsbStorageLimits(_ limits: PolledLimits) -> PolledUSBStorageLimits {
  PolledUSBStorageLimits(
    commandMicroseconds: limits.commandMicroseconds,
    resetMicroseconds: limits.resetMicroseconds,
    spins: limits.spins,
    pollMicroseconds: limits.pollMicroseconds)
}

/// A directly attached Bulk-Only USB mass-storage boot device as a dump
/// partition block device.
///
/// Construction takes over and resets the xHCI controller, exactly as the
/// underlying panic writer specifies; this type is therefore constructed
/// only on the stopped-machine dump path, never while the runtime USB stack
/// owns the controller. `Memory` is supplied by the composition: direct
/// memory where `PolledWorkArea.base` and `.bus` name the same physical
/// pages, or a translation shim where the debug image's reserved memory is
/// not identity-mapped to the controller. The writer still never gives the
/// controller an address outside the fixed work area.
///
/// The type deliberately exposes no USB policy beyond `PolledBlockDevice`:
/// dump planning sees the same bounded block writer as NVMe, UFS and
/// virtio-blk, while the USB implementation keeps ownership of enumeration,
/// SCSI command shape, endpoint recovery refusal and durability semantics.
public struct PolledUsbMassStorage<
  Access: PolledDeviceAccess, Memory: PolledUSBStorageMemory
>: ~Copyable, PolledBlockDevice {
  private var device: PolledUSBMassStorage<PolledUsbRegisterAccess<Access>, Memory>

  /// Take over the controller at `registers` and enumerate the first
  /// directly attached Bulk-Only mass-storage device on a root port. Nil
  /// when the work-area or partition facts cannot be represented exactly,
  /// no suitable device is present, or any bounded controller, USB or SCSI
  /// probe step fails.
  public init?(
    access: Access,
    memory: Memory,
    registers: UInt64,
    work: PolledWorkArea,
    partition: DumpPartition,
    limits: PolledLimits = PolledLimits()
  ) {
    guard
      let usbWork = PolledUSBStorageWorkArea(
        base: work.base, bus: work.bus, bytes: work.bytes)
    else { return nil }
    let usbPartition = PolledUSBStoragePartition(
      firstBlock: partition.firstBlock, blockCount: partition.blockCount)
    guard
      let device = PolledUSBMassStorage(
        registers: PolledUsbRegisterAccess(access: access),
        memory: memory,
        registerBase: registers,
        workArea: usbWork,
        partition: usbPartition,
        limits: polledUsbStorageLimits(limits))
    else { return nil }
    self.device = device
  }

  /// Bytes in one device block, discovered from the device's capacity
  /// evidence rather than configured by the dump writer.
  public var blockBytes: UInt64 { device.blockBytes }
  /// Blocks in the exact dump partition supplied at construction.
  public var blockCount: UInt64 { device.blockCount }
  /// The fixed in-work-area buffer a dump write is copied through. It is a
  /// whole number of device blocks and never aliases controller metadata.
  public var transfer: UnsafeMutableRawBufferPointer { device.transfer }

  /// Write the first `blocks` blocks of `transfer` at `block` of the dump
  /// partition. The underlying writer uses WRITE(10) or WRITE(16) according
  /// to the logical-block address and never replays a write whose outcome is
  /// unknown.
  public mutating func write(block: UInt64, blocks: UInt64) -> Bool {
    device.write(block: block, blocks: blocks)
  }

  /// Make everything written durable with SYNCHRONIZE CACHE. A failed
  /// transport remains failed rather than being retried into an ambiguous
  /// second write.
  public mutating func flush() -> Bool {
    device.flush()
  }
}

extension PolledUsbMassStorage where Memory == PolledUSBStorageDirectMemory {
  /// Take over a controller whose reserved work area is directly mapped:
  /// `work.base` is the CPU view of the same physical pages the controller
  /// reaches at `work.bus`. This is the normal debug-kernel composition; the
  /// generic initializer remains for translated or modelled memory.
  public init?(
    access: Access,
    registers: UInt64,
    work: PolledWorkArea,
    partition: DumpPartition,
    limits: PolledLimits = PolledLimits()
  ) {
    guard
      let usbWork = PolledUSBStorageWorkArea(
        base: work.base, bus: work.bus, bytes: work.bytes)
    else { return nil }
    self.init(
      access: access,
      memory: PolledUSBStorageDirectMemory(area: usbWork),
      registers: registers,
      work: work,
      partition: partition,
      limits: limits)
  }
}
