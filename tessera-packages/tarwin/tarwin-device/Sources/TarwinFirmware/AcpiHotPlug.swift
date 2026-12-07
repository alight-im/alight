import TarwinDevice

/// The hot-plug meaning of an ACPI Notify value. The numeric assignments are
/// the ACPI contract, not policy; values outside the hot-plug operation set
/// are preserved exactly rather than guessed at.
public enum AcpiHotPlugNoticeKind: Equatable, Sendable {
  /// Re-examine every device below the notified bus.
  case busCheck
  /// Re-examine the notified device and the devices below it.
  case deviceCheck
  /// A lighter-weight device check hint; Tarwin treats it as a device check
  /// because absence of evidence is never a safe removal proof by itself.
  case deviceCheckLight
  /// Firmware asks software to eject the notified device.
  case ejectRequest
  /// A notification unrelated to device insertion, removal or ejection.
  case unrelated(UInt64)

  public init(_ value: UInt64) {
    switch value {
    case 0x00: self = .busCheck
    case 0x01: self = .deviceCheck
    case 0x02: self = .unrelated(value)
    case 0x03: self = .ejectRequest
    case 0x04: self = .deviceCheckLight
    default: self = .unrelated(value)
    }
  }
}

/// How one notified namespace path must be handled before DeviceKit receives
/// inventory changes. Enumeration and ejection remain separate because an
/// eject request is not removal evidence.
public enum AcpiHotPlugDirective: Equatable, Sendable {
  case enumerateBus
  case enumerateDevice
  case prepareEject
  case none
}

/// One device whose definition changed while its stable namespace path
/// stayed the same.
public struct AcpiHotPlugDeviceChange: Equatable, Sendable {
  public let before: AcpiDevice
  public let after: AcpiDevice

  public init(before: AcpiDevice, after: AcpiDevice) {
    self.before = before
    self.after = after
  }
}

/// The exact result of comparing the inventory observed after one firmware
/// notification with the reconciler's last accepted inventory. Device order
/// in every list is the order of the inventory that supplied it, therefore
/// parents stay before children for a well-formed namespace walk.
public struct AcpiHotPlugReconciliation: Equatable, Sendable {
  public let directive: AcpiHotPlugDirective
  public let notifiedPath: [UInt8]
  public let arrived: [AcpiDevice]
  public let changed: [AcpiHotPlugDeviceChange]
  public let removed: [AcpiDevice]
  /// The complete accepted inventory after this notification, in firmware
  /// enumeration order. Carrying it avoids evaluating ACPI identification
  /// methods a second time merely to construct the machine inventory.
  public let inventory: [AcpiDevice]

  public init(
    directive: AcpiHotPlugDirective, notifiedPath: [UInt8], arrived: [AcpiDevice],
    changed: [AcpiHotPlugDeviceChange], removed: [AcpiDevice], inventory: [AcpiDevice]
  ) {
    self.directive = directive
    self.notifiedPath = notifiedPath
    self.arrived = arrived
    self.changed = changed
    self.removed = removed
    self.inventory = inventory
  }
}

/// Why a candidate inventory was not accepted as the next hot-plug baseline.
/// Duplicate paths are ambiguous identity evidence and must not be silently
/// resolved by taking either side.
public enum AcpiHotPlugRejection: Error, Equatable, Sendable {
  case duplicatePath([UInt8])
}

/// Why the interpreter-level notification adapter could not produce a
/// reconciliation. An unknown node is never treated as machine-wide removal;
/// invalid inventory evidence preserves the reconciler's exact refusal.
public enum AcpiHotPlugNotificationFailure: Error, Equatable, Sendable {
  case unknownNode(AcpiNodeID)
  case invalidInventory(AcpiHotPlugRejection)
}

/// Stateful ACPI hot-plug reconciliation. The interpreter's Notify delivery
/// supplies a node and value; the caller resolves that node to its stable
/// absolute namespace path, asks the interpreter for the current device
/// inventory and hands both here. This object owns the comparison policy:
///
/// * paths are device identity, while interpreter node identifiers are not;
/// * insertion, removal and modification are derived only from the complete
///   before/after evidence;
/// * `Bus Check`, both device checks and eject requests receive distinct
///   directives;
/// * an eject request is a directive, never removal evidence by itself.
///
/// The comparison indexes both inventories by path first. Its cost is
/// linear in the inventory being reconciled, never quadratic in the number
/// of devices or notifications.
public struct AcpiHotPlugReconciler: Sendable {
  private var baseline: [AcpiDevice]
  private var baselineIndex: [[UInt8]: AcpiDevice]

  /// Establish the inventory against which the first notification is
  /// compared. This is normally the inventory section 19.1 enumerated at
  /// boot. Duplicate paths reject initialization because they cannot serve
  /// as identity.
  public init?(devices: [AcpiDevice]) {
    guard let index = Self.index(devices) else { return nil }
    baseline = devices
    baselineIndex = index
  }

  /// The accepted-baseline device at one stable absolute namespace path.
  /// Ejection uses this rather than a freshly supplied path string so a
  /// caller cannot ask firmware to eject an object the machine inventory
  /// never proved present. Lookup is indexed: its cost does not grow with
  /// the namespace's unrelated device population.
  public func device(atPath path: [UInt8]) -> AcpiDevice? {
    baselineIndex[path]
  }

  /// Reconcile one firmware notification against the current inventory and,
  /// when the inventory is unambiguous, make it the new baseline even when
  /// the notification itself is unrelated. Keeping the baseline current is
  /// deliberate: an unrelated notification may follow firmware methods that
  /// changed resources, and a later hot-plug event must not re-report that
  /// already-observed state.
  public mutating func reconcile(
    noticeValue: UInt64,
    notifiedPath: [UInt8],
    devices after: [AcpiDevice]
  ) -> Result<AcpiHotPlugReconciliation, AcpiHotPlugRejection> {
    guard let afterIndex = Self.index(after) else {
      return .failure(.duplicatePath(Self.duplicate(in: after) ?? []))
    }
    let beforeIndex = baselineIndex
    var arrived: [AcpiDevice] = []
    var changed: [AcpiHotPlugDeviceChange] = []
    for device in after {
      guard let before = beforeIndex[device.path] else {
        arrived.append(device)
        continue
      }
      if !Self.sameDefinition(before, device) {
        changed.append(AcpiHotPlugDeviceChange(before: before, after: device))
      }
    }
    var removed: [AcpiDevice] = []
    for device in baseline where afterIndex[device.path] == nil {
      removed.append(device)
    }
    baseline = after
    baselineIndex = afterIndex

    let directive: AcpiHotPlugDirective
    switch AcpiHotPlugNoticeKind(noticeValue) {
    case .busCheck: directive = .enumerateBus
    case .deviceCheck, .deviceCheckLight: directive = .enumerateDevice
    case .ejectRequest: directive = .prepareEject
    case .unrelated: directive = .none
    }
    return .success(
      AcpiHotPlugReconciliation(
        directive: directive, notifiedPath: notifiedPath, arrived: arrived,
        changed: changed, removed: removed, inventory: after))
  }

  private static func index(_ devices: [AcpiDevice]) -> [[UInt8]: AcpiDevice]? {
    var result: [[UInt8]: AcpiDevice] = [:]
    result.reserveCapacity(devices.count)
    for device in devices {
      guard result.updateValue(device, forKey: device.path) == nil else { return nil }
    }
    return result
  }

  private static func duplicate(in devices: [AcpiDevice]) -> [UInt8]? {
    var seen: Set<[UInt8]> = []
    for device in devices where !seen.insert(device.path).inserted { return device.path }
    return nil
  }

  /// Whether two entries at the same stable path describe the same hardware
  /// definition. Node and parent node identifiers are deliberately absent:
  /// ACPI may renumber namespace nodes across removal and reinsertion even
  /// when every externally visible property is unchanged. The path is the
  /// identity key and is equal by construction.
  private static func sameDefinition(_ lhs: AcpiDevice, _ rhs: AcpiDevice) -> Bool {
    lhs.hardwareID == rhs.hardwareID && lhs.compatibleIDs == rhs.compatibleIDs
      && lhs.uniqueID == rhs.uniqueID && lhs.address == rhs.address
      && lhs.status == rhs.status && lhs.resources == rhs.resources
      && lhs.pciRoot == rhs.pciRoot && lhs.powerStates == rhs.powerStates
      && lhs.wakeCapable == rhs.wakeCapable && lhs.dmaCoherent == rhs.dmaCoherent
      && lhs.properties == rhs.properties && lhs.faulted == rhs.faulted
      && lhs.parentPath == rhs.parentPath
  }
}

extension AcpiInterpreter {
  /// Service one Notify delivery end to end: resolve the notified namespace
  /// node to its stable absolute path, enumerate the present device inventory
  /// and reconcile it against `reconciler`'s accepted baseline. The caller's
  /// interrupt or GPE shell remains responsible for dispatching Notify and for
  /// acting on the returned directive; this extension removes only the
  /// error-prone inventory comparison and path policy.
  public mutating func reconcileHotPlugNotification(
    node: AcpiNodeID,
    value: UInt64,
    reconciler: inout AcpiHotPlugReconciler
  ) -> Result<AcpiHotPlugReconciliation, AcpiHotPlugNotificationFailure> {
    guard let path = path(of: node) else { return .failure(.unknownNode(node)) }
    switch reconciler.reconcile(noticeValue: value, notifiedPath: path, devices: devices()) {
    case .success(let reconciliation): return .success(reconciliation)
    case .failure(let rejection): return .failure(.invalidInventory(rejection))
    }
  }
}

/// A complete machine inventory published because ACPI asked for device or
/// bus re-enumeration. `reconciliation` is the exact namespace evidence whose
/// directive caused it.
public struct AcpiHotPlugMachinePublication: Equatable {
  public let reconciliation: AcpiHotPlugReconciliation
  public let inventory: MachineInventory

  public init(reconciliation: AcpiHotPlugReconciliation, inventory: MachineInventory) {
    self.reconciliation = reconciliation
    self.inventory = inventory
  }

  /// Whether `path` is the notified object or inside its namespace subtree.
  /// Paths are the inventory's canonical textual form: the root ends in the
  /// root prefix itself, while every non-root child boundary is a dot.
  private static func path(_ path: [UInt8], isWithin root: [UInt8]) -> Bool {
    if root == [0x5c] { return true }
    if path == root { return true }
    guard path.count > root.count, path.starts(with: root) else { return false }
    return path[root.count] == 0x2e
  }

  /// The locations whose unchanged content still cannot be treated as the
  /// old hardware generation after this notification. ACPI Device Check,
  /// Device Check Light and Bus Check are evidence that hardware at or below
  /// the notified object may have appeared or disappeared. A same-looking
  /// remove/reinsert is invisible to content comparison, so the complete
  /// machine inventory marks the notified namespace subtree as replacement
  /// evidence. Companion objects are included under the PCI function they
  /// describe, and descendants are inherited through the machine inventory's
  /// hardware topology rather than by guessing at PCI addresses.
  ///
  /// The inventory is parent-first, so one pass propagates the exact scope.
  /// Locations absent from the old committed machine are inert when the
  /// kernel registry consumes this list, as with every other hot-plug
  /// generation marker.
  public var replacementLocations: [DeviceLocation] {
    let notified = reconciliation.notifiedPath
    var companionLocations: [UInt64: [DeviceLocation]] = [:]
    for (location, companion) in inventory.companions {
      companionLocations[companion, default: []].append(location)
    }
    var scope: Set<DeviceLocation> = []
    for device in reconciliation.inventory
    where Self.path(device.path, isWithin: notified) {
      let firmware = device.firmwareLocation
      scope.insert(.firmware(firmware))
      for location in companionLocations[firmware] ?? [] { scope.insert(location) }
    }
    guard !scope.isEmpty else { return [] }

    var marked: Set<DeviceLocation> = []
    var locations: [DeviceLocation] = []
    for device in inventory.devices {
      let inherited = device.parent.map { marked.contains($0) } ?? false
      guard scope.contains(device.location) || inherited else { continue }
      if marked.insert(device.location).inserted { locations.append(device.location) }
    }
    return locations
  }
}

/// The serialized result of one ACPI hot-plug notification at machine scope.
public enum AcpiHotPlugMachineOutcome: Equatable {
  /// The notification carries no authority to republish hardware yet. This
  /// includes unrelated notifications and eject requests; an eject becomes
  /// removal evidence only when a later complete inventory no longer reports
  /// the device.
  case deferred(AcpiHotPlugReconciliation)
  /// A complete machine inventory is ready for the kernel publication
  /// boundary. The caller still freezes kernel slot admission and invokes
  /// `KernelDeviceSpace.publishHotplug`; this owner never stages partial
  /// registry state itself.
  case published(AcpiHotPlugMachinePublication)
  /// Namespace reconciliation succeeded but the complete machine inventory
  /// was invalid. The exact directive evidence is retained with the error.
  case enumerationFailed(MachineEnumerationError, reconciliation: AcpiHotPlugReconciliation)
}

/// The exact result of asking firmware to eject one baseline ACPI device.
/// Completion means only that the device's zero-argument `_EJ0` method
/// completed; it is not removal evidence. Removal still becomes truth only
/// when the next complete inventory no longer contains the device.
public enum AcpiHotPlugEjectionOutcome: Equatable, Sendable {
  /// `_EJ0` completed. The method has no meaningful return object, so any
  /// object firmware nevertheless produced is ignored rather than decoded
  /// as status it does not carry.
  case completed
  /// The baseline device exists but has no `_EJ0` method.
  case unsupported
  /// The path names no device of the accepted inventory baseline. A caller
  /// must never be able to eject an unproven namespace object by string.
  case unknownDevice
  /// Enumeration already found the device description untrustworthy, so no
  /// further firmware authority is invoked for it.
  case faultedDevice
  /// `_EJ0` exists below the device but is not a zero-argument method.
  case malformedMethod
  /// Evaluation failed or the serialized namespace changed underneath the
  /// call. Firmware may already have performed part of the ejection, so the
  /// owner must retry only through its normal removal completion policy and
  /// must never report success.
  case uncertain
}

/// Fixed machine facts needed to translate an ACPI namespace inventory into
/// the complete machine inventory. Unlike a PCI native hot-plug owner, this
/// input deliberately has no static firmware rows: ACPI re-enumeration is the
/// source of those rows, so keeping a boot copy here would publish stale
/// hardware.
public struct AcpiHotPlugMachineInput {
  public let hosts: [MachinePciHost]
  public let routing: [UInt64: MachinePciRouting]
  public let reserved: [DeviceRange]
  public let deviceTreeIommus: FirmwareIommuSet?
  public let limit: Int

  public init(
    hosts: [MachinePciHost], routing: [UInt64: MachinePciRouting] = [:],
    reserved: [DeviceRange] = [], deviceTreeIommus: FirmwareIommuSet? = nil,
    limit: Int = HardwareRegistry.maximumLimit
  ) {
    self.hosts = hosts
    self.routing = routing
    self.reserved = reserved
    self.deviceTreeIommus = deviceTreeIommus
    self.limit = limit
  }
}

/// Serialized ACPI hot-plug machine owner. It resolves Notify evidence,
/// reconciles the complete namespace inventory and performs PCI/machine
/// enumeration for enumeration directives in one call. It owns ordering only:
/// interrupt/GPE delivery, driver ejection policy and kernel publication stay
/// outside because they belong to different serialized domains.
public struct AcpiHotPlugMachineOwner<Access: PciEnumerationAccess> {
  public private(set) var input: AcpiHotPlugMachineInput
  public private(set) var access: Access

  public init(input: AcpiHotPlugMachineInput, access: Access) {
    self.input = input
    self.access = access
  }

  /// Service one Notify delivery. `.published` output is a complete machine
  /// inventory rather than the notified subtree; it is suitable only for the
  /// registry's complete-snapshot publication boundary.
  public mutating func service<Host: AcpiHost>(
    interpreter: inout AcpiInterpreter<Host>, node: AcpiNodeID, value: UInt64,
    reconciler: inout AcpiHotPlugReconciler,
    stableIdentity: ([UInt8]) -> StableDeviceID?
  ) -> Result<AcpiHotPlugMachineOutcome, AcpiHotPlugNotificationFailure> {
    let reconciliation: AcpiHotPlugReconciliation
    switch interpreter.reconcileHotPlugNotification(
      node: node, value: value, reconciler: &reconciler)
    {
    case .failure(let failure): return .failure(failure)
    case .success(let accepted): reconciliation = accepted
    }

    switch reconciliation.directive {
    case .none, .prepareEject:
      return .success(.deferred(reconciliation))
    case .enumerateBus, .enumerateDevice:
      do throws(MachineEnumerationError) {
        let inventory = try enumerateMachine(
          firmware: reconciliation.inventory.map { MachineFirmwareDevice(acpi: $0) },
          hosts: input.hosts, routing: input.routing, reserved: input.reserved,
          deviceTreeIommus: input.deviceTreeIommus, limit: input.limit,
          access: &access, stableIdentity: stableIdentity)
        return .success(
          .published(
            AcpiHotPlugMachinePublication(
              reconciliation: reconciliation, inventory: inventory)))
      } catch {
        return .success(.enumerationFailed(error, reconciliation: reconciliation))
      }
    }
  }

  /// Ask firmware to eject the baseline device at `path` after DeviceKit's
  /// orderly removal calls have finished. The caller supplies the stable
  /// namespace path carried by the `prepareEject` reconciliation; this
  /// method looks it up in the reconciler's accepted baseline rather than
  /// trusting caller-made namespace evidence. The interpreter must be
  /// serialized with the notification service above: `_EJ0` is control
  /// authority over the same namespace and machine.
  ///
  /// The method lookup is exact below the device, never the ancestor search
  /// AML uses for an unqualified name, and the object must be a method of
  /// zero arguments. `_EJ0` has no architected return value. A completed
  /// evaluation therefore means only that the eject operation completed;
  /// it cannot prove the device left. The owner or kernel publication path
  /// establishes removal only through a later complete inventory, exactly
  /// as for surprise removal.
  public mutating func eject<Host: AcpiHost>(
    interpreter: inout AcpiInterpreter<Host>, path: [UInt8],
    reconciler: borrowing AcpiHotPlugReconciler
  ) -> AcpiHotPlugEjectionOutcome {
    guard let device = reconciler.device(atPath: path) else { return .unknownDevice }
    guard !device.faulted else { return .faultedDevice }
    var methodPath = device.path
    methodPath.append(0x2e)
    methodPath.append(contentsOf: Array("_EJ0".utf8))
    guard let method = interpreter.lookup(methodPath) else { return .unsupported }
    guard interpreter.argumentCount(of: method) == 0 else { return .malformedMethod }
    switch interpreter.evaluate(method, []) {
    case .success:
      return .completed
    case .failure:
      return .uncertain
    }
  }
}
