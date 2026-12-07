import TarwinDevice

/// The caller-pinned publication buffer of the kernel hot-plug boundary
/// (Tarwin §19.1).
///
/// `KernelDeviceSpace.publishHotplug` freezes slot admission and then asks
/// its enumeration closure for a complete `DeviceHotplugInventory` over
/// caller-pinned memory: the closure may not allocate from the kernel heap,
/// because admission is frozen for exactly as long as the machine is being
/// re-enumerated and a frozen machine must never wait on a heap that a
/// leaving device's driver could be pinning pages for. This type is the
/// cold machine-composition object that makes the correct sequence
/// available to that closure. The composition sizes it once at boot, next
/// to the registry it publishes into, and hands both over for the kernel's
/// whole life.
///
/// One publication is built in three serialized steps under the machine's
/// hotplug/configuration lock:
///
/// 1. `begin` discards the previous generation's evidence. Until `begin`
/// the buffers keep their last contents, so a publication whose staging or
/// commit is still pending is never half-overwritten by early enumeration.
/// 2. Enumeration appends every device of the complete machine inventory,
/// parent before child, with `append`. Append order is publication order;
/// the registry refuses a snapshot whose parents do not precede it. An
/// append that exceeds the boot-time capacity is exact refusal evidence:
/// the publication cannot be made, and the composition answers the
/// boundary's `inventoryRefused` rather than truncating the machine.
/// 3. `markReplaced` then applies the generation rule of the event's port:
/// every device downstream of a port whose slot reported an event is a new
/// hardware generation, because slot power was cycled or the card left
/// since the committed revision. That is true however identical the new
/// enumeration evidence is — a remove/reinsert of the same card at the
/// same address between two reconciliations is visible only in this list.
///
/// The result is vended once by `publication(reason:)`; the value borrows
/// the pinned buffers and is valid until the next `begin`.
///
/// Nothing here allocates, sleeps or takes a lock after construction. All
/// costs are linear in the inventory being built; no operation scans the
/// committed registry, because replacement evidence comes from the event's
/// port topology rather than from a comparison with the old machine.
@safe
public struct KernelHotplugInventory: ~Copyable, @unchecked Sendable {
  /// The devices of the inventory being built, in append order.
  private let devices: UnsafeMutablePointer<HardwareDevice>
  /// The replacement locations of the current publication.
  private let replaced: UnsafeMutablePointer<DeviceLocation>
  /// How many devices and replacement locations fit: the boot-time limit.
  public let limit: Int
  /// How many devices the current publication holds.
  public private(set) var count = 0
  /// How many replacement locations the current publication holds.
  public private(set) var replacedCount = 0

  private static func alignedBytes(limit: Int, stride: Int) -> Int? {
    let product = limit.multipliedReportingOverflow(by: stride)
    guard !product.overflow else { return nil }
    let padded = product.partialValue.addingReportingOverflow(by: 15)
    guard !padded.overflow else { return nil }
    return padded.partialValue & ~15
  }

  /// Bytes of storage a publication buffer of `limit` devices needs,
  /// aligned to 16. Nil when the arithmetic overflows: such a machine
  /// cannot be represented, and composition must say so at boot rather
  /// than sizing a smaller truth.
  @_semantics("tarwin.context.any")
  public static func storageBytes(limit: Int) -> Int? {
    guard limit > 0, limit <= HardwareRegistry.maximumLimit else { return nil }
    guard let devices = alignedBytes(limit: limit, stride: MemoryLayout<HardwareDevice>.stride),
      let locations = alignedBytes(limit: limit, stride: MemoryLayout<DeviceLocation>.stride)
    else { return nil }
    let total = devices.addingReportingOverflow(by: locations)
    guard !total.overflow else { return nil }
    return total.partialValue
  }

  /// `storage` is exclusively the buffer's from here on: at least
  /// `storageBytes(limit:)` bytes at a 16-byte aligned address, kept
  /// mapped and untouched by anyone else for as long as the buffer
  /// exists. The devices region comes first, then the replacement
  /// locations; both are bound and fully initialized here, so later writes
  /// are assignments rather than initialization of raw memory.
  // Invariant: The caller's promise above, taken once. Each carve stays
  // inside `storage` because the sizes summed here are exactly the ones
  // `storageBytes` summed, and each region is 16-byte aligned, which
  // satisfies both element types.
  @_semantics("tarwin.context.any")
  public init?(limit: Int, storage: UnsafeMutableRawBufferPointer) {
    guard let bytes = Self.storageBytes(limit: limit), storage.count >= bytes,
      let base = storage.baseAddress
    else { return nil }
    guard (unsafe UInt(bitPattern: base)) & 15 == 0 else { return nil }
    let blank = HardwareDevice(
      location: .firmware(0), parent: nil, stable: StableDeviceID(high: 0, low: 0), identity: 0,
      deviceClass: 0, group: nil, mmio: MmioApertureList(), wiredInterrupts: 0, powerStates: 0,
      wakeCapable: false)
    guard let deviceBytes = Self.alignedBytes(
      limit: limit, stride: MemoryLayout<HardwareDevice>.stride)
    else { return nil }
    self.limit = limit
    let deviceRegion = unsafe base.bindMemory(to: HardwareDevice.self, capacity: limit)
    unsafe deviceRegion.initialize(repeating: blank, count: limit)
    let locationRegion = unsafe (base + deviceBytes).bindMemory(
      to: DeviceLocation.self, capacity: limit)
    unsafe locationRegion.initialize(repeating: .firmware(0), count: limit)
    unsafe self.devices = deviceRegion
    unsafe self.replaced = locationRegion
  }

  /// Discard the current publication's evidence. Called when enumeration
  /// of a new machine generation begins, after any earlier publication has
  /// left the kernel boundary.
  @_semantics("tarwin.context.any")
  public mutating func begin() {
    count = 0
    replacedCount = 0
  }

  /// Append one device of the complete machine inventory, parent before
  /// child. False — with the publication unchanged apart from the devices
  /// already accepted — when the boot-time capacity is reached: the
  /// inventory cannot be represented whole, and a partial machine must
  /// never be staged because staging is a complete-machine comparison
  /// that would remove every device the truncation omitted.
  // Invariant: `count` never exceeds `limit`; each write lands in a slot
  // of the pinned region the initializer was promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func append(_ device: HardwareDevice) -> Bool {
    guard count < limit else { return false }
    unsafe (devices + count).pointee = device
    count += 1
    return true
  }

  /// Fill one complete publication from an already enumerated parent-first
  /// device buffer, then apply `markReplaced`. This is the nonallocating
  /// handoff composition uses after a firmware/PCI owner has constructed its
  /// machine evidence before kernel admission is frozen. False means the
  /// boot-time capacity could not represent the whole machine; the buffer is
  /// reset to empty because a partial machine must never be staged as a
  /// complete inventory.
  // Invariant: Exactly the append/markReplaced invariants below; the reset
  // on overflow restores the same empty state as `begin`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func fill(
    devices: UnsafeBufferPointer<HardwareDevice>,
    downstream: (DeviceLocation) -> Bool
  ) -> Bool {
    begin()
    for device in devices {
      guard append(device) else {
        begin()
        return false
      }
    }
    markReplaced(downstream: downstream)
    return true
  }

  /// Apply the generation rule of the event's port: `downstream` answers
  /// whether a location lies in the hierarchy below the port whose slot
  /// reported the event being published, and every such device in the
  /// inventory is listed as replaced. Enumeration reads this after all
  /// appends, so exactly one pass decides the whole publication.
  ///
  /// The list holds locations rather than device content because
  /// `HardwareRegistry.stage` matches them against both generations
  /// itself. A location absent from the committed machine is inert; a
  /// location whose hardware changed is already removed by content
  /// comparison. What remains — identical hardware at an identical
  /// address — is precisely the remove/reinsert generation a content
  /// comparison cannot see, and slot power evidence is the only truth
  /// that separates it.
  ///
  /// The replacement region is sized with the device region, so this
  /// operation cannot fail: no inventory can hold more downstream devices
  /// than devices.
  // Invariant: `replacedCount` never exceeds `count`, which never exceeds
  // `limit`.
  @_semantics("tarwin.context.any")
  public mutating func markReplaced(downstream: (DeviceLocation) -> Bool) {
    replacedCount = 0
    var index = 0
    while index < count {
      let location = unsafe (devices + index).pointee.location
      if downstream(location) {
        unsafe (replaced + replacedCount).pointee = location
        replacedCount += 1
      }
      index += 1
    }
  }

  /// The publication value for `KernelDeviceSpace.publishHotplug`, valid
  /// until the next `begin`. `reason` is the event's removal evidence:
  /// `.orderly` for a removal the driver-stop handshake completed,
  /// `.surprise` for one the hardware decided alone. Arrival publications
  /// carry either; the registry uses it only to label removal events.
  // Invariant: Both regions are alive by the initializer's contract and
  // are not written again before `begin`, which the composition runs only
  // after the boundary has consumed this value.
  @_semantics("tarwin.context.any")
  public func publication(reason: Unplug) -> DeviceHotplugInventory {
    unsafe DeviceHotplugInventory(
      devices: UnsafeBufferPointer(start: devices, count: count),
      replaced: UnsafeBufferPointer(start: replaced, count: replacedCount),
      removalReason: reason)
  }
}
