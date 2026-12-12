import TarwinFirmware

// Runtime power-resource accounting for ACPI low-power-idle resource
// dependencies (ACPI 6.5 §8.4.3.4). The `_RDI` decoder supplies immutable
// firmware evidence; this type joins it with the serialized power
// composition's live accounting. It performs no AML evaluation and no idle
// entry itself: the idle path asks whether the dependencies of one state are
// satisfied, while device power transitions committed through
// `acpiPlanPowerTransition` update the reference counts here under the same
// serialization.

/// The externally known control state of a traditional power resource.
///
/// Passive power resources have no `_STA` and therefore no value of this
/// type. A traditional resource is unknown until boot composition reads or
/// establishes its state; unknown is never positive evidence for an
/// OS-initiated idle dependency.
public enum AcpiIdleResourcePowerState: UInt8, Equatable, Sendable {
  case unknown = 0
  case off = 1
  case on = 2
}

/// The low-power-idle coordination scheme granted through the platform-wide
/// `_OSC` negotiation.
public enum AcpiIdleResourceCoordination: UInt8, Equatable, Sendable {
  /// The platform guarantees correctness and demotes a request whose
  /// resource dependencies are not satisfied.
  case platformCoordinated = 0
  /// OSPM guarantees that every traditional resource is off and every
  /// passive resource has a zero reference count before requesting the
  /// dependent state.
  case osInitiated = 1
}

/// What the live `_RDI` accounting says about one system-level idle state.
public enum AcpiIdleResourceAdmission: UInt8, Equatable, Sendable {
  /// Every dependency is satisfied.
  case enterable = 0
  /// Dependencies are unsatisfied, but the platform-coordinated contract
  /// permits the request and requires the platform to demote it.
  case platformDemotes = 1
  /// Dependencies are unsatisfied and OS-initiated semantics forbid the
  /// request.
  case blocked = 2
}

/// Serialized live accounting behind decoded `_RDI` evidence.
///
/// The value borrows the decoder's pinned dependency and reference slices.
/// `deviceReferences`, `externalReferences`, `powerStates`, `controlKinds`
/// and `nodeMarks` are caller-pinned direct-index storage with room for
/// `nodeCapacity` ACPI namespace indices. They need not be initialized by
/// the caller; construction initializes them completely after validating the
/// dependency tables. Keep every buffer pinned and unmutated outside this
/// value for its lifetime.
///
/// Device references are the number of devices whose committed hot power
/// state uses the resource through the supplied `_PR0`…`_PR3` topology.
/// External references are non-device-state retentions the composition knows
/// about, principally wake wiring, enumeration power, reset and platform
/// holds. They are counted rather than boolean because one resource can be
/// retained by several independent uses. In an OS-initiated machine the
/// admission query must be made in the same serialization that proves the
/// requesting processor is last down; ACPI's race semantics otherwise remain
/// the processor-idle composition's responsibility.
public struct AcpiIdleResourceRuntime: ~Copyable {
  private static let traditionalKind: UInt8 = 1
  private static let passiveKind: UInt8 = 2
  private static let oldMembership: UInt32 = 1
  private static let newMembership: UInt32 = 2
  private static let oldSeen: UInt32 = 4
  private static let newSeen: UInt32 = 8
  private static let markEpochMask: UInt32 = 0xffff_fff0

  /// Number of ACPI namespace indices this accounting can answer for.
  public let nodeCapacity: Int

  private let dependencies: UnsafeBufferPointer<AcpiIdleResourceDependency>
  private let powerResources: UnsafeBufferPointer<AcpiIdleResourcePowerReference>
  private let deviceReferences: UnsafeMutableBufferPointer<UInt32>
  private let externalReferences: UnsafeMutableBufferPointer<UInt32>
  private let powerStates: UnsafeMutableBufferPointer<UInt8>
  private let controlKinds: UnsafeMutableBufferPointer<UInt8>
  private let nodeMarks: UnsafeMutableBufferPointer<UInt32>
  private var markEpoch: UInt32 = 0

  private static func validNode(_ node: AcpiNodeID, capacity: Int) -> Bool {
    node.index >= 0 && Int(node.index) < capacity
  }

  /// Build the live accounting over immutable decoded `_RDI` rows.
  ///
  /// Rows must be ordered by ascending unique `systemStateIndex`, their
  /// reference slices must lie inside `powerResources`, every referenced
  /// node must fit `nodeCapacity`, and repeated references to one node must
  /// carry one control kind. Nil means the tables or direct-index storage
  /// are inconsistent or too small. Construction writes no result before
  /// that validation has completed, except inside the caller-pinned scratch
  /// that a failed value never publishes.
  public init?(
    nodeCapacity: Int,
    dependencies: UnsafeBufferPointer<AcpiIdleResourceDependency>,
    powerResources: UnsafeBufferPointer<AcpiIdleResourcePowerReference>,
    deviceReferences: UnsafeMutableBufferPointer<UInt32>,
    externalReferences: UnsafeMutableBufferPointer<UInt32>,
    powerStates: UnsafeMutableBufferPointer<UInt8>,
    controlKinds: UnsafeMutableBufferPointer<UInt8>,
    nodeMarks: UnsafeMutableBufferPointer<UInt32>
  ) {
    guard nodeCapacity >= 0, deviceReferences.count >= nodeCapacity,
      externalReferences.count >= nodeCapacity, powerStates.count >= nodeCapacity,
      controlKinds.count >= nodeCapacity, nodeMarks.count >= nodeCapacity
    else { return nil }

    for index in 0..<nodeCapacity {
      controlKinds.initializeElement(at: index, to: 0)
    }
    var previousState = -1
    for row in dependencies {
      guard row.systemStateIndex > previousState,
        row.powerResourceStart >= 0, row.powerResourceCount >= 0,
        row.powerResourceStart <= powerResources.count,
        row.powerResourceCount <= powerResources.count - row.powerResourceStart
      else { return nil }
      previousState = row.systemStateIndex
      for offset in 0..<row.powerResourceCount {
        let reference = powerResources[row.powerResourceStart + offset]
        guard Self.validNode(reference.node, capacity: nodeCapacity) else { return nil }
        let index = Int(reference.node.index)
        let kind = reference.control == .traditional ? Self.traditionalKind : Self.passiveKind
        if controlKinds[index] == 0 {
          controlKinds[index] = kind
        } else if controlKinds[index] != kind {
          return nil
        }
      }
    }

    for index in 0..<nodeCapacity {
      deviceReferences.initializeElement(at: index, to: 0)
      externalReferences.initializeElement(at: index, to: 0)
      powerStates.initializeElement(at: index, to: AcpiIdleResourcePowerState.unknown.rawValue)
      nodeMarks.initializeElement(at: index, to: 0)
    }
    self.nodeCapacity = nodeCapacity
    self.dependencies = dependencies
    self.powerResources = powerResources
    self.deviceReferences = deviceReferences
    self.externalReferences = externalReferences
    self.powerStates = powerStates
    self.controlKinds = controlKinds
    self.nodeMarks = nodeMarks
  }

  private func managedIndex(of resource: AcpiNodeID) -> Int? {
    guard Self.validNode(resource, capacity: nodeCapacity) else { return nil }
    let index = Int(resource.index)
    return controlKinds[index] == 0 ? nil : index
  }

  /// The number of committed device-state uses of one `_RDI` resource.
  /// External retentions are reported separately and nil means the node is
  /// not a resource in the decoded dependency evidence.
  public func deviceReferenceCount(of resource: AcpiNodeID) -> Int? {
    guard let index = managedIndex(of: resource) else { return nil }
    return Int(deviceReferences[index])
  }

  /// The number of non-device-state retentions of one `_RDI` resource.
  public func externalReferenceCount(of resource: AcpiNodeID) -> Int? {
    guard let index = managedIndex(of: resource) else { return nil }
    return Int(externalReferences[index])
  }

  /// The last externally proven state of a traditional `_RDI` resource.
  /// Passive resources and resources absent from `_RDI` answer nil.
  public func powerState(of resource: AcpiNodeID) -> AcpiIdleResourcePowerState? {
    guard let index = managedIndex(of: resource),
      controlKinds[index] == Self.traditionalKind,
      let state = AcpiIdleResourcePowerState(rawValue: powerStates[index])
    else { return nil }
    return state
  }

  /// Record one non-device-state retention, such as wake wiring,
  /// enumeration power, reset or a platform hold. False means the node is
  /// not dependency evidence or the count would overflow; in the latter
  /// case nothing changes.
  @discardableResult
  public mutating func retainResourceExternally(_ resource: AcpiNodeID) -> Bool {
    guard let index = managedIndex(of: resource), externalReferences[index] != UInt32.max
    else { return false }
    externalReferences[index] &+= 1
    return true
  }

  /// End one retention previously added with `retainResourceExternally`.
  /// False means the node is not dependency evidence or the retention count
  /// was already zero; nothing changes then.
  @discardableResult
  public mutating func releaseResourceExternally(_ resource: AcpiNodeID) -> Bool {
    guard let index = managedIndex(of: resource), externalReferences[index] != 0
    else { return false }
    externalReferences[index] &-= 1
    return true
  }

  /// Commit externally proven traditional-resource state.
  ///
  /// Use this after a serialized `_ON`, `_OFF` or `_STA` answer, or to mark
  /// the state unknown when evidence is lost. A passive resource has no
  /// state surface and is refused. An off answer while device or external
  /// references remain is inconsistent with ACPI's ordering and is refused
  /// without replacing the prior evidence, because accepting it would make
  /// broken accounting look like a valid dependency state.
  @discardableResult
  public mutating func observePowerState(
    of resource: AcpiNodeID, _ state: AcpiIdleResourcePowerState
  ) -> Bool {
    guard let index = managedIndex(of: resource),
      controlKinds[index] == Self.traditionalKind
    else { return false }
    if state == .off && (deviceReferences[index] != 0 || externalReferences[index] != 0) {
      return false
    }
    powerStates[index] = state.rawValue
    return true
  }

  private func bits(of index: Int, base: UInt32) -> UInt32 {
    let value = nodeMarks[index]
    return value & Self.markEpochMask == base ? value & 0xf : 0
  }

  private func setBit(_ index: Int, base: UInt32, bit: UInt32) {
    if nodeMarks[index] & Self.markEpochMask == base {
      nodeMarks[index] |= bit
    } else {
      nodeMarks[index] = base | bit
    }
  }

  private func testBit(_ index: Int, base: UInt32, bit: UInt32) -> Bool {
    bits(of: index, base: base) & bit != 0
  }

  private func consumeBit(_ index: Int, base: UInt32, bit: UInt32) -> Bool {
    guard testBit(index, base: base, bit: bit) else { return false }
    nodeMarks[index] &= ~bit
    return true
  }

  private mutating func nextMarkBase() -> UInt32 {
    if markEpoch > UInt32.max - 32 {
      for index in 0..<nodeCapacity { nodeMarks[index] = 0 }
      markEpoch = 0
    }
    markEpoch &+= 16
    return markEpoch
  }

  private func rowReferences(
    _ row: AcpiDevicePowerResourceList?, topology: AcpiPowerTopology
  ) -> UnsafeBufferPointer<AcpiNodeID> {
    guard let row else {
      return UnsafeBufferPointer(start: nil, count: 0)
    }
    return topology.references(of: row)
  }

  private static func topologyRow(
    device: AcpiNodeID, state: AcpiDevicePowerLevel, topology: AcpiPowerTopology
  ) -> AcpiDevicePowerResourceList? {
    guard !state.isCold else { return nil }
    return topology.row(device: device, state: state.hotState)
  }

  /// Apply one committed device power-state change to the dependency
  /// reference counts.
  ///
  /// Call this only after the serialized composition has committed the same
  /// transition that `acpiPlanPowerTransition` planned. D3cold has no hot
  /// `_PRn` use: moving from D3hot to D3cold releases the hot row, and
  /// restoring power into D3hot acquires it again. Duplicate references in
  /// one firmware row count once, while references shared by several devices
  /// count each device. Resources absent from the `_RDI` evidence are ignored
  /// entirely rather than hidden in counts the admission surface cannot
  /// report. The operation is all-or-nothing: false means the device or a
  /// resource lies outside the topology/runtime capacity, or the committed
  /// input would underflow or overflow the accounting, and no count changes.
  @discardableResult
  public mutating func applyDevicePowerChange(
    device: AcpiNodeID, from current: AcpiDevicePowerLevel,
    to target: AcpiDevicePowerLevel, topology: AcpiPowerTopology
  ) -> Bool {
    guard current != target else { return true }
    guard Self.validNode(device, capacity: topology.nodeCapacity) else { return false }
    let oldRow = Self.topologyRow(device: device, state: current, topology: topology)
    let newRow = Self.topologyRow(device: device, state: target, topology: topology)
    let oldReferences = rowReferences(oldRow, topology: topology)
    let newReferences = rowReferences(newRow, topology: topology)
    if oldReferences.isEmpty && newReferences.isEmpty { return true }

    for reference in oldReferences {
      guard Self.validNode(reference, capacity: nodeCapacity) else { return false }
    }
    for reference in newReferences {
      guard Self.validNode(reference, capacity: nodeCapacity) else { return false }
    }

    let base = nextMarkBase()
    for resource in oldReferences {
      setBit(Int(resource.index), base: base, bit: Self.oldMembership)
    }
    for resource in newReferences {
      setBit(Int(resource.index), base: base, bit: Self.newMembership)
    }

    // Validate uniqueness and count bounds before any mutation. Membership
    // bits stay intact for the mutation pass; the seen bits are only for
    // this validation pass and are ignored afterwards because the next
    // transition uses a fresh epoch.
    for resource in oldReferences {
      let index = Int(resource.index)
      guard controlKinds[index] != 0 else { continue }
      guard testBit(index, base: base, bit: Self.oldMembership) else { return false }
      if bits(of: index, base: base) & Self.oldSeen == 0 {
        setBit(index, base: base, bit: Self.oldSeen)
        guard deviceReferences[index] != 0 else { return false }
      }
    }
    for resource in newReferences {
      let index = Int(resource.index)
      guard controlKinds[index] != 0 else { continue }
      guard testBit(index, base: base, bit: Self.newMembership) else { return false }
      if bits(of: index, base: base) & Self.newSeen == 0 {
        setBit(index, base: base, bit: Self.newSeen)
        guard deviceReferences[index] != UInt32.max else { return false }
      }
    }

    // Additions precede removals inside this serialized mutation. A resource
    // present in both rows is incremented and decremented once, finishing
    // unchanged without making overlap a special case.
    for resource in newReferences {
      let index = Int(resource.index)
      if controlKinds[index] != 0 && consumeBit(index, base: base, bit: Self.newMembership) {
        deviceReferences[index] &+= 1
      }
    }
    for resource in oldReferences {
      let index = Int(resource.index)
      if controlKinds[index] != 0 && consumeBit(index, base: base, bit: Self.oldMembership) {
        deviceReferences[index] &-= 1
      }
    }
    return true
  }

  /// Apply the initial committed state of a device discovered or admitted
  /// into the power topology. D3cold is the empty prior state for this
  /// accounting, so a device already in D0 acquires exactly the references
  /// of its D0 row.
  @discardableResult
  public mutating func admitDevice(
    _ device: AcpiNodeID, state: AcpiDevicePowerLevel, topology: AcpiPowerTopology
  ) -> Bool {
    applyDevicePowerChange(device: device, from: .d3cold, to: state, topology: topology)
  }

  private func dependencyRow(systemStateIndex: Int) -> AcpiIdleResourceDependency? {
    var low = 0
    var high = dependencies.count
    while low < high {
      let middle = low + (high - low) / 2
      let row = dependencies[middle]
      if row.systemStateIndex == systemStateIndex { return row }
      if row.systemStateIndex < systemStateIndex {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return nil
  }

  private func references(of row: AcpiIdleResourceDependency) -> UnsafeBufferPointer<AcpiIdleResourcePowerReference> {
    UnsafeBufferPointer(
      start: powerResources.baseAddress?.advanced(by: row.powerResourceStart),
      count: row.powerResourceCount)
  }

  private func dependencySatisfied(_ reference: AcpiIdleResourcePowerReference) -> Bool {
    let index = Int(reference.node.index)
    guard externalReferences[index] == 0, deviceReferences[index] == 0 else { return false }
    switch reference.control {
    case .passive:
      return true
    case .traditional:
      return powerStates[index] == AcpiIdleResourcePowerState.off.rawValue
    }
  }

  private func dependencySatisfied(_ row: AcpiIdleResourceDependency) -> Bool {
    let references = references(of: row)
    for reference in references where !dependencySatisfied(reference) {
      return false
    }
    return true
  }

  /// Whether every resource dependency of one system-level `_LPI` state is
  /// satisfied by the live accounting. Nil means the state index has no row
  /// in the decoded `_RDI` table. This is the raw dependency answer for both
  /// coordination modes; use `admission` for the mode's requesting rule.
  public func dependenciesSatisfied(systemStateIndex: Int) -> Bool? {
    guard let row = dependencyRow(systemStateIndex: systemStateIndex) else { return nil }
    return dependencySatisfied(row)
  }

  /// The admission of one system-level `_LPI` state under the machine's
  /// negotiated idle coordination. Platform-coordinated entry may be
  /// requested despite unsatisfied dependencies because the platform owes
  /// demotion; OS-initiated entry may not.
  public func admission(
    systemStateIndex: Int, coordination: AcpiIdleResourceCoordination
  ) -> AcpiIdleResourceAdmission? {
    guard let satisfied = dependenciesSatisfied(systemStateIndex: systemStateIndex) else {
      return nil
    }
    if satisfied { return .enterable }
    switch coordination {
    case .platformCoordinated: return .platformDemotes
    case .osInitiated: return .blocked
    }
  }

  /// The deepest decoded state whose dependencies are currently satisfied.
  ///
  /// This scans dependency rows, not namespace capacity. It is evidence for
  /// bookkeeping and for predicting a platform-coordinated demotion; in an
  /// OS-initiated machine the same check must be made under the last-man-down
  /// serialization before the actual request.
  public func deepestSatisfiedState() -> Int? {
    var index = dependencies.count
    while index > 0 {
      index -= 1
      let row = dependencies[index]
      if dependencySatisfied(row) { return row.systemStateIndex }
    }
    return nil
  }
}
