/// What kind of machine this is, as its firmware describes it (devicetree
/// `chassis-type`, the ACPI FADT's preferred power-management profile). The
/// power policy takes two facts from it: whether skin temperature applies
/// (Tarwin §26.4 rule 3) and whether connected standby is offered (§26.1).
public enum MachineForm: UInt8, Equatable, Sendable {
  /// Firmware does not say. Neither handheld nor mobile.
  case unspecified
  case desktop
  case laptop
  /// A laptop that is also used as a tablet.
  case convertible
  case server
  case tablet
  case handset
  case watch
  /// An appliance with no form a person carries or sits at.
  case embedded

  /// Held or worn against the body while it runs, so a skin zone is
  /// required and its targets apply, docked or not.
  public var isHandheld: Bool {
    switch self {
    case .convertible, .tablet, .handset, .watch: true
    case .unspecified, .desktop, .laptop, .server, .embedded: false
    }
  }

  /// A mobile device: the machines connected standby exists on.
  public var isMobile: Bool {
    switch self {
    case .laptop, .convertible, .tablet, .handset, .watch: true
    case .unspecified, .desktop, .server, .embedded: false
    }
  }
}

extension SystemSleep {
  /// A controller for a machine of `form`: connected standby is offered on
  /// mobile devices and refused elsewhere.
  public init?(
    nodes: Int, dependencies: UnsafeBufferPointer<PowerEdge>,
    scratch: UnsafeMutableBufferPointer<Int>, order: UnsafeMutableBufferPointer<Int>,
    gate: UnsafePointer<WakeGate>, form: MachineForm
  ) {
    self.init(
      nodes: nodes, dependencies: dependencies, scratch: scratch, order: order, gate: gate,
      connectedStandbySupported: form.isMobile)
  }
}

extension ThermalZones {
  /// `evaluate(now:handheld:)` for a machine of `form`.
  public func evaluate(now: UInt64, form: MachineForm) -> ThermalZoneEvaluation {
    evaluate(now: now, handheld: form.isHandheld)
  }
}
