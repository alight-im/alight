import TarwinFirmware

// Dynamic ACPI power-source input (ACPI 6.5 §10.3). Firmware uses Bus Check
// on one power source when `_PIF` information may have changed, the
// power-source-specific 0x80 notification when online input may have changed,
// and 0x83 when `_PCS` current output may have changed. This fixed table is
// the routing and fail-closed validity boundary; AML evaluation, replacement
// publication, threshold programming and supply policy remain serialized
// machine composition.

/// The binding of one power-source namespace device to its compact source row.
public struct AcpiPowerSourceEventBinding: Equatable, Sendable {
  public let node: AcpiNodeID
  public let source: UInt32

  public init(node: AcpiNodeID, source: UInt32) {
    self.node = node
    self.source = source
  }
}

/// Fixed slot storage of `AcpiPowerSourceEventTable`. Callers pin and
/// zero-initialize the slots; the table owns their intrusive links after
/// validation.
public struct AcpiPowerSourceEventSlot {
  fileprivate var binding: AcpiPowerSourceEventBinding?
  fileprivate var online = false
  fileprivate var onlineValid = false
  fileprivate var currentOutput: UInt32?
  fileprivate var currentOutputValid = false
  fileprivate var informationValid = false
  fileprivate var nextFree = 0
  fileprivate var nodePrevious = -1, nodeNext = -1
  fileprivate var sourcePrevious = -1, sourceNext = -1
  public init() {}
}

/// The live validity state of one bound power source. False validity means
/// no trustworthy input is committed; it is not offline, zero output or stale
/// static information. `_PCS`'s all-ones DWORD remains valid input when
/// firmware reports it because ACPI defines it as the unavailable marker.
public struct AcpiPowerSourceLiveState: Equatable, Sendable {
  public let online: Bool
  public let onlineValid: Bool
  public let currentOutputMilliwatts: UInt32?
  public let currentOutputValid: Bool
  public let informationValid: Bool

  public init(
    online: Bool, onlineValid: Bool,
    currentOutputMilliwatts: UInt32?, currentOutputValid: Bool,
    informationValid: Bool
  ) {
    self.online = online
    self.onlineValid = onlineValid
    self.currentOutputMilliwatts = currentOutputMilliwatts
    self.currentOutputValid = currentOutputValid
    self.informationValid = informationValid
  }
}

/// What one power-source Notify did.
public enum AcpiPowerSourceNotifyOutcome: Equatable, Sendable {
  /// The node has no live binding.
  case unboundNode
  /// The value is outside the power-source notifications this table routes.
  case unsupportedNotify(UInt64)
  /// Bus Check: `_PIF` information changed. The previously committed
  /// information is invalid until composition evaluates and publishes the
  /// replacement and calls `commitInformation`.
  case informationChanged(source: UInt32)
  /// Notify 0x80 re-read `_PSR` and the exact online state did not change.
  case onlineUnchanged(source: UInt32, online: Bool)
  /// Notify 0x80 re-read `_PSR` and the exact online state changed, or valid
  /// input returned after an invalid interval.
  case onlineChanged(source: UInt32, online: Bool)
  /// Firmware reported online input changed but its replacement could not be
  /// evaluated or trusted. No stale online state remains valid.
  case onlineInvalidated(source: UInt32, failure: AcpiPowerSourceFailure)
  /// Notify 0x83 re-read `_PCS` and the exact current output did not change.
  case currentOutputUnchanged(source: UInt32, output: UInt32)
  /// Notify 0x83 re-read `_PCS` and the exact current output changed, or
  /// valid input returned after an invalid interval.
  case currentOutputChanged(source: UInt32, output: UInt32)
  /// Firmware reported current-output input changed but its replacement
  /// could not be evaluated or trusted. No stale output remains valid.
  case currentOutputInvalidated(source: UInt32, failure: AcpiPowerSourceFailure)
}

/// The fixed dispatch and validity table for ACPI power-source events.
/// Namespace nodes and compact source rows have separate power-of-two hash
/// indexes, so dispatch and lookup follow one short chain rather than empty
/// capacity or unrelated sources. The table performs no locking and no
/// allocation; composition serializes it with AML evaluation, replacement
/// publication and power-supply policy.
public struct AcpiPowerSourceEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiPowerSourceEventSlot>
  private let nodeBuckets: UnsafeMutableBufferPointer<Int>
  private let sourceBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  public private(set) var count = 0

  /// `slots` is caller-pinned fixed empty storage. Both bucket tables are
  /// caller-pinned power-of-two storage initialized to -1 and sized with the
  /// slot count, keeping collision chains short without scanning capacity.
  public init?(
    slots: UnsafeMutableBufferPointer<AcpiPowerSourceEventSlot>,
    nodeBuckets: UnsafeMutableBufferPointer<Int>,
    sourceBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard nodeBuckets.count > 0, nodeBuckets.count & (nodeBuckets.count - 1) == 0,
      sourceBuckets.count == nodeBuckets.count
    else { return nil }
    for bucket in 0..<nodeBuckets.count {
      guard nodeBuckets[bucket] == -1, sourceBuckets[bucket] == -1 else { return nil }
    }
    for index in 0..<slots.count {
      guard slots[index].binding == nil, !slots[index].online,
        !slots[index].onlineValid, slots[index].currentOutput == nil,
        !slots[index].currentOutputValid, !slots[index].informationValid,
        slots[index].nextFree == 0,
        slots[index].nodePrevious == -1, slots[index].nodeNext == -1,
        slots[index].sourcePrevious == -1, slots[index].sourceNext == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].nextFree = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.nodeBuckets = nodeBuckets
    self.sourceBuckets = sourceBuckets
  }

  private func nodeBucket(_ node: AcpiNodeID) -> Int {
    let index = UInt64(UInt32(bitPattern: node.index))
    let generation = UInt64(node.generation)
    let mixed = index ^ generation &* 0x9e37_79b9_7f4a_7c15
    return Int(mixed & UInt64(nodeBuckets.count - 1))
  }

  private func sourceBucket(_ source: UInt32) -> Int {
    Int((UInt64(source) &* 0x9e37_79b9) & UInt64(sourceBuckets.count - 1))
  }

  private mutating func link(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiPowerSourceEventSlot, Int>,
    next: WritableKeyPath<AcpiPowerSourceEventSlot, Int>
  ) {
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = buckets[bucket]
    if buckets[bucket] >= 0 { slots[buckets[bucket]][keyPath: previous] = slot }
    buckets[bucket] = slot
  }

  private mutating func unlink(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiPowerSourceEventSlot, Int>,
    next: WritableKeyPath<AcpiPowerSourceEventSlot, Int>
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

  private func sourceSlot(_ source: UInt32) -> Int? {
    var slot = sourceBuckets[sourceBucket(source)]
    while slot >= 0 {
      if slots[slot].binding?.source == source { return slot }
      slot = slots[slot].sourceNext
    }
    return nil
  }

  /// The live binding of one namespace node or compact source row.
  public func binding(node: AcpiNodeID) -> AcpiPowerSourceEventBinding? {
    guard let found = nodeSlot(node) else { return nil }
    return slots[found].binding
  }

  public func binding(source: UInt32) -> AcpiPowerSourceEventBinding? {
    guard let found = sourceSlot(source) else { return nil }
    return slots[found].binding
  }

  /// The complete live validity state of one compact source row, or nil
  /// when no live binding names it.
  public func state(source: UInt32) -> AcpiPowerSourceLiveState? {
    guard let found = sourceSlot(source) else { return nil }
    return AcpiPowerSourceLiveState(
      online: slots[found].onlineValid && slots[found].online,
      onlineValid: slots[found].onlineValid,
      currentOutputMilliwatts:
        slots[found].currentOutputValid ? slots[found].currentOutput : nil,
      currentOutputValid: slots[found].currentOutputValid,
      informationValid: slots[found].informationValid)
  }

  /// Bind one namespace node and compact source row. Duplicate routes and a
  /// full table are refused without mutation. Nil runtime input is valid only
  /// as the explicit absence of trustworthy input: it is never offline, zero
  /// output or stale information. `informationValid` false represents boot
  /// information already known to be absent or unreadable.
  @discardableResult
  public mutating func bind(
    node: AcpiNodeID, source: UInt32,
    online: Bool?, currentOutputMilliwatts: UInt32?, informationValid: Bool
  ) -> Bool {
    guard freeHead >= 0, nodeSlot(node) == nil, sourceSlot(source) == nil else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].binding = AcpiPowerSourceEventBinding(node: node, source: source)
    slots[slot].online = online ?? false
    slots[slot].onlineValid = online != nil
    slots[slot].currentOutput = currentOutputMilliwatts
    slots[slot].currentOutputValid = currentOutputMilliwatts != nil
    slots[slot].informationValid = informationValid
    link(
      slot, bucket: nodeBucket(node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    link(
      slot, bucket: sourceBucket(source), buckets: sourceBuckets,
      previous: \.sourcePrevious, next: \.sourceNext)
    count += 1
    return true
  }

  /// Remove one compact source row's binding, normally when machine
  /// composition removes the row itself.
  @discardableResult
  public mutating func unbind(source: UInt32) -> Bool {
    guard let slot = sourceSlot(source), let binding = slots[slot].binding else { return false }
    unlink(
      slot, bucket: nodeBucket(binding.node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    unlink(
      slot, bucket: sourceBucket(source), buckets: sourceBuckets,
      previous: \.sourcePrevious, next: \.sourceNext)
    slots[slot].binding = nil
    slots[slot].online = false
    slots[slot].onlineValid = false
    slots[slot].currentOutput = nil
    slots[slot].currentOutputValid = false
    slots[slot].informationValid = false
    slots[slot].nextFree = freeHead
    freeHead = slot
    count -= 1
    return true
  }

  /// Mark replacement `_PIF` information committed. Composition calls this
  /// only after `acpiEvaluatePowerSourceInformation` succeeded and the
  /// complete information/string replacement (or absence evidence) became
  /// visible atomically.
  @discardableResult
  public mutating func commitInformation(source: UInt32) -> Bool {
    guard let slot = sourceSlot(source) else { return false }
    slots[slot].informationValid = true
    return true
  }

  /// Handle one power-source Notify. Bus Check invalidates committed `_PIF`
  /// information because ACPI directs composition to re-evaluate that object.
  /// Notify 0x80 atomically re-reads `_PSR`; Notify 0x83 atomically re-reads
  /// `_PCS`. Success publishes exactly the new state or DWORD, while
  /// evaluation, absence or malformed input clears only that input's validity
  /// rather than retaining a stale value.
  public mutating func notify<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, value: UInt64
  ) -> AcpiPowerSourceNotifyOutcome {
    guard let slot = nodeSlot(node), let binding = slots[slot].binding else {
      return .unboundNode
    }
    switch value {
    case 0:
      slots[slot].informationValid = false
      return .informationChanged(source: binding.source)
    case 0x80:
      let before = slots[slot].onlineValid ? slots[slot].online : nil
      switch acpiPowerSourceOnline(&acpi, powerSource: node) {
      case .success(let online):
        slots[slot].online = online
        slots[slot].onlineValid = true
        if before == online {
          return .onlineUnchanged(source: binding.source, online: online)
        }
        return .onlineChanged(source: binding.source, online: online)
      case .failure(let failure):
        slots[slot].onlineValid = false
        return .onlineInvalidated(source: binding.source, failure: failure)
      }
    case 0x83:
      let before = slots[slot].currentOutputValid ? slots[slot].currentOutput : nil
      switch acpiPowerSourceCurrentStatus(&acpi, powerSource: node) {
      case .success(let status):
        let output = status.currentOutputMilliwatts
        slots[slot].currentOutput = output
        slots[slot].currentOutputValid = true
        if before == output {
          return .currentOutputUnchanged(source: binding.source, output: output)
        }
        return .currentOutputChanged(source: binding.source, output: output)
      case .failure(let failure):
        slots[slot].currentOutputValid = false
        return .currentOutputInvalidated(source: binding.source, failure: failure)
      }
    default:
      return .unsupportedNotify(value)
    }
  }
}
