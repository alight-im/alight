import TarwinFirmware

// Dynamic ACPI power-meter input (ACPI 6.5 §10.4). Firmware notifies one
// meter when capabilities, a measurement trip, the hardware limit or the
// averaging interval changes, and when the hardware limit is enforced. This
// fixed table is the routing and fail-closed validity boundary; AML
// evaluation, trip-point reprogramming and replacement commit remain
// serialized machine composition.

/// The binding of one power-meter namespace device to its compact meter row.
public struct AcpiPowerMeterEventBinding: Equatable, Sendable {
  public let node: AcpiNodeID
  public let meter: UInt32

  public init(node: AcpiNodeID, meter: UInt32) {
    self.node = node
    self.meter = meter
  }
}

/// Fixed slot storage of `AcpiPowerMeterEventTable`. Callers pin and
/// zero-initialize the slots; the table owns their intrusive links after
/// validation.
public struct AcpiPowerMeterEventSlot {
  fileprivate var binding: AcpiPowerMeterEventBinding?
  fileprivate var measurement: UInt32?
  fileprivate var measurementValid = false
  fileprivate var hardwareLimit: UInt32?
  fileprivate var hardwareLimitValid = false
  fileprivate var averagingInterval: UInt32?
  fileprivate var averagingIntervalValid = false
  fileprivate var capabilitiesValid = false
  fileprivate var nextFree = 0
  fileprivate var nodePrevious = -1, nodeNext = -1
  fileprivate var meterPrevious = -1, meterNext = -1
  public init() {}
}

/// The live validity state of one bound power meter. A nil value with false
/// validity is not zero, unavailable or stale input; no trustworthy value is
/// currently committed. The all-ones DWORD remains valid input when firmware
/// reports it because ACPI defines it as the meter's unavailable marker.
public struct AcpiPowerMeterLiveState: Equatable, Sendable {
  public let measurement: UInt32?
  public let measurementValid: Bool
  public let hardwareLimit: UInt32?
  public let hardwareLimitValid: Bool
  public let averagingInterval: UInt32?
  public let averagingIntervalValid: Bool
  public let capabilitiesValid: Bool

  public init(
    measurement: UInt32?, measurementValid: Bool,
    hardwareLimit: UInt32?, hardwareLimitValid: Bool,
    averagingInterval: UInt32?, averagingIntervalValid: Bool,
    capabilitiesValid: Bool
  ) {
    self.measurement = measurement
    self.measurementValid = measurementValid
    self.hardwareLimit = hardwareLimit
    self.hardwareLimitValid = hardwareLimitValid
    self.averagingInterval = averagingInterval
    self.averagingIntervalValid = averagingIntervalValid
    self.capabilitiesValid = capabilitiesValid
  }
}

/// What one power-meter Notify did.
public enum AcpiPowerMeterNotifyOutcome: Equatable, Sendable {
  /// The node has no live binding.
  case unboundNode
  /// The value is outside ACPI's power-meter notification meanings.
  case unsupportedNotify(UInt64)
  /// Notify 0x80: `_PMC` capabilities changed. The previously committed
  /// capabilities are invalid until composition evaluates and commits the
  /// replacement and calls `commitCapabilities`.
  case capabilitiesChanged(meter: UInt32)
  /// Notify 0x81 re-read `_PMM` and the exact measurement did not change.
  case measurementUnchanged(meter: UInt32, measurement: UInt32)
  /// Notify 0x81 re-read `_PMM` and the exact measurement changed, or valid
  /// input returned after an invalid interval.
  case measurementChanged(meter: UInt32, measurement: UInt32)
  /// Firmware reported measurement input changed but its replacement could
  /// not be evaluated or trusted. No stale measurement remains valid.
  case measurementInvalidated(meter: UInt32, failure: AcpiPowerMeterFailure)
  /// Notify 0x82 re-read `_GHL` and the exact hardware limit did not change.
  case hardwareLimitUnchanged(meter: UInt32, limit: UInt32)
  /// Notify 0x82 re-read `_GHL` and the exact hardware limit changed, or
  /// valid input returned after an invalid interval.
  case hardwareLimitChanged(meter: UInt32, limit: UInt32)
  /// Firmware reported hardware-limit input changed but its replacement
  /// could not be evaluated or trusted. No stale limit remains valid.
  case hardwareLimitInvalidated(meter: UInt32, failure: AcpiPowerMeterFailure)
  /// Notify 0x83: the hardware power limit was enforced. There is no object
  /// to re-read for this event.
  case hardwareLimitEnforced(meter: UInt32)
  /// Notify 0x84 re-read `_GAI` and the exact averaging interval did not
  /// change.
  case averagingIntervalUnchanged(meter: UInt32, interval: UInt32)
  /// Notify 0x84 re-read `_GAI` and the exact averaging interval changed, or
  /// valid input returned after an invalid interval.
  case averagingIntervalChanged(meter: UInt32, interval: UInt32)
  /// Firmware reported averaging-interval input changed but its replacement
  /// could not be evaluated or trusted. No stale interval remains valid.
  case averagingIntervalInvalidated(meter: UInt32, failure: AcpiPowerMeterFailure)
}

/// The fixed dispatch and validity table for ACPI power-meter events.
/// Namespace nodes and compact meter rows have separate power-of-two hash
/// indexes, so dispatch and lookup follow one short chain rather than empty
/// capacity or unrelated meters. The table performs no locking and no
/// allocation; composition serializes it with AML evaluation, trip-point
/// programming and power-meter capability replacement.
public struct AcpiPowerMeterEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiPowerMeterEventSlot>
  private let nodeBuckets: UnsafeMutableBufferPointer<Int>
  private let meterBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  public private(set) var count = 0

  /// `slots` is caller-pinned fixed empty storage. Both bucket tables are
  /// caller-pinned power-of-two storage initialized to -1 and sized with the
  /// slot count, keeping collision chains short without scanning capacity.
  public init?(
    slots: UnsafeMutableBufferPointer<AcpiPowerMeterEventSlot>,
    nodeBuckets: UnsafeMutableBufferPointer<Int>,
    meterBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard nodeBuckets.count > 0, nodeBuckets.count & (nodeBuckets.count - 1) == 0,
      meterBuckets.count == nodeBuckets.count
    else { return nil }
    for bucket in 0..<nodeBuckets.count {
      guard nodeBuckets[bucket] == -1, meterBuckets[bucket] == -1 else { return nil }
    }
    for index in 0..<slots.count {
      guard slots[index].binding == nil, slots[index].measurement == nil,
        slots[index].hardwareLimit == nil, slots[index].averagingInterval == nil,
        !slots[index].measurementValid, !slots[index].hardwareLimitValid,
        !slots[index].averagingIntervalValid, !slots[index].capabilitiesValid,
        slots[index].nextFree == 0,
        slots[index].nodePrevious == -1, slots[index].nodeNext == -1,
        slots[index].meterPrevious == -1, slots[index].meterNext == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].nextFree = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.nodeBuckets = nodeBuckets
    self.meterBuckets = meterBuckets
  }

  private func nodeBucket(_ node: AcpiNodeID) -> Int {
    let index = UInt64(UInt32(bitPattern: node.index))
    let generation = UInt64(node.generation)
    let mixed = index ^ generation &* 0x9e37_79b9_7f4a_7c15
    return Int(mixed & UInt64(nodeBuckets.count - 1))
  }

  private func meterBucket(_ meter: UInt32) -> Int {
    Int((UInt64(meter) &* 0x9e37_79b9) & UInt64(meterBuckets.count - 1))
  }

  private mutating func link(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiPowerMeterEventSlot, Int>,
    next: WritableKeyPath<AcpiPowerMeterEventSlot, Int>
  ) {
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = buckets[bucket]
    if buckets[bucket] >= 0 { slots[buckets[bucket]][keyPath: previous] = slot }
    buckets[bucket] = slot
  }

  private mutating func unlink(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiPowerMeterEventSlot, Int>,
    next: WritableKeyPath<AcpiPowerMeterEventSlot, Int>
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

  private func meterSlot(_ meter: UInt32) -> Int? {
    var slot = meterBuckets[meterBucket(meter)]
    while slot >= 0 {
      if slots[slot].binding?.meter == meter { return slot }
      slot = slots[slot].meterNext
    }
    return nil
  }

  /// The live binding of one namespace node or compact meter row.
  public func binding(node: AcpiNodeID) -> AcpiPowerMeterEventBinding? {
    guard let found = nodeSlot(node) else { return nil }
    return slots[found].binding
  }

  public func binding(meter: UInt32) -> AcpiPowerMeterEventBinding? {
    guard let found = meterSlot(meter) else { return nil }
    return slots[found].binding
  }

  /// The complete live validity state of one compact meter row, or nil when
  /// no live binding names it.
  public func state(meter: UInt32) -> AcpiPowerMeterLiveState? {
    guard let found = meterSlot(meter) else { return nil }
    return AcpiPowerMeterLiveState(
      measurement: slots[found].measurementValid ? slots[found].measurement : nil,
      measurementValid: slots[found].measurementValid,
      hardwareLimit: slots[found].hardwareLimitValid ? slots[found].hardwareLimit : nil,
      hardwareLimitValid: slots[found].hardwareLimitValid,
      averagingInterval: slots[found].averagingIntervalValid ? slots[found].averagingInterval : nil,
      averagingIntervalValid: slots[found].averagingIntervalValid,
      capabilitiesValid: slots[found].capabilitiesValid)
  }

  /// Bind one namespace node and compact meter row. Duplicate routes and a
  /// full table are refused without mutation. Nil runtime input is valid only
  /// as the explicit absence of trustworthy input: it is never published as a
  /// zero, unavailable or stale value. `capabilitiesValid` false represents
  /// boot capabilities already known to be unreadable.
  @discardableResult
  public mutating func bind(
    node: AcpiNodeID, meter: UInt32,
    measurement: UInt32?, hardwareLimit: UInt32?, averagingInterval: UInt32?,
    capabilitiesValid: Bool
  ) -> Bool {
    guard freeHead >= 0, nodeSlot(node) == nil, meterSlot(meter) == nil else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].binding = AcpiPowerMeterEventBinding(node: node, meter: meter)
    slots[slot].measurement = measurement
    slots[slot].measurementValid = measurement != nil
    slots[slot].hardwareLimit = hardwareLimit
    slots[slot].hardwareLimitValid = hardwareLimit != nil
    slots[slot].averagingInterval = averagingInterval
    slots[slot].averagingIntervalValid = averagingInterval != nil
    slots[slot].capabilitiesValid = capabilitiesValid
    link(
      slot, bucket: nodeBucket(node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    link(
      slot, bucket: meterBucket(meter), buckets: meterBuckets,
      previous: \.meterPrevious, next: \.meterNext)
    count += 1
    return true
  }

  /// Remove one compact meter row's binding, normally when machine
  /// composition removes the row itself.
  @discardableResult
  public mutating func unbind(meter: UInt32) -> Bool {
    guard let slot = meterSlot(meter), let binding = slots[slot].binding else { return false }
    unlink(
      slot, bucket: nodeBucket(binding.node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    unlink(
      slot, bucket: meterBucket(meter), buckets: meterBuckets,
      previous: \.meterPrevious, next: \.meterNext)
    slots[slot].binding = nil
    slots[slot].measurement = nil
    slots[slot].measurementValid = false
    slots[slot].hardwareLimit = nil
    slots[slot].hardwareLimitValid = false
    slots[slot].averagingInterval = nil
    slots[slot].averagingIntervalValid = false
    slots[slot].capabilitiesValid = false
    slots[slot].nextFree = freeHead
    freeHead = slot
    count -= 1
    return true
  }

  /// Mark replacement capabilities committed. Composition calls this only
  /// after `acpiEvaluatePowerMeterCapabilities` succeeded and the complete
  /// capability/string replacement (or removal evidence) became visible
  /// atomically.
  @discardableResult
  public mutating func commitCapabilities(meter: UInt32) -> Bool {
    guard let slot = meterSlot(meter) else { return false }
    slots[slot].capabilitiesValid = true
    return true
  }

  /// Handle one power-meter Notify. ACPI defines 0x80 as `_PMC` capabilities
  /// changed, 0x81 as a trip-point crossing that must re-read `_PMM`, 0x82 as
  /// a hardware-limit change that must re-read `_GHL`, 0x83 as hardware-limit
  /// enforcement and 0x84 as an averaging-interval change that must re-read
  /// `_GAI`. Runtime re-reads are atomic replacements: success publishes
  /// exactly the new DWORD, while evaluation or malformed-input failure
  /// clears validity rather than retaining a stale value.
  public mutating func notify<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, value: UInt64
  ) -> AcpiPowerMeterNotifyOutcome {
    guard let slot = nodeSlot(node), let binding = slots[slot].binding else {
      return .unboundNode
    }
    switch value {
    case 0x80:
      slots[slot].capabilitiesValid = false
      return .capabilitiesChanged(meter: binding.meter)
    case 0x81:
      let before = slots[slot].measurementValid ? slots[slot].measurement : nil
      switch acpiPowerMeterMeasurement(&acpi, meter: node) {
      case .success(let measurement):
        slots[slot].measurement = measurement
        slots[slot].measurementValid = true
        if before == measurement {
          return .measurementUnchanged(meter: binding.meter, measurement: measurement)
        }
        return .measurementChanged(meter: binding.meter, measurement: measurement)
      case .failure(let failure):
        slots[slot].measurementValid = false
        return .measurementInvalidated(meter: binding.meter, failure: failure)
      }
    case 0x82:
      let before = slots[slot].hardwareLimitValid ? slots[slot].hardwareLimit : nil
      switch acpiPowerMeterHardwareLimit(&acpi, meter: node) {
      case .success(let limit):
        slots[slot].hardwareLimit = limit
        slots[slot].hardwareLimitValid = true
        if before == limit {
          return .hardwareLimitUnchanged(meter: binding.meter, limit: limit)
        }
        return .hardwareLimitChanged(meter: binding.meter, limit: limit)
      case .failure(let failure):
        slots[slot].hardwareLimitValid = false
        return .hardwareLimitInvalidated(meter: binding.meter, failure: failure)
      }
    case 0x83:
      return .hardwareLimitEnforced(meter: binding.meter)
    case 0x84:
      let before = slots[slot].averagingIntervalValid ? slots[slot].averagingInterval : nil
      switch acpiPowerMeterAveragingInterval(&acpi, meter: node) {
      case .success(let interval):
        slots[slot].averagingInterval = interval
        slots[slot].averagingIntervalValid = true
        if before == interval {
          return .averagingIntervalUnchanged(meter: binding.meter, interval: interval)
        }
        return .averagingIntervalChanged(meter: binding.meter, interval: interval)
      case .failure(let failure):
        slots[slot].averagingIntervalValid = false
        return .averagingIntervalInvalidated(meter: binding.meter, failure: failure)
      }
    default:
      return .unsupportedNotify(value)
    }
  }
}
