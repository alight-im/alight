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
// The adapter still does not scan buses, choose upstream apertures or publish
// registry nodes. It returns the ordered publication plan; the manager shell
// owns those effects after the completed 100 ms boundary.

/// The answer of one serialized SR-IOV enable operation. `complete` carries
/// the exact one-hot system-page word, BAR-numbered capacity evidence and
/// virtual-function node plans in ascending VF order, exactly as validated
/// from the NumVFs-dependent reread geometry. The page word and BAR evidence
/// remain part of the completion authority because VF BAR publication is
/// invalid under any other granularity, BAR number or aperture capacity.
public enum PciSriovEnablementTransitionAnswer: Equatable, Sendable {
  case complete(
    systemPageSize: UInt32, bars: [PciSriovBar],
    virtualFunctions: [PciVirtualFunctionNodePlan])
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
      let systemPageBytes = pciSriovSystemPageBytes(systemPageSize: page),
      let orderedBars = pciSriovValidatedBars(
        bars, count: count, systemPageBytes: systemPageBytes, layout: capability.vfBarLayout),
      let programmer = PciSriovFeatureProgrammer(
        access: access, facts: facts, count: count, systemPageSize: page)
    else { return nil }
    self.programmer = programmer
    self.capability = capability
    self.physicalFunction = physicalFunction
    self.count = count
    self.hostPageBytes = hostPageBytes
    self.subordinateBus = subordinateBus
    self.bars = orderedBars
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
      case .enable(
        systemPageSize: let admittedPage, count: let admittedCount, bars: _, virtualFunctions: _):
        return admittedPage == systemPageSize && admittedCount == count
      case .refuse:
        return false
      }
    }
    switch completion {
    case .complete:
      guard let geometry = programmer.rereadGeometry else { return .fault }
      switch decision(for: geometry) {
      case .enable(
        systemPageSize: let admittedPage, count: let admittedCount, bars: let admittedBars,
        virtualFunctions: let virtualFunctions):
        guard admittedPage == systemPageSize, admittedCount == count else { return .fault }
        return .complete(
          systemPageSize: admittedPage, bars: admittedBars, virtualFunctions: virtualFunctions)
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

/// Produce the exact child-node resource publication plan for one completed
/// enablement. `uncertain`, `unsupported`, `fault` and `busy` answers return
/// nil because they carry no authority to scan or publish any VF. A complete
/// answer still has no BAR resources by itself: trusted upstream windows are
/// accepted only with the completed memory type, system page granularity,
/// slice size, BAR number and aperture length, then validated and subdivided.
/// Nil means no partial plan may be published.
public func pciSriovPublicationPlans(
  completing answer: PciSriovEnablementTransitionAnswer, windows: [PciSriovBarWindow]
) -> [PciVirtualFunctionNodePlan]? {
  guard case .complete(
    systemPageSize: let systemPageSize, bars: let bars,
    virtualFunctions: let virtualFunctions) = answer,
    windows.count == bars.count,
    let systemPageBytes = pciSriovSystemPageBytes(systemPageSize: systemPageSize)
  else { return nil }
  for bar in bars {
    guard let window = windows.first(where: { $0.barIndex == bar.barIndex }),
      window.prefetchable == bar.prefetchable,
      window.perVirtualFunctionBytes == bar.perVirtualFunctionBytes,
      window.aperture.length == bar.assignedApertureBytes,
      window.systemPageBytes == systemPageBytes
    else { return nil }
  }
  return pciSriovAssignVirtualFunctionBars(virtualFunctions, windows: windows)
}
