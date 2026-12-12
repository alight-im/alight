import TarwinFirmware

// Dynamic control-method battery input (ACPI 6.5 §10.2.1). Firmware notifies
// one battery device when mutable status, static information, maintenance
// data or a power-threshold trip changes. This fixed table is the routing and
// fail-closed validity boundary; AML evaluation and replacement commit remain
// serialized machine composition.

/// The binding of one battery namespace device to its compact battery row.
public struct AcpiBatteryEventBinding: Equatable, Sendable {
  public let node: AcpiNodeID
  public let battery: UInt32

  public init(node: AcpiNodeID, battery: UInt32) {
    self.node = node
    self.battery = battery
  }
}

/// Fixed slot storage of `AcpiBatteryEventTable`. Callers pin and zero-init
/// the slots; the table owns their intrusive links after validation.
public struct AcpiBatteryEventSlot {
  fileprivate var binding: AcpiBatteryEventBinding?
  fileprivate var status: AcpiBatteryStatus?
  fileprivate var statusValid = false
  fileprivate var maintenance: AcpiBatteryMaintenanceData?
  fileprivate var maintenanceValid = false
  fileprivate var informationValid = false
  fileprivate var nextFree = 0
  fileprivate var nodePrevious = -1, nodeNext = -1
  fileprivate var batteryPrevious = -1, batteryNext = -1
  public init() {}
}

/// The live validity state of one bound battery. A nil sample with false
/// validity is not a zero or stale sample; no trustworthy input is currently
/// committed, either because none was bound or because firmware reported a
/// change whose replacement has not been read successfully.
public struct AcpiBatteryLiveState: Equatable, Sendable {
  public let status: AcpiBatteryStatus?
  public let statusValid: Bool
  public let maintenance: AcpiBatteryMaintenanceData?
  public let maintenanceValid: Bool
  public let informationValid: Bool

  public init(
    status: AcpiBatteryStatus?, statusValid: Bool,
    maintenance: AcpiBatteryMaintenanceData?, maintenanceValid: Bool,
    informationValid: Bool
  ) {
    self.status = status
    self.statusValid = statusValid
    self.maintenance = maintenance
    self.maintenanceValid = maintenanceValid
    self.informationValid = informationValid
  }
}

/// What one control-method battery Notify did.
public enum AcpiBatteryNotifyOutcome: Equatable, Sendable {
  /// The node has no live binding.
  case unboundNode
  /// The value is outside ACPI's battery notification meanings.
  case unsupportedNotify(UInt64)
  /// Notify 0x80 re-read `_BST` and the exact sample did not change.
  case statusUnchanged(battery: UInt32, status: AcpiBatteryStatus)
  /// Notify 0x80 re-read `_BST` and the exact sample changed, or valid input
  /// returned after an invalid interval.
  case statusChanged(battery: UInt32, status: AcpiBatteryStatus)
  /// Firmware reported status input changed but its replacement could not be
  /// evaluated or trusted. No stale sample remains valid.
  case statusInvalidated(battery: UInt32, failure: AcpiBatteryFailure)
  /// Notify 0x81: static `_BIF`/`_BIX` information changed. The previously
  /// committed row is invalid until composition evaluates and commits the
  /// replacement and calls `commitInformation`.
  case informationChanged(battery: UInt32)
  /// Notify 0x82 re-read `_BMD` and the exact data did not change.
  case maintenanceUnchanged(battery: UInt32, data: AcpiBatteryMaintenanceData)
  /// Notify 0x82 re-read `_BMD` and the exact data changed, or valid input
  /// returned after an invalid interval.
  case maintenanceChanged(battery: UInt32, data: AcpiBatteryMaintenanceData)
  /// Firmware reported maintenance input changed but its replacement could
  /// not be evaluated or trusted. No stale data remains valid.
  case maintenanceInvalidated(battery: UInt32, failure: AcpiBatteryFailure)
  /// Notify 0x83: a battery power threshold programmed through `_BPT` was
  /// crossed. There is no object to re-read for this event.
  case powerThresholdCrossed(battery: UInt32)
}

/// The fixed dispatch and validity table for control-method battery events.
/// Namespace nodes and compact battery rows have separate power-of-two hash
/// indexes, so dispatch and lookup follow one short chain rather than empty
/// capacity or unrelated batteries. The table performs no locking and no
/// allocation; composition serializes it with AML evaluation and the power
/// service's battery row replacement.
public struct AcpiBatteryEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiBatteryEventSlot>
  private let nodeBuckets: UnsafeMutableBufferPointer<Int>
  private let batteryBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  public private(set) var count = 0

  /// `slots` is caller-pinned fixed empty storage. Both bucket tables are
  /// caller-pinned power-of-two storage initialized to -1 and sized with the
  /// slot count, keeping collision chains short without scanning capacity.
  public init?(
    slots: UnsafeMutableBufferPointer<AcpiBatteryEventSlot>,
    nodeBuckets: UnsafeMutableBufferPointer<Int>,
    batteryBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard nodeBuckets.count > 0, nodeBuckets.count & (nodeBuckets.count - 1) == 0,
      batteryBuckets.count == nodeBuckets.count
    else { return nil }
    for bucket in 0..<nodeBuckets.count {
      guard nodeBuckets[bucket] == -1, batteryBuckets[bucket] == -1 else { return nil }
    }
    for index in 0..<slots.count {
      guard slots[index].binding == nil, slots[index].status == nil,
        slots[index].maintenance == nil, !slots[index].statusValid,
        !slots[index].maintenanceValid, !slots[index].informationValid,
        slots[index].nextFree == 0,
        slots[index].nodePrevious == -1, slots[index].nodeNext == -1,
        slots[index].batteryPrevious == -1, slots[index].batteryNext == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].nextFree = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.nodeBuckets = nodeBuckets
    self.batteryBuckets = batteryBuckets
  }

  private func nodeBucket(_ node: AcpiNodeID) -> Int {
    let index = UInt64(UInt32(bitPattern: node.index))
    let generation = UInt64(node.generation)
    let mixed = index ^ generation &* 0x9e37_79b9_7f4a_7c15
    return Int(mixed & UInt64(nodeBuckets.count - 1))
  }

  private func batteryBucket(_ battery: UInt32) -> Int {
    Int((UInt64(battery) &* 0x9e37_79b9) & UInt64(batteryBuckets.count - 1))
  }

  private mutating func link(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiBatteryEventSlot, Int>,
    next: WritableKeyPath<AcpiBatteryEventSlot, Int>
  ) {
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = buckets[bucket]
    if buckets[bucket] >= 0 { slots[buckets[bucket]][keyPath: previous] = slot }
    buckets[bucket] = slot
  }

  private mutating func unlink(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiBatteryEventSlot, Int>,
    next: WritableKeyPath<AcpiBatteryEventSlot, Int>
  ) {
    let before = slots[slot][keyPath: previous]
    let after = slots[slot][keyPath: next]
    if before >= 0 {
      slots[before][keyPath: next] = after
    } else {
      buckets[bucket] = after
    }
    if after >= 0 { slots[after][keyPath: previous] = before }
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = -1
  }

  private func nodeSlot(_ node: AcpiNodeID) -> Int? {
    var slot = nodeBuckets[nodeBucket(node)]
    while slot >= 0 {
      if slots[slot].binding?.node == node { return slot }
      slot = slots[slot].nodeNext
    }
    return nil
  }

  private func batterySlot(_ battery: UInt32) -> Int? {
    var slot = batteryBuckets[batteryBucket(battery)]
    while slot >= 0 {
      if slots[slot].binding?.battery == battery { return slot }
      slot = slots[slot].batteryNext
    }
    return nil
  }

  /// The live binding of one namespace node or compact battery row.
  public func binding(node: AcpiNodeID) -> AcpiBatteryEventBinding? {
    guard let found = nodeSlot(node) else { return nil }
    return slots[found].binding
  }

  public func binding(battery: UInt32) -> AcpiBatteryEventBinding? {
    guard let found = batterySlot(battery) else { return nil }
    return slots[found].binding
  }

  /// The complete live validity state of one compact battery row, or nil
  /// when no live binding names it.
  public func state(battery: UInt32) -> AcpiBatteryLiveState? {
    guard let found = batterySlot(battery) else { return nil }
    return AcpiBatteryLiveState(
      status: slots[found].statusValid ? slots[found].status : nil,
      statusValid: slots[found].statusValid,
      maintenance: slots[found].maintenanceValid ? slots[found].maintenance : nil,
      maintenanceValid: slots[found].maintenanceValid,
      informationValid: slots[found].informationValid)
  }

  /// Bind one namespace node and compact battery row. Duplicate routes and a
  /// full table are refused without mutation. Nil status or maintenance input
  /// is valid only as the explicit absence of trustworthy input: it is never
  /// published as a zero or stale sample. `informationValid` false represents
  /// boot static information already known to be unreadable.
  @discardableResult
  public mutating func bind(
    node: AcpiNodeID, battery: UInt32,
    status: AcpiBatteryStatus?, maintenance: AcpiBatteryMaintenanceData?,
    informationValid: Bool
  ) -> Bool {
    guard freeHead >= 0, nodeSlot(node) == nil, batterySlot(battery) == nil else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].binding = AcpiBatteryEventBinding(node: node, battery: battery)
    slots[slot].status = status
    slots[slot].statusValid = status != nil
    slots[slot].maintenance = maintenance
    slots[slot].maintenanceValid = maintenance != nil
    slots[slot].informationValid = informationValid
    link(
      slot, bucket: nodeBucket(node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    link(
      slot, bucket: batteryBucket(battery), buckets: batteryBuckets,
      previous: \.batteryPrevious, next: \.batteryNext)
    count += 1
    return true
  }

  /// Remove one compact battery row's binding, normally when machine
  /// composition removes the row itself rather than the persistent bay.
  @discardableResult
  public mutating func unbind(battery: UInt32) -> Bool {
    guard let slot = batterySlot(battery), let binding = slots[slot].binding else { return false }
    unlink(
      slot, bucket: nodeBucket(binding.node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    unlink(
      slot, bucket: batteryBucket(battery), buckets: batteryBuckets,
      previous: \.batteryPrevious, next: \.batteryNext)
    slots[slot].binding = nil
    slots[slot].status = nil
    slots[slot].statusValid = false
    slots[slot].maintenance = nil
    slots[slot].maintenanceValid = false
    slots[slot].informationValid = false
    slots[slot].nextFree = freeHead
    freeHead = slot
    count -= 1
    return true
  }

  /// Mark replacement static information committed. Composition calls this
  /// only after `acpiEvaluateBatteryInformation` succeeded and the complete
  /// row/string replacement (or removal evidence) became visible atomically.
  @discardableResult
  public mutating func commitInformation(battery: UInt32) -> Bool {
    guard let slot = batterySlot(battery) else { return false }
    slots[slot].informationValid = true
    return true
  }

  /// Handle one battery-device Notify. ACPI defines 0x80 as mutable `_BST`
  /// input changed, 0x81 as static `_BIF`/`_BIX` input changed, 0x82 as
  /// `_BMD` status input changed and 0x83 as a power-threshold crossing.
  /// Mutable re-reads are atomic replacements: success publishes exactly the
  /// new sample, while evaluation or malformed-input failure clears validity
  /// rather than retaining a stale sample. Static information is marked
  /// invalid immediately because firmware has said the committed row no
  /// longer describes the battery; composition re-evaluates it through
  /// `acpiEvaluateBatteryInformation` and commits the result before calling
  /// `commitInformation`.
  public mutating func notify<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, value: UInt64
  ) -> AcpiBatteryNotifyOutcome {
    guard let slot = nodeSlot(node), let binding = slots[slot].binding else {
      return .unboundNode
    }
    switch value {
    case 0x80:
      let before = slots[slot].statusValid ? slots[slot].status : nil
      switch acpiBatteryStatus(&acpi, battery: node) {
      case .success(let status):
        slots[slot].status = status
        slots[slot].statusValid = true
        if before == status {
          return .statusUnchanged(battery: binding.battery, status: status)
        }
        return .statusChanged(battery: binding.battery, status: status)
      case .failure(let failure):
        slots[slot].statusValid = false
        return .statusInvalidated(battery: binding.battery, failure: failure)
      }
    case 0x81:
      slots[slot].informationValid = false
      return .informationChanged(battery: binding.battery)
    case 0x82:
      let before = slots[slot].maintenanceValid ? slots[slot].maintenance : nil
      switch acpiBatteryMaintenanceData(&acpi, battery: node) {
      case .success(let data):
        slots[slot].maintenance = data
        slots[slot].maintenanceValid = true
        if before == data {
          return .maintenanceUnchanged(battery: binding.battery, data: data)
        }
        return .maintenanceChanged(battery: binding.battery, data: data)
      case .failure(let failure):
        slots[slot].maintenanceValid = false
        return .maintenanceInvalidated(battery: binding.battery, failure: failure)
      }
    case 0x83:
      return .powerThresholdCrossed(battery: binding.battery)
    default:
      return .unsupportedNotify(value)
    }
  }
}
