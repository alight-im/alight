// PCI Express Advanced Error Reporting requester topology and shell routing
// (DeviceKit.md section 10.1). The root service owns the architecture's root
// registers and emits requester evidence; this layer resolves that evidence
// through one trusted hardware-inventory generation and invokes the exact
// endpoint service. It never scans configuration space and never treats a
// same-numbered requester of a replacement topology as the old device.

import TarwinDevice

/// Why trusted PCI topology cannot be composed for AER routing. The input
/// inventory is expected to be complete for one generation: partial or
/// contradictory topology is fail-closed evidence rather than something the
/// router can work around at interrupt time.
public enum PciAdvancedErrorTopologyRejection: Error, Equatable, Sendable {
  /// One hardware location appeared twice in the generation.
  case duplicateLocation(DeviceLocation)
  /// AER facts were supplied for firmware that is not a PCI function or for
  /// a function absent from the same inventory generation.
  case unknownAdvancedErrorFactsLocation(DeviceLocation)
  /// AER discovery rejection evidence was supplied for firmware that is not
  /// a PCI function or for a function absent from the same inventory generation.
  case unknownAdvancedErrorRejectionLocation(DeviceLocation)
  /// Enumeration produced both valid facts and a rejection for one function.
  case contradictoryAdvancedErrorEvidence(DeviceLocation)
  /// A PCI function of the inventory generation has neither validated facts
  /// nor exact discovery-failure evidence. Missing evidence is not proof
  /// that the function has no AER capability.
  case missingAdvancedErrorEvidence(DeviceLocation)
  /// Root-complex endpoint association facts were supplied for firmware that
  /// is not validated root-error evidence of the same generation.
  case unknownAssociationRoot(DeviceLocation)
  /// Root-complex endpoint association failure evidence was supplied for
  /// firmware that is not validated root-error evidence of the same generation.
  case unknownAssociationRejectionLocation(DeviceLocation)
  /// Enumeration produced both association facts and an association failure
  /// for one collector.
  case contradictoryAssociationEvidence(DeviceLocation)
  /// An explicit root-complex membership row names a receiver that has no
  /// validated root-error registers in the same inventory generation.
  case unknownExplicitMemberRoot(DeviceLocation)
  /// A root-complex member is absent from the inventory generation.
  case unknownExplicitMember(root: DeviceLocation, member: DeviceLocation)
  /// One explicit membership list carries the same function twice.
  case duplicateExplicitMember(root: DeviceLocation, member: DeviceLocation)
  /// Root-error evidence is downstream evidence; a receiver is never its own
  /// routable source.
  case explicitMemberIsRoot(root: DeviceLocation, member: DeviceLocation)
  /// A requester identifier is segment-local, so explicit membership across
  /// segments cannot describe the same root-complex error domain.
  case explicitMemberOutsideSegment(root: DeviceLocation, member: DeviceLocation)
  /// A PCI child names a PCI parent absent from the same generation.
  case danglingPciParent(child: DeviceLocation, parent: DeviceLocation)
  /// PCI segment groups are independent bus-number domains; one physical
  /// parent/child bridge edge can never cross them.
  case pciParentOutsideSegment(child: DeviceLocation, parent: DeviceLocation)
  /// The parent relation cannot be walked to a root because it cycles.
  case parentCycle(DeviceLocation)
}

/// How one root-event requester resolves in trusted topology.
///
/// `.endpoint` is the only routable result. The other results preserve why
/// the root evidence cannot become an endpoint-service interrupt; they are
/// shell diagnostics, never permission to drop the root acknowledgement or
/// guess a device.
public enum PciAdvancedErrorRouteResolution: Equatable, Sendable {
  case endpoint(DeviceLocation)
  /// The shell presented a service root that is not validated root-error
  /// evidence of this topology generation.
  case invalidRoot(DeviceLocation)
  /// No function of the inventory generation carries this segment-local
  /// requester identifier.
  case unknownRequester(DeviceLocation)
  /// The requester exists, but is neither a downstream descendant of the
  /// root port nor collector-association or explicit trusted root-complex
  /// membership evidence for the receiver.
  case outsideRootTopology(DeviceLocation)
  /// The function exists in the exact topology but enumeration proved that
  /// it has no AER capability, so there is no endpoint service to interrupt.
  case noAdvancedErrorCapability(DeviceLocation)
  /// The function's AER evidence was malformed during enumeration. The
  /// rejection is preserved because fail-closed absence is not the same as
  /// an ordinary capability-less endpoint.
  case malformedEndpointEvidence(DeviceLocation, PciAdvancedErrorDiscoveryRejection)
  /// The collector's endpoint-association evidence was malformed, so the
  /// root-complex topology itself is unknown rather than merely missing one
  /// endpoint answer.
  case malformedRootAssociation(DeviceLocation, PciRootComplexAssociationDiscoveryRejection)
}

/// The immutable PCI requester topology of one hardware-inventory generation.
///
/// Replace the whole value in the same serialized reconciliation that
/// replaces hardware inventory. Requester numbers are only segment-local and
/// can be reused by a remove/reinsert, so patching an old generation in place
/// would make stale root evidence indistinguishable from evidence of its
/// replacement. Parent-chain membership covers Root Port downstream topology.
/// Functions whose error messages reach a Root Complex Event Collector are
/// resolved from enumeration's architected endpoint-association bitmap and
/// bus range; explicit membership input is only for additional trusted
/// platform topology evidence that capability cannot express.
public struct PciAdvancedErrorTopology: Sendable {
  private let allLocations: Set<DeviceLocation>
  private let pciParents: [DeviceLocation: DeviceLocation]
  private let rootReceivers: Set<DeviceLocation>
  private let endpointCapabilities: Set<DeviceLocation>
  private let discoveryRejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection]
  private let collectorAssociations: [DeviceLocation: PciRootComplexEventCollectorAssociation]
  private let associationRejections: [DeviceLocation: PciRootComplexAssociationDiscoveryRejection]
  private let explicitMembers: [DeviceLocation: Set<DeviceLocation>]

  private init(
    allLocations: Set<DeviceLocation>, pciParents: [DeviceLocation: DeviceLocation],
    rootReceivers: Set<DeviceLocation>, endpointCapabilities: Set<DeviceLocation>,
    discoveryRejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection],
    collectorAssociations: [DeviceLocation: PciRootComplexEventCollectorAssociation],
    associationRejections: [DeviceLocation: PciRootComplexAssociationDiscoveryRejection],
    explicitMembers: [DeviceLocation: Set<DeviceLocation>]
  ) {
    self.allLocations = allLocations
    self.pciParents = pciParents
    self.rootReceivers = rootReceivers
    self.endpointCapabilities = endpointCapabilities
    self.discoveryRejections = discoveryRejections
    self.collectorAssociations = collectorAssociations
    self.associationRejections = associationRejections
    self.explicitMembers = explicitMembers
  }

  /// Compose exact routing topology from one inventory generation.
  /// `advancedErrorFacts` and `advancedErrorRejections` are the inventory's
  /// already trusted scan results, keyed by function location.
  /// `collectorAssociations` and `collectorAssociationRejections` are the
  /// Root Complex Event Collector endpoint-association evidence of the same
  /// scan. `explicitRootComplexMembers` is additional trusted membership
  /// evidence only for platform topology the association capability cannot
  /// express; it never substitutes for malformed architected evidence.
  public static func compose(
    devices: [HardwareDevice],
    advancedErrorFacts: [DeviceLocation: PciAdvancedErrorConfigurationFacts],
    advancedErrorRejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection] = [:],
    collectorAssociations: [DeviceLocation: PciRootComplexEventCollectorAssociation] = [:],
    collectorAssociationRejections: [DeviceLocation: PciRootComplexAssociationDiscoveryRejection] = [:],
    explicitRootComplexMembers: [DeviceLocation: [DeviceLocation]] = [:]
  ) -> Result<PciAdvancedErrorTopology, PciAdvancedErrorTopologyRejection> {
    var allLocations = Set<DeviceLocation>()
    var pciParents: [DeviceLocation: DeviceLocation] = [:]
    var pciLocations = Set<DeviceLocation>()
    var orderedPciLocations: [DeviceLocation] = []
    for device in devices {
      guard allLocations.insert(device.location).inserted else {
        return .failure(.duplicateLocation(device.location))
      }
      if case .pci = device.location {
        pciLocations.insert(device.location)
        orderedPciLocations.append(device.location)
        if let parent = device.parent, case .pci = parent {
          pciParents[device.location] = parent
        }
      }
    }

    for (location, _) in advancedErrorFacts {
      guard case .pci = location, allLocations.contains(location) else {
        return .failure(.unknownAdvancedErrorFactsLocation(location))
      }
    }
    for (location, _) in advancedErrorRejections {
      guard case .pci = location, allLocations.contains(location) else {
        return .failure(.unknownAdvancedErrorRejectionLocation(location))
      }
      if advancedErrorFacts[location] != nil {
        return .failure(.contradictoryAdvancedErrorEvidence(location))
      }
    }

    // The complete-inventory contract includes every PCI parent. Walking a
    // missing parent at interrupt time would silently turn topology damage
    // into an out-of-scope answer, so reject it while composing the snapshot.
    for (child, parent) in pciParents {
      guard pciLocations.contains(parent) else {
        return .failure(.danglingPciParent(child: child, parent: parent))
      }
      if case .pci(let childSegment, _) = child,
        case .pci(let parentSegment, _) = parent,
        childSegment != parentSegment
      {
        return .failure(.pciParentOutsideSegment(child: child, parent: parent))
      }
    }

    // Parent cycles are impossible in valid hardware inventory, but the
    // router does not trust input merely because it is shaped like an array.
    // Prove termination here rather than looping forever in interrupt context.
    // The two-state walk is linear in the inventory even though individual PCI
    // parent chains may be long.
    var parentWalkState: [DeviceLocation: UInt8] = [:]
    // Rejections are deterministic for one input array even though the
    // membership index itself is a set.
    for start in orderedPciLocations {
      if parentWalkState[start] == 2 { continue }
      var chain: [DeviceLocation] = []
      var current = start
      while true {
        if parentWalkState[current] == 2 { break }
        if parentWalkState[current] == 1 {
          return .failure(.parentCycle(current))
        }
        parentWalkState[current] = 1
        chain.append(current)
        guard let parent = pciParents[current] else { break }
        current = parent
      }
      for location in chain { parentWalkState[location] = 2 }
    }

    // Empty evidence is an explicit `PciAdvancedErrorConfigurationFacts`
    // value, not the absence of a dictionary row. A row can be missing
    // because enumeration never decoded the function's extended chain or the
    // decode itself failed before reaching AER; treating either as a proven
    // capability-less endpoint would silently turn partial inventory into
    // authoritative interrupt-time topology.
    for location in orderedPciLocations
    where advancedErrorFacts[location] == nil && advancedErrorRejections[location] == nil {
      return .failure(.missingAdvancedErrorEvidence(location))
    }

    var rootReceivers = Set<DeviceLocation>()
    var endpointCapabilities = Set<DeviceLocation>()
    for (location, facts) in advancedErrorFacts {
      guard let capability = facts.capability else { continue }
      endpointCapabilities.insert(location)
      if capability.rootErrorRegisters { rootReceivers.insert(location) }
    }

    for (root, _) in collectorAssociations {
      guard rootReceivers.contains(root), case .pci = root else {
        return .failure(.unknownAssociationRoot(root))
      }
      if collectorAssociationRejections[root] != nil {
        return .failure(.contradictoryAssociationEvidence(root))
      }
    }
    for (root, _) in collectorAssociationRejections {
      guard rootReceivers.contains(root), case .pci = root else {
        return .failure(.unknownAssociationRejectionLocation(root))
      }
    }

    var members: [DeviceLocation: Set<DeviceLocation>] = [:]
    for (root, list) in explicitRootComplexMembers {
      guard rootReceivers.contains(root) else {
        return .failure(.unknownExplicitMemberRoot(root))
      }
      guard case .pci(let rootSegment, _) = root else {
        return .failure(.unknownExplicitMemberRoot(root))
      }
      var set = Set<DeviceLocation>()
      for member in list {
        guard member != root else {
          return .failure(.explicitMemberIsRoot(root: root, member: member))
        }
        guard case .pci(let memberSegment, _) = member, allLocations.contains(member) else {
          return .failure(.unknownExplicitMember(root: root, member: member))
        }
        guard memberSegment == rootSegment else {
          return .failure(.explicitMemberOutsideSegment(root: root, member: member))
        }
        guard set.insert(member).inserted else {
          return .failure(.duplicateExplicitMember(root: root, member: member))
        }
      }
      members[root] = set
    }

    return .success(
      PciAdvancedErrorTopology(
        allLocations: allLocations, pciParents: pciParents,
        rootReceivers: rootReceivers, endpointCapabilities: endpointCapabilities,
        discoveryRejections: advancedErrorRejections,
        collectorAssociations: collectorAssociations,
        associationRejections: collectorAssociationRejections,
        explicitMembers: members))
  }

  /// Whether trusted enumeration proves this function owns root-error
  /// registers in the topology generation.
  public func isRootErrorReceiver(_ location: DeviceLocation) -> Bool {
    rootReceivers.contains(location)
  }

  /// Whether the location is firmware of this hardware-inventory generation.
  /// Presence alone never implies AER capability.
  public func containsDevice(_ location: DeviceLocation) -> Bool {
    allLocations.contains(location)
  }

  /// Whether trusted enumeration proves the function has an AER capability
  /// suitable for a function-local endpoint service. Root-error receivers can
  /// also have this capability: root routing ownership and the function's own
  /// error status are separate architectural halves.
  public func hasAdvancedErrorServiceCapability(_ location: DeviceLocation) -> Bool {
    endpointCapabilities.contains(location)
  }

  /// The exact fail-closed AER discovery evidence for a function, if
  /// enumeration rejected it in this generation.
  public func advancedErrorDiscoveryRejection(
    at location: DeviceLocation
  ) -> PciAdvancedErrorDiscoveryRejection? {
    discoveryRejections[location]
  }

  private func isInScope(root: DeviceLocation, source: DeviceLocation) -> Bool {
    // A receiver is never downstream evidence of itself. In particular, a
    // collector association bitmap is architecture's evidence for other
    // devices on its bus; its own device bit cannot make the receiver the
    // endpoint service to interrupt for its own root capture.
    if source == root { return false }
    if explicitMembers[root]?.contains(source) == true { return true }
    if let association = collectorAssociations[root],
      case .pci(_, let collectorRequester) = root,
      case .pci(_, let candidateRequester) = source,
      association.includes(
        collectorRequester: collectorRequester, candidateRequester: candidateRequester)
    {
      return true
    }
    var current = source
    while let parent = pciParents[current] {
      if parent == root { return true }
      current = parent
    }
    return false
  }

  /// Resolve one segment-local requester identifier reported by `root`.
  /// Lookup is indexed by location; validating scope follows only the source's
  /// parent chain, never the unrelated device population.
  public func resolve(root: DeviceLocation, requester: UInt16) -> PciAdvancedErrorRouteResolution {
    guard rootReceivers.contains(root), case .pci(let segment, _) = root else {
      return .invalidRoot(root)
    }
    if let rejection = associationRejections[root] {
      return .malformedRootAssociation(root, rejection)
    }
    let source = DeviceLocation.pci(segment: segment, requester: requester)
    guard allLocations.contains(source) else { return .unknownRequester(source) }
    guard isInScope(root: root, source: source) else { return .outsideRootTopology(source) }
    if let rejection = discoveryRejections[source] {
      return .malformedEndpointEvidence(source, rejection)
    }
    guard endpointCapabilities.contains(source) else {
      return .noAdvancedErrorCapability(source)
    }
    return .endpoint(source)
  }
}

/// One root-routed error message, retaining whether it was correctable or
/// uncorrectable evidence without turning it into endpoint register state.
public enum PciAdvancedErrorRoutedMessage: Equatable, Sendable {
  case correctable(PciAdvancedErrorRootCorrectableEvent)
  case uncorrectable(PciAdvancedErrorRootUncorrectableEvent)
}

/// Why one exact routed message could not be resolved to an endpoint.
public enum PciAdvancedErrorRouteFailure: Equatable, Sendable {
  case invalidRoot(DeviceLocation)
  case unknownRequester(DeviceLocation)
  case outsideRootTopology(DeviceLocation)
  case noAdvancedErrorCapability(DeviceLocation)
  case malformedEndpointEvidence(DeviceLocation, PciAdvancedErrorDiscoveryRejection)
  case malformedRootAssociation(DeviceLocation, PciRootComplexAssociationDiscoveryRejection)
}

/// The shell capabilities used by AER root routing. Implementations are
/// serialized with the PCI family's configuration/interrupt ownership. An
/// endpoint invocation means the complete serialized endpoint-service turn —
/// sampling, driver-event effects and acknowledgement ownership — not merely
/// delivery of a boolean hint.
public protocol PciAdvancedErrorRoutingShellCapabilities:
  PciAdvancedErrorRoutingDiagnostics
{
  /// Invoke the live endpoint AER service at the exact resolved location.
  /// Return true only when that service existed for this topology generation
  /// and its interrupt turn was invoked. False is exact unavailable-service
  /// evidence; it is not a device error bit or an acknowledgement result.
  func invokeAdvancedErrorEndpoint(at location: DeviceLocation) -> Bool
}

/// One execution record returned after routing a root-service batch. These
/// values are bookkeeping evidence only: every capability invocation they
/// describe has already happened in the same serialized routing call.
public enum PciAdvancedErrorRoutingExecution: Equatable, Sendable {
  case endpointInvoked(DeviceLocation)
  /// Correctable and uncorrectable root evidence named the same endpoint in
  /// one batch. One endpoint interrupt samples both halves of that function's
  /// AER state, so the second invocation is coalesced while the exact root
  /// message remains visible in this record.
  case endpointInterruptCoalesced(DeviceLocation, PciAdvancedErrorRoutedMessage)
  case endpointUnavailable(
    root: DeviceLocation, location: DeviceLocation, message: PciAdvancedErrorRoutedMessage)
  case unroutable(
    root: DeviceLocation, failure: PciAdvancedErrorRouteFailure,
    message: PciAdvancedErrorRoutedMessage)
  case rootServiceFailed(DeviceLocation, PciAdvancedErrorRootServiceFailure)
}

/// Canonical routing executor for one root-error receiver and one immutable
/// topology generation. Construct a replacement executor in the same
/// serialized hardware-generation transition that replaces the endpoint
/// services; a stale generation must never resolve a reused requester number.
public struct PciAdvancedErrorRootRoutingExecutor<C: PciAdvancedErrorRoutingShellCapabilities>: Sendable {
  public let root: DeviceLocation
  public let topology: PciAdvancedErrorTopology
  public let capabilities: C

  /// Nil when `root` is not validated root-error evidence of `topology`.
  public init?(root: DeviceLocation, topology: PciAdvancedErrorTopology, capabilities: C) {
    guard topology.isRootErrorReceiver(root) else { return nil }
    self.root = root
    self.topology = topology
    self.capabilities = capabilities
  }

  /// Route every effect of one root-service batch in its exact order.
  /// `acknowledgementPending` is hardware retry state, not routing evidence,
  /// so it deliberately has no execution record here.
  @discardableResult
  public func execute(
    _ batch: PciAdvancedErrorRootServiceBatch
  ) -> [PciAdvancedErrorRoutingExecution] {
    var executions: [PciAdvancedErrorRoutingExecution] = []
    var lastSuccessfulEndpoint: DeviceLocation?

    func route(_ event: PciAdvancedErrorRoutedMessage, requester: UInt16) {
      switch topology.resolve(root: root, requester: requester) {
      case .endpoint(let location):
        if lastSuccessfulEndpoint == location {
          executions.append(.endpointInterruptCoalesced(location, event))
          return
        }
        lastSuccessfulEndpoint = nil
        if capabilities.invokeAdvancedErrorEndpoint(at: location) {
          lastSuccessfulEndpoint = location
          executions.append(.endpointInvoked(location))
        } else {
          capabilities.unavailableAdvancedErrorEndpoint(
            root: root, location: location, message: event)
          executions.append(
            .endpointUnavailable(root: root, location: location, message: event))
        }
      case .invalidRoot(let location):
        let failure = PciAdvancedErrorRouteFailure.invalidRoot(location)
        capabilities.unroutableAdvancedError(root: root, message: event, failure: failure)
        executions.append(.unroutable(root: root, failure: failure, message: event))
      case .unknownRequester(let location):
        let failure = PciAdvancedErrorRouteFailure.unknownRequester(location)
        capabilities.unroutableAdvancedError(root: root, message: event, failure: failure)
        executions.append(.unroutable(root: root, failure: failure, message: event))
      case .outsideRootTopology(let location):
        let failure = PciAdvancedErrorRouteFailure.outsideRootTopology(location)
        capabilities.unroutableAdvancedError(root: root, message: event, failure: failure)
        executions.append(.unroutable(root: root, failure: failure, message: event))
      case .noAdvancedErrorCapability(let location):
        let failure = PciAdvancedErrorRouteFailure.noAdvancedErrorCapability(location)
        capabilities.unroutableAdvancedError(root: root, message: event, failure: failure)
        executions.append(.unroutable(root: root, failure: failure, message: event))
      case .malformedEndpointEvidence(let location, let rejection):
        let failure = PciAdvancedErrorRouteFailure.malformedEndpointEvidence(location, rejection)
        capabilities.unroutableAdvancedError(root: root, message: event, failure: failure)
        executions.append(.unroutable(root: root, failure: failure, message: event))
      case .malformedRootAssociation(let location, let rejection):
        let failure = PciAdvancedErrorRouteFailure.malformedRootAssociation(location, rejection)
        capabilities.unroutableAdvancedError(root: root, message: event, failure: failure)
        executions.append(.unroutable(root: root, failure: failure, message: event))
      }
    }

    for effect in batch.effects {
      switch effect {
      case .routeCorrectable(let correctable):
        route(.correctable(correctable), requester: correctable.requesterID)
      case .routeUncorrectable(let uncorrectable):
        route(.uncorrectable(uncorrectable), requester: uncorrectable.requesterID)
      case .serviceFailed(let failure):
        capabilities.rootAdvancedErrorServiceFailed(root: root, failure: failure)
        executions.append(.rootServiceFailed(root, failure))
      }
    }
    return executions
  }
}
