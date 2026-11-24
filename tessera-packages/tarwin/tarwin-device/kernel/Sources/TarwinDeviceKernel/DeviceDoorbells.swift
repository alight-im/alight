import TarwinDevice
import TarwinObject

/// The client-side mapping of doorbell pages (Tarwin §22.3), for the device
/// calls. Every function runs under the device lock with preemption
/// disabled, so none may sleep, allocate or reenter the device space.
public protocol DeviceDoorbellHardware {
  /// Whether the page of `bytes` at `offset` in register region `aperture`
  /// of `node` is one its driver designated as a doorbell: slot metadata
  /// the composition validated when the driver was bound, never an argument
  /// of the call.
  func designates(node: RegistryNode, aperture: Int, offset: UInt64, bytes: UInt64) -> Bool
  /// Map the page at `physical` into `client`, write-only, uncached and
  /// never executable, or refuse. False leaves no mapping behind: a
  /// platform that cannot enforce those attributes for this page refuses,
  /// and a mapping it could not complete it removes before it returns.
  mutating func install(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool
  /// Remove that mapping from `client` and synchronize every CPU's
  /// translations. True once the client can no longer reach the page,
  /// which includes a client whose address space is already gone; false is
  /// tried again and keeps the group from being reset or reassigned.
  mutating func unmap(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool
}

/// The doorbells of a machine that grants none.
public struct NoDeviceDoorbells: DeviceDoorbellHardware {
  @_semantics("tarwin.context.any")
  public init() {}
  @_semantics("tarwin.context.any")
  public func designates(node: RegistryNode, aperture: Int, offset: UInt64, bytes: UInt64) -> Bool {
    false
  }
  @_semantics("tarwin.context.any")
  public mutating func install(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool { false }
  // A grant this hardware did not make is not one it can say is gone.
  @_semantics("tarwin.context.any")
  public mutating func unmap(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, physical: UInt64, bytes: UInt64
  ) -> Bool { false }
}

/// The space's record of one doorbell grant of a slot. `client` is a
/// reference the space holds on the client's process object from the grant
/// until the mapping is gone.
@safe
public struct DeviceDoorbellRecord {
  var client: UnsafePointer<ObjectHeader>? = nil
  var aperture = 0
  var offset: UInt64 = 0
  var physical: UInt64 = 0
  var bytes: UInt64 = 0
  // False once the mapping was removed and only the reference is left to
  // give back.
  var mapped = false
  @_semantics("tarwin.context.any")
  public init() {}
}

/// How `MmioRange.grantDoorbell` ended.
public enum DoorbellGrantOutcome: Equatable {
  case granted
  /// The space was built without doorbell storage.
  case unsupported
  /// The range's lease is over or its device has gone.
  case lost
  /// The caller is not the driver the slot was created for.
  case denied
  /// The page is not one the driver designated.
  case notDesignated
  /// The page is granted already.
  case busy
  /// The slot has no grant record free.
  case exhausted
  /// The platform refused the mapping; nothing is mapped.
  case refused
}
