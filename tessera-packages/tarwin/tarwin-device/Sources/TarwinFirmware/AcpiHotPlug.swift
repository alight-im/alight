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

  public init(
    directive: AcpiHotPlugDirective, notifiedPath: [UInt8], arrived: [AcpiDevice],
    changed: [AcpiHotPlugDeviceChange], removed: [AcpiDevice]
  ) {
    self.directive = directive
    self.notifiedPath = notifiedPath
    self.arrived = arrived
    self.changed = changed
    self.removed = removed
  }
}

/// Why a candidate inventory was not accepted as the next hot-plug baseline.
/// Duplicate paths are ambiguous identity evidence and must not be silently
/// resolved by taking either side.
public enum AcpiHotPlugRejection: Equatable, Sendable {
  case duplicatePath([UInt8])
}

/// Why the interpreter-level notification adapter could not produce a
/// reconciliation. An unknown node is never treated as machine-wide removal;
/// invalid inventory evidence preserves the reconciler's exact refusal.
public enum AcpiHotPlugNotificationFailure: Equatable, Sendable {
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

  /// Establish the inventory against which the first notification is
  /// compared. This is normally the inventory section 19.1 enumerated at
  /// boot. Duplicate paths reject initialization because they cannot serve
  /// as identity.
  public init?(devices: [AcpiDevice]) {
    guard Self.index(devices) != nil else { return nil }
    baseline = devices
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
    let beforeIndex = Self.index(baseline)
    var arrived: [AcpiDevice] = []
    var changed: [AcpiHotPlugDeviceChange] = []
    for device in after {
      guard let before = beforeIndex?[device.path] else {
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
        changed: changed, removed: removed))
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
