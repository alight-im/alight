import Synchronization
import TarwinDevice
import TarwinObject

/// One interrupt source of a leased device, as the device space names it to
/// the platform (Tarwin §18.2, §19.2).
public struct DeviceInterruptLine: Equatable {
  /// The lease the source belongs to: its device, group and slot epoch.
  public let lease: GroupLease
  /// True for a wired interrupt, false for an MSI or MSI-X vector.
  public let wired: Bool
  /// For a wired interrupt its position in the device's enumerated list;
  /// for a vector its ordinal among the vectors allocated under the lease,
  /// counted from zero in allocation order.
  public let index: UInt32
  /// What the kernel's interrupt handler passes to
  /// `KernelDeviceSpace.deliver` when the source fires.
  public let route: Int

  @_semantics("tarwin.context.any")
  public init(lease: GroupLease, wired: Bool, index: UInt32, route: Int) {
    self.lease = lease
    self.wired = wired
    self.index = index
    self.route = route
  }
}

/// The interrupt controller and interrupt remapping of a machine, for the
/// device calls (Tarwin §18.2 rule 1, §19.2). Every function runs under the
/// device lock with preemption disabled and may not sleep, allocate or
/// reenter the device space; the implementation serializes its own
/// controller state against the interrupt handler.
///
/// A source is masked until `unmask` names it. When it fires, the kernel's
/// handler calls `KernelDeviceSpace.deliver` with the route the source was
/// given, which acknowledges and masks it; it stays masked until the next
/// `unmask`. The group's teardown (`GroupTeardown.maskInterrupts`) masks
/// every source of the group, frees its vectors and their remapping
/// entries, and returns only when no handler for one of them is running.
public protocol DeviceInterruptHardware {
  /// Unmask `line`, routing it to `line.route` if it is not routed yet.
  mutating func unmask(_ line: DeviceInterruptLine)
  /// Allocate `count` more MSI or MSI-X vectors for the device of `lease`,
  /// the first being ordinal `first`: route them toward the driver
  /// process's CPUs, install their interrupt-remapping entries for the
  /// lease's group and epoch, and leave them masked. Vector `first + i`
  /// delivers to `route + i`. All of them or none; false allocates nothing.
  mutating func allocateVectors(lease: GroupLease, first: UInt32, count: UInt32, route: Int)
    -> Bool
  /// Give back vectors `allocateVectors` just made, which were never
  /// unmasked.
  mutating func releaseVectors(lease: GroupLease, first: UInt32, count: UInt32)
}

/// The interrupts of a machine that delivers none to drivers: nothing can be
/// allocated, and no slot of its device space carries an interrupt object.
public struct NoDeviceInterrupts: DeviceInterruptHardware {
  @_semantics("tarwin.context.any")
  public init() {}
  public mutating func unmask(_ line: DeviceInterruptLine) {}
  public mutating func allocateVectors(
    lease: GroupLease, first: UInt32, count: UInt32, route: Int
  ) -> Bool { false }
  public mutating func releaseVectors(lease: GroupLease, first: UInt32, count: UInt32) {}
}

/// The space's state of one `Interrupt` object. Its header lives in the
/// parallel header slab at the same index. The word is the only thing the
/// interrupt handler reads, so delivery takes no lock.
public struct DeviceInterruptRecord: ~Copyable {
  // No object.
  static var vacant: UInt8 { @_semantics("tarwin.context.any") get { 0 } }
  // An object no handle was issued for yet: masked.
  static var idle: UInt8 { @_semantics("tarwin.context.any") get { 1 } }
  // Unmasked: the next interrupt is delivered.
  static var armed: UInt8 { @_semantics("tarwin.context.any") get { 2 } }
  // Delivered and masked until `Interrupt.complete`.
  static var delivered: UInt8 { @_semantics("tarwin.context.any") get { 3 } }
  // The lease is over, or the allocation was given back.
  static var revoked: UInt8 { @_semantics("tarwin.context.any") get { 4 } }

  let state = Atomic<UInt8>(0)
  @_semantics("tarwin.context.any")
  public init() {}
}
