import TarwinFirmware

// Shared-rail ACPI power transition planning. The read-only `_PRn` decoder
// preserves topology and the runtime invokers perform individual AML effects;
// this file is the fixed-capacity mechanism between them. It does not choose
// policy states and it does not execute firmware: given the complete
// serialized current/target device-state input, it produces the exact power
// resource and `_PSn` operation order that shared-rail accounting requires.

/// A device power level in a transition plan.
///
/// Zero through three are ACPI D0 through D3hot. Four is D3cold, represented
/// separately because it has no `_PS4` control method: the device is put in
/// D3hot first when necessary, and removal of the last power resource is what
/// makes it cold. Restoration of power returns it to D3hot without another
/// `_PS3` invocation.
public enum AcpiDevicePowerLevel: UInt8, Equatable, Sendable {
  case d0 = 0
  case d1 = 1
  case d2 = 2
  case d3hot = 3
  case d3cold = 4

  /// The hot device state used for resource rows and `_PSn` control.
  public var hotState: AcpiDevicePowerState {
    switch self {
    case .d0: return .d0
    case .d1: return .d1
    case .d2: return .d2
    case .d3hot, .d3cold: return .d3
    }
  }

  /// Whether this level has power resources at all.
  public var isCold: Bool { self == .d3cold }
}

/// One device's serialized state change in a system or runtime power batch.
///
/// `currentState` is the composition's accounting state, not a fresh `_PSC`
/// guess. `targetState` is the policy result chosen by that composition. A
/// device that is not changing must still be present when it can share a
/// power resource with a changing device; otherwise the planner cannot know
/// that the rail remains in use.
public struct AcpiDevicePowerTransition: Equatable, Sendable {
  public let device: AcpiNodeID
  public let currentState: AcpiDevicePowerLevel
  public let targetState: AcpiDevicePowerLevel

  public init(
    device: AcpiNodeID, currentState: AcpiDevicePowerLevel,
    targetState: AcpiDevicePowerLevel
  ) {
    self.device = device
    self.currentState = currentState
    self.targetState = targetState
  }
}

/// The externally known state of one unique power resource.
///
/// `on` is positive `_STA`/serialized `_ON`/`_OFF` evidence, while
/// `externallyRetained` records a use outside the `_PR0`…`_PR3` device-state
/// rows: enumeration power, wake wiring, reset or a platform reservation.
/// External retention does not make device users shareable in reverse; it
/// only prevents this planner from turning the resource off when the last
/// device-state user goes away.
public struct AcpiPowerResourceCondition: Equatable, Sendable {
  public let on: Bool
  public let externallyRetained: Bool

  public init(on: Bool, externallyRetained: Bool) {
    self.on = on
    self.externallyRetained = externallyRetained
  }
}

/// One ordered firmware effect in an ACPI power transition.
public enum AcpiPowerOperation: Equatable, Sendable {
  /// Invoke `_ON` for the resource before the first dependent device method.
  case powerResourceOn(AcpiNodeID)
  /// Invoke the device's `_PS0`…`_PS3` method for the target hot state.
  case devicePowerState(AcpiNodeID, AcpiDevicePowerState)
  /// Invoke `_OFF` for the resource after the last dependent device method.
  case powerResourceOff(AcpiNodeID)
}

/// Why an immutable ACPI power topology could not be constructed.
public enum AcpiPowerTopologyFailure: UInt8, Equatable, Sendable, Error {
  /// The namespace capacity is negative or the row/reference slices have
  /// impossible bounds or state numbers.
  case malformedTopology = 1
  /// A device or power-resource node index is outside the namespace capacity
  /// the composition supplied.
  case unknownNode = 2
  /// Two rows describe the same state of one device.
  case duplicateStateRow = 3
  /// Caller-pinned mapping or unique-resource storage is too small.
  case capacity = 4
}

/// Why a shared-rail power transition cannot be planned from the input.
public enum AcpiPowerTransitionFailure: UInt8, Equatable, Sendable, Error {
  /// The same device appears twice.
  case malformedInput = 1
  /// A device or resource node lies outside the topology's namespace.
  case unknownNode = 2
  /// A device is claimed to be in a hot state while a power resource that
  /// state requires is known to be off. The composition must repair its
  /// accounting or re-read firmware before planning further effects.
  case inconsistentResourceState = 3
  /// The action output is too small. Nothing is written in that case.
  case capacity = 4
}

/// Immutable shared-rail topology decoded from `_PR0`…`_PR3`.
///
/// The value borrows the decoder's pinned row and reference slices and owns
/// no heap storage. `deviceRows` is caller-pinned direct-index storage of
/// four Int32 words per namespace node (row index plus one, zero for absent),
/// `resourceSlots` is one direct-index word per namespace node (unique
/// resource slot plus one), and `resources` receives the unique resources in
/// first-reference order. Keep every buffer pinned and unmutated for the
/// topology's lifetime. Rebuild the topology if the ACPI namespace is
/// reloaded or hot-plug reconciliation replaces the generation of nodes.
public struct AcpiPowerTopology {
  /// Number of ACPI namespace indices this topology can answer for.
  public let nodeCapacity: Int
  /// Number of initialized leading elements of `resources`.
  public let resourceCount: Int
  /// Number of distinct devices carrying at least one `_PRn` row.
  public let powerManagedDeviceCount: Int

  private let rows: UnsafeBufferPointer<AcpiDevicePowerResourceList>
  private let references: UnsafeBufferPointer<AcpiNodeID>
  private let deviceRows: UnsafeMutableBufferPointer<Int32>
  private let resourceSlots: UnsafeMutableBufferPointer<Int32>
  private let resources: UnsafeMutableBufferPointer<AcpiNodeID>

  private init(
    nodeCapacity: Int, resourceCount: Int, powerManagedDeviceCount: Int,
    rows: UnsafeBufferPointer<AcpiDevicePowerResourceList>,
    references: UnsafeBufferPointer<AcpiNodeID>,
    deviceRows: UnsafeMutableBufferPointer<Int32>,
    resourceSlots: UnsafeMutableBufferPointer<Int32>,
    resources: UnsafeMutableBufferPointer<AcpiNodeID>
  ) {
    self.nodeCapacity = nodeCapacity
    self.resourceCount = resourceCount
    self.powerManagedDeviceCount = powerManagedDeviceCount
    self.rows = rows
    self.references = references
    self.deviceRows = deviceRows
    self.resourceSlots = resourceSlots
    self.resources = resources
  }

  private static func validNode(_ node: AcpiNodeID, capacity: Int) -> Bool {
    node.index >= 0 && Int(node.index) < capacity
  }

  /// Build a topology from decoded `_PRn` rows.
  ///
  /// `rows` may contain the rows of every device in any stable order; their
  /// reference slices must point inside `references`. Validation and unique
  /// resource discovery are linear in rows plus references and use only the
  /// caller-pinned direct-index storage. A failure does not produce a partial
  /// topology; the mapping storage must be reinitialized before reuse.
  public static func make(
    nodeCapacity: Int,
    rows: UnsafeBufferPointer<AcpiDevicePowerResourceList>,
    references: UnsafeBufferPointer<AcpiNodeID>,
    deviceRows: UnsafeMutableBufferPointer<Int32>,
    resourceSlots: UnsafeMutableBufferPointer<Int32>,
    resources: UnsafeMutableBufferPointer<AcpiNodeID>
  ) -> Result<AcpiPowerTopology, AcpiPowerTopologyFailure> {
    guard nodeCapacity >= 0, nodeCapacity <= Int(Int32.max) / 4 else {
      return .failure(.malformedTopology)
    }
    guard deviceRows.count >= nodeCapacity * 4, resourceSlots.count >= nodeCapacity else {
      return .failure(.capacity)
    }

    for index in 0..<nodeCapacity * 4 { deviceRows.initializeElement(at: index, to: 0) }
    for index in 0..<nodeCapacity { resourceSlots.initializeElement(at: index, to: 0) }

    var resourceCount = 0
    for row in rows {
      guard row.state <= 3, validNode(row.node, capacity: nodeCapacity),
        row.powerResourceStart >= 0, row.powerResourceCount >= 0,
        row.powerResourceStart <= references.count,
        row.powerResourceCount <= references.count - row.powerResourceStart
      else { return .failure(.malformedTopology) }
      for offset in 0..<row.powerResourceCount {
        let resource = references[row.powerResourceStart + offset]
        guard validNode(resource, capacity: nodeCapacity) else { return .failure(.unknownNode) }
        let slotIndex = Int(resource.index)
        if resourceSlots[slotIndex] == 0 {
          guard resourceCount < resources.count else { return .failure(.capacity) }
          resources.initializeElement(at: resourceCount, to: resource)
          resourceCount += 1
          resourceSlots[slotIndex] = Int32(resourceCount)
        } else if resources[Int(resourceSlots[slotIndex]) - 1] != resource {
          // A namespace snapshot cannot contain two live generations of one
          // index. Treating them as one rail would mix lifecycle generations
          // and silently hide references from a stale or reloaded namespace.
          return .failure(.malformedTopology)
        }
      }
    }

    var deviceCount = 0
    for rowIndex in rows.indices {
      let row = rows[rowIndex]
      let nodeIndex = Int(row.node.index)
      let mapIndex = nodeIndex * 4 + Int(row.state)
      guard deviceRows[mapIndex] == 0 else { return .failure(.duplicateStateRow) }
      var hasAnyRow = false
      for state in 0..<4 where deviceRows[nodeIndex * 4 + state] != 0 {
        hasAnyRow = true
        let existing = rows[Int(deviceRows[nodeIndex * 4 + state]) - 1]
        guard existing.node == row.node else { return .failure(.malformedTopology) }
      }
      if !hasAnyRow { deviceCount += 1 }
      deviceRows[mapIndex] = Int32(rowIndex + 1)
    }

    return .success(
      AcpiPowerTopology(
        nodeCapacity: nodeCapacity, resourceCount: resourceCount,
        powerManagedDeviceCount: deviceCount,
        rows: rows, references: references,
        deviceRows: deviceRows, resourceSlots: resourceSlots,
        resources: resources))
  }

  /// The unique resource slot for a namespace node, or nil when no decoded
  /// `_PRn` row references it.
  public func resourceSlot(of node: AcpiNodeID) -> Int? {
    guard Self.validNode(node, capacity: nodeCapacity) else { return nil }
    let encoded = resourceSlots[Int(node.index)]
    guard encoded != 0 else { return nil }
    let slot = Int(encoded) - 1
    return resources[slot] == node ? slot : nil
  }

  /// The unique resource at `slot`, indexed in first-reference order.
  public func resource(at slot: Int) -> AcpiNodeID? {
    guard slot >= 0, slot < resourceCount else { return nil }
    return resources[slot]
  }

  /// The `_PRn` row for a device hot state, or nil when the device has no
  /// such object. Generation mismatches are refused rather than aliased.
  public func row(
    device node: AcpiNodeID, state: AcpiDevicePowerState
  ) -> AcpiDevicePowerResourceList? {
    guard Self.validNode(node, capacity: nodeCapacity) else { return nil }
    let encoded = deviceRows[Int(node.index) * 4 + Int(state.rawValue)]
    guard encoded != 0 else { return nil }
    let row = rows[Int(encoded) - 1]
    return row.node == node ? row : nil
  }

  /// A resource reference slice of `row`, preserving firmware order and
  /// duplicates exactly as decoded.
  public func references(of row: AcpiDevicePowerResourceList) -> UnsafeBufferPointer<AcpiNodeID> {
    UnsafeBufferPointer(
      start: references.baseAddress?.advanced(by: row.powerResourceStart),
      count: row.powerResourceCount)
  }

  /// Maximum number of operations a transition batch over `deviceCount`
  /// devices can produce in this topology. A cold transition can power a
  /// resource for state entry and release it again in the same batch.
  public func maximumOperationCount(deviceCount: Int) -> Int? {
    let (doubleResources, resourceOverflow) = resourceCount.multipliedReportingOverflow(by: 2)
    let (count, deviceOverflow) = deviceCount.addingReportingOverflow(doubleResources)
    return resourceOverflow || deviceOverflow ? nil : count
  }
}

/// Caller-pinned scratch for transition planning.
///
/// `resourceUsers` counts users remaining in their serialized current states;
/// `resourceFinalUsers` counts users of the batch's final hot states;
/// `resourceEntryUsers` counts the target hot-state uses that still need a
/// resource for a `_PSn` entry in this batch. `resourceState` carries
/// physical on/off and external retention while a plan is formed.
/// `nodeMarks` is direct-index temporary storage sized by the topology's
/// namespace capacity. The scratch is reused across plans under the same
/// serialization and never allocates.
public struct AcpiPowerTransitionScratch {
  let resourceUsers: UnsafeMutableBufferPointer<UInt32>
  let resourceFinalUsers: UnsafeMutableBufferPointer<UInt32>
  let resourceEntryUsers: UnsafeMutableBufferPointer<UInt32>
  let resourceState: UnsafeMutableBufferPointer<UInt8>
  let nodeMarks: UnsafeMutableBufferPointer<UInt32>
  var markStamp: UInt32 = 0

  /// Initialize scratch for a topology. User and state storage must have
  /// room for every unique resource and `nodeMarks` for every namespace
  /// index; they need not be initialized by the caller.
  public init?(
    resourceUsers: UnsafeMutableBufferPointer<UInt32>,
    resourceFinalUsers: UnsafeMutableBufferPointer<UInt32>,
    resourceEntryUsers: UnsafeMutableBufferPointer<UInt32>,
    resourceState: UnsafeMutableBufferPointer<UInt8>,
    nodeMarks: UnsafeMutableBufferPointer<UInt32>,
    topology: AcpiPowerTopology
  ) {
    guard resourceUsers.count >= topology.resourceCount,
      resourceFinalUsers.count >= topology.resourceCount,
      resourceEntryUsers.count >= topology.resourceCount,
      resourceState.count >= topology.resourceCount,
      nodeMarks.count >= topology.nodeCapacity
    else { return nil }
    self.resourceUsers = resourceUsers
    self.resourceFinalUsers = resourceFinalUsers
    self.resourceEntryUsers = resourceEntryUsers
    self.resourceState = resourceState
    self.nodeMarks = nodeMarks
    for index in 0..<topology.resourceCount {
      resourceUsers.initializeElement(at: index, to: 0)
      resourceFinalUsers.initializeElement(at: index, to: 0)
      resourceEntryUsers.initializeElement(at: index, to: 0)
      resourceState.initializeElement(at: index, to: 0)
    }
    for index in 0..<topology.nodeCapacity { nodeMarks.initializeElement(at: index, to: 0) }
  }

  mutating func nextMark() -> UInt32 {
    markStamp &+= 1
    if markStamp == 0 {
      for index in 0..<nodeMarks.count { nodeMarks[index] = 0 }
      markStamp = 1
    }
    return markStamp
  }
}

private func acpiEachUniqueResource(
  in row: AcpiDevicePowerResourceList?, topology: AcpiPowerTopology,
  marks: UnsafeMutableBufferPointer<UInt32>, stamp: UInt32,
  _ body: (AcpiNodeID, Int) -> Void
) {
  guard let row else { return }
  let references = topology.references(of: row)
  for index in 0..<references.count {
    let resource = references[index]
    let markIndex = Int(resource.index)
    if marks[markIndex] == stamp { continue }
    marks[markIndex] = stamp
    body(resource, index)
  }
}

private func acpiEachUniqueResourceReversed(
  in row: AcpiDevicePowerResourceList?, topology: AcpiPowerTopology,
  marks: UnsafeMutableBufferPointer<UInt32>, stamp: UInt32,
  _ body: (AcpiNodeID, Int) -> Void
) {
  guard let row else { return }
  let references = topology.references(of: row)
  for index in 0..<references.count {
    let resource = references[index]
    marks[Int(resource.index)] = stamp
  }
  var index = references.count
  while index > 0 {
    index -= 1
    let resource = references[index]
    let markIndex = Int(resource.index)
    // The last occurrence consumed the mark. Earlier duplicates see the
    // consumed value and do not become a second physical user or action.
    guard marks[markIndex] == stamp else { continue }
    marks[markIndex] = stamp &- 1
    body(resource, index)
  }
}

private func acpiRow(
  of device: AcpiDevicePowerTransition, state: AcpiDevicePowerLevel,
  topology: AcpiPowerTopology
) -> AcpiDevicePowerResourceList? {
  guard !state.isCold else { return nil }
  return topology.row(device: device.device, state: state.hotState)
}

private func acpiCountUsers(
  topology: AcpiPowerTopology, devices: UnsafeBufferPointer<AcpiDevicePowerTransition>,
  scratch: inout AcpiPowerTransitionScratch, kind: Int
) -> Result<Void, AcpiPowerTransitionFailure> {
  for device in devices {
    let row: AcpiDevicePowerResourceList?
    switch kind {
    case 0:
      row = acpiRow(of: device, state: device.currentState, topology: topology)
    case 1:
      row = acpiRow(of: device, state: device.targetState, topology: topology)
    default:
      row = device.currentState.hotState == device.targetState.hotState
        ? nil : topology.row(device: device.device, state: device.targetState.hotState)
    }
    guard let row else { continue }
    let stamp = scratch.nextMark()
    var failure: AcpiPowerTransitionFailure?
    acpiEachUniqueResource(
      in: row, topology: topology, marks: scratch.nodeMarks, stamp: stamp
    ) { resource, _ in
      guard let slot = topology.resourceSlot(of: resource) else {
        failure = .unknownNode
        return
      }
      switch kind {
      case 0: scratch.resourceUsers[slot] &+= 1
      case 1: scratch.resourceFinalUsers[slot] &+= 1
      default: scratch.resourceEntryUsers[slot] &+= 1
      }
    }
    if let failure { return .failure(failure) }
  }
  return .success(())
}

/// Plan a complete serialized batch of ACPI device power transitions.
///
/// The input order is the machine order: dependent-before-provider when
/// moving a system down and provider-before-dependent when restoring it.
/// A batch need not name unaffected devices, but it is the complete closure
/// of devices using every affected resource: any device sharing such a
/// resource must appear even when its current and target states are equal.
/// Devices controlled only by `_PSn` are valid input and simply have no
/// resource effects in the topology. Resources untouched by the batch are
/// never powered off merely because the topology contains them.
///
/// For each device the resulting order is ACPI's ordering: missing resources
/// needed to enter the target hot state first in firmware list order, the
/// `_PSn` hot-state method when the hot state changes, then resources no
/// longer used in reverse firmware order. Shared resources are turned off
/// only after the last remaining current user and only when neither the
/// batch's final state nor an external hold still uses them. A transition to
/// D3cold emits `_PS3` only when the device was not already in D3hot before
/// power removal, then releases the resources used to reach D3hot. A return
/// from D3cold to D3hot emits no `_PS3`, because power restoration is the
/// state change.
///
/// `resourceConditions` is indexed by topology resource slot: the condition
/// at `slot` describes `topology.resource(at: slot)`, not the position of a
/// reference inside any one `_PRn` row. The function validates the complete
/// batch and checks the worst-case output capacity before writing the first
/// action. It performs no firmware
/// invocation and updates no persistent accounting: the serialized
/// composition executes each operation through the runtime invokers and only
/// then commits its device/resource state. Scratch contents are undefined
/// after a failure.
public func acpiPlanPowerTransition(
  topology: AcpiPowerTopology,
  devices: UnsafeBufferPointer<AcpiDevicePowerTransition>,
  resourceConditions: UnsafeBufferPointer<AcpiPowerResourceCondition>,
  scratch: inout AcpiPowerTransitionScratch,
  actions: UnsafeMutableBufferPointer<AcpiPowerOperation>
) -> Result<Int, AcpiPowerTransitionFailure> {
  guard resourceConditions.count >= topology.resourceCount,
    let maximum = topology.maximumOperationCount(deviceCount: devices.count),
    actions.count >= maximum
  else { return .failure(.capacity) }

  let duplicateStamp = scratch.nextMark()
  for device in devices {
    guard device.device.index >= 0, Int(device.device.index) < topology.nodeCapacity
    else { return .failure(.unknownNode) }
    let markIndex = Int(device.device.index)
    guard scratch.nodeMarks[markIndex] != duplicateStamp else { return .failure(.malformedInput) }
    scratch.nodeMarks[markIndex] = duplicateStamp
  }

  for slot in 0..<topology.resourceCount {
    let condition = resourceConditions[slot]
    scratch.resourceUsers[slot] = 0
    scratch.resourceFinalUsers[slot] = 0
    scratch.resourceEntryUsers[slot] = 0
    scratch.resourceState[slot] = (condition.on ? 1 : 0) | (condition.externallyRetained ? 2 : 0)
  }

  for kind in 0..<3 {
    switch acpiCountUsers(topology: topology, devices: devices, scratch: &scratch, kind: kind) {
    case .success: break
    case .failure(let failure): return .failure(failure)
    }
  }
  for slot in 0..<topology.resourceCount {
    if scratch.resourceUsers[slot] != 0 && scratch.resourceState[slot] & 1 == 0 {
      return .failure(.inconsistentResourceState)
    }
  }

  var actionCount = 0
  func emit(_ action: AcpiPowerOperation) {
    actions.initializeElement(at: actionCount, to: action)
    actionCount += 1
  }

  func releaseIfUnused(_ resource: AcpiNodeID) {
    guard let slot = topology.resourceSlot(of: resource) else { return }
    if scratch.resourceUsers[slot] == 0,
      scratch.resourceFinalUsers[slot] == 0,
      scratch.resourceEntryUsers[slot] == 0,
      scratch.resourceState[slot] & 2 == 0,
      scratch.resourceState[slot] & 1 != 0
    {
      emit(.powerResourceOff(resource))
      scratch.resourceState[slot] &= ~UInt8(1)
    }
  }

  for device in devices {
    // An unchanged device is part of the input only to retain the shared
    // rails it uses. Emitting or releasing anything for it would miscount
    // those rails; its final user count was already established above.
    if device.currentState == device.targetState { continue }
    let currentRow = acpiRow(of: device, state: device.currentState, topology: topology)
    // Even when the final level is D3cold, entry passes through the target
    // hot state: `_PS3` is a D3hot method and its `_PR3` resources must be on
    // before firmware runs it.
    let entryRow = topology.row(device: device.device, state: device.targetState.hotState)
    let entryStamp = scratch.nextMark()

    acpiEachUniqueResource(
      in: entryRow, topology: topology, marks: scratch.nodeMarks, stamp: entryStamp
    ) { resource, _ in
      guard let slot = topology.resourceSlot(of: resource) else { return }
      if scratch.resourceState[slot] & 1 == 0 {
        emit(.powerResourceOn(resource))
        scratch.resourceState[slot] |= 1
      }
    }

    // D3cold shares D3hot's control state. Consequently cold to hot needs no
    // `_PS3`: restoring power is the whole transition. Every other hot-state
    // change invokes the target `_PSn` slot when firmware provides it.
    if device.currentState.hotState != device.targetState.hotState {
      emit(.devicePowerState(device.device, device.targetState.hotState))
    }

    // The target hot-state resources have carried this device's method.
    // Other devices in the batch can still need a shared resource for their
    // own entry, so a cold transition releases it only when that count too
    // reaches zero; this prevents an on/off cycle for every sharing device.
    acpiEachUniqueResourceReversed(
      in: entryRow, topology: topology, marks: scratch.nodeMarks, stamp: scratch.nextMark()
    ) { resource, _ in
      guard let slot = topology.resourceSlot(of: resource) else { return }
      if scratch.resourceEntryUsers[slot] != 0 { scratch.resourceEntryUsers[slot] &-= 1 }
    }

    let currentStamp = scratch.nextMark()
    acpiEachUniqueResourceReversed(
      in: currentRow, topology: topology, marks: scratch.nodeMarks, stamp: currentStamp
    ) { resource, _ in
      guard let slot = topology.resourceSlot(of: resource) else { return }
      if scratch.resourceUsers[slot] != 0 { scratch.resourceUsers[slot] &-= 1 }
    }

    // For a cold target, the resources powered only to reach D3hot are the
    // newest power-on effects and are released first. Resources of the old
    // state then follow in their own reverse firmware order. For a hot target
    // only the old-state pass can release anything because the final user
    // count retains every resource the target still needs.
    if device.targetState.isCold {
      let coldStamp = scratch.nextMark()
      acpiEachUniqueResourceReversed(
        in: entryRow, topology: topology, marks: scratch.nodeMarks, stamp: coldStamp
      ) { resource, _ in
        releaseIfUnused(resource)
      }
    }
    acpiEachUniqueResourceReversed(
      in: currentRow, topology: topology, marks: scratch.nodeMarks, stamp: scratch.nextMark()
    ) { resource, _ in
      releaseIfUnused(resource)
    }
  }

  // Resources with no current, entry or final user in this batch are not
  // touched here. They may belong to devices outside a partial runtime batch,
  // and the planner has no evidence that boot firmware rather than an active
  // device left them on. Cleanup of such rails is an explicit composition
  // decision, not a hidden side effect of planning an unrelated transition.
  return .success(actionCount)
}
