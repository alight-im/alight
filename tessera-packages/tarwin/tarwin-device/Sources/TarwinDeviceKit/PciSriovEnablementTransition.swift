import TarwinDevice

// PCI-family composition of SR-IOV enablement (DeviceKit.md section 10.1).
// The register machine in TarwinDevice owns only the configuration sequence;
// this adapter supplies the exact policy closure that sequence requires.
// The same trusted capability, physical-function requester, host page size,
// bridge bus window and VF BAR capacity are used both while the feature is
// being programmed and when the completed answer is turned into ordered VF
// node plans, so the machine cannot scan or publish geometry that was not
// the geometry validated after NumVFs was written.
//
// The adapter still does not scan buses, assign upstream apertures or publish
// registry nodes. It returns the ordered publication plan; the manager shell
// owns those effects after the completed 100 ms boundary.

/// The answer of one serialized SR-IOV enable operation. `complete` carries
/// the virtual-function node plans in ascending VF order, exactly as
/// validated from the NumVFs-dependent reread geometry.
public enum PciSriovEnablementTransitionAnswer: Equatable, Sendable {
  case complete([PciVirtualFunctionNodePlan])
  case uncertain
  case unsupported
  case fault
  case busy
}

/// One SR-IOV transition for one physical function. Construction selects the
/// same system page size that `pciSriovEnablement` would select, and every
/// live reread of First VF Offset/VF Stride is validated by that production
/// decision function rather than by a caller-restated subset of the policy.
public struct PciSriovEnablementTransition<Access: PciSriovConfigAccess & ~Copyable>: ~Copyable {
  public var programmer: PciSriovFeatureProgrammer<Access>
  private let capability: PciSriovCapability
  private let physicalFunction: UInt16
  private let count: UInt16
  private let hostPageBytes: UInt64
  private let subordinateBus: UInt8
  private let bars: [PciSriovBar]

  public init?(
    access: consuming Access, facts: PciSriovConfigurationFacts,
    physicalFunction: UInt16, count: UInt16, hostPageBytes: UInt64,
    subordinateBus: UInt8, bars: [PciSriovBar]
  ) {
    guard let capability = facts.policyCapability,
      let page = capability.systemPageSizeWord(hostPageBytes: hostPageBytes),
      let programmer = PciSriovFeatureProgrammer(
        access: access, facts: facts, count: count, systemPageSize: page)
    else { return nil }
    self.programmer = programmer
    self.capability = capability
    self.physicalFunction = physicalFunction
    self.count = count
    self.hostPageBytes = hostPageBytes
    self.subordinateBus = subordinateBus
    self.bars = bars
  }

  public var inProgress: Bool { programmer.inProgress }

  private func decision(
    for geometry: PciSriovRereadGeometry
  ) -> PciSriovEnablement {
    pciSriovEnablement(
      capability: capability, physicalFunction: physicalFunction, count: count,
      firstVFOffset: geometry.firstVFOffset, vfStride: geometry.vfStride,
      hostPageBytes: hostPageBytes, subordinateBus: subordinateBus, bars: bars)
  }

  /// Continue enablement. The geometry closure passed to the register
  /// machine is exactly `pciSriovEnablement` over this transition's trusted
  /// inputs. A live geometry that fails requester distinctness, the bridge
  /// bus window or VF BAR capacity unwinds NumVFs before any VF becomes
  /// visible and reports `.unsupported`. On completion the same deterministic
  /// decision is evaluated again from the geometry retained at validation;
  /// this repetition allocates no hardware authority — it reconstructs the
  /// already admitted publication plan without trusting caller side effects.
  public mutating func enable() -> PciSriovEnablementTransitionAnswer {
    let capability = self.capability
    let physicalFunction = self.physicalFunction
    let count = self.count
    let hostPageBytes = self.hostPageBytes
    let subordinateBus = self.subordinateBus
    let bars = self.bars
    let systemPageSize = programmer.systemPageSize
    let completion = programmer.enable { geometry in
      switch pciSriovEnablement(
        capability: capability, physicalFunction: physicalFunction, count: count,
        firstVFOffset: geometry.firstVFOffset, vfStride: geometry.vfStride,
        hostPageBytes: hostPageBytes, subordinateBus: subordinateBus, bars: bars)
      {
      case .enable(let admittedPage, let admittedCount, _):
        return admittedPage == systemPageSize && admittedCount == count
      case .refuse:
        return false
      }
    }
    switch completion {
    case .complete:
      guard let geometry = programmer.rereadGeometry else { return .fault }
      switch decision(for: geometry) {
      case .enable(let admittedPage, let admittedCount, let virtualFunctions):
        guard admittedPage == systemPageSize, admittedCount == count else { return .fault }
        return .complete(virtualFunctions)
      case .refuse:
        // The register machine completed only after this same decision
        // accepted the retained geometry. A refusal here means the adapter's
        // immutable inputs were contradicted, which is machinery fault
        // evidence rather than a new hardware state.
        return .fault
      }
    case .uncertain: return .uncertain
    case .unsupported: return .unsupported
    case .fault: return .fault
    case .busy: return .busy
    }
  }

  /// Continue register teardown. The PCI family must already have removed
  /// every VF node and driver binding; this operation owns only the exact
  /// control/NumVFs sequence and its mandatory disable interval.
  public mutating func disable() -> DeviceControlCompletion {
    programmer.disable()
  }
}
