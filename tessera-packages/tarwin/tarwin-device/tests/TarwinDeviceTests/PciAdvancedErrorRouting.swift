import TarwinDevice
import TarwinDeviceKit
import XCTest

private let aerRootLocation = DeviceLocation.pci(segment: 0, requester: 0x0100)
private let aerBridgeLocation = DeviceLocation.pci(segment: 0, requester: 0x0200)
private let aerEndpointLocation = DeviceLocation.pci(segment: 0, requester: 0x0300)
private let aerPeerRootLocation = DeviceLocation.pci(segment: 0, requester: 0x0800)
private let aerOutsideLocation = DeviceLocation.pci(segment: 0, requester: 0x0900)

private func aerDevice(
  _ location: DeviceLocation, parent: DeviceLocation? = nil, stableLow: UInt64
) -> HardwareDevice {
  HardwareDevice(
    location: location, parent: parent,
    stable: StableDeviceID(high: 0x4145_5200_0000_0000, low: stableLow),
    identity: stableLow, deviceClass: 0x0604_00, group: nil, mmio: MmioApertureList(),
    wiredInterrupts: 0, powerStates: 1, wakeCapable: false)
}

private func aerFacts(root: Bool = false, capability present: Bool = true)
  -> PciAdvancedErrorConfigurationFacts
{
  PciAdvancedErrorConfigurationFacts(
    capability: present
      ? PciAdvancedErrorCapabilityFacts(offset: 0x100, rootErrorRegisters: root)! : nil)
}

private func aerTopologyDevices() -> [HardwareDevice] {
  [
    aerDevice(aerRootLocation, stableLow: 1),
    aerDevice(aerBridgeLocation, parent: aerRootLocation, stableLow: 2),
    aerDevice(aerEndpointLocation, parent: aerBridgeLocation, stableLow: 3),
    aerDevice(aerPeerRootLocation, stableLow: 4),
    aerDevice(aerOutsideLocation, parent: aerPeerRootLocation, stableLow: 5),
  ]
}

private func aerTopologyFacts() -> [DeviceLocation: PciAdvancedErrorConfigurationFacts] {
  [
    aerRootLocation: aerFacts(root: true),
    aerBridgeLocation: aerFacts(capability: false),
    aerEndpointLocation: aerFacts(),
    aerPeerRootLocation: aerFacts(capability: false),
    aerOutsideLocation: aerFacts(),
  ]
}

private func composeAerTopology(
  devices: [HardwareDevice] = aerTopologyDevices(),
  facts: [DeviceLocation: PciAdvancedErrorConfigurationFacts] = aerTopologyFacts(),
  rejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection] = [:],
  associations: [DeviceLocation: PciRootComplexEventCollectorAssociation] = [:],
  associationRejections: [DeviceLocation: PciRootComplexAssociationDiscoveryRejection] = [:],
  members: [DeviceLocation: [DeviceLocation]] = [:]
) -> PciAdvancedErrorTopology? {
  switch PciAdvancedErrorTopology.compose(
    devices: devices, advancedErrorFacts: facts,
    advancedErrorRejections: rejections, collectorAssociations: associations,
    collectorAssociationRejections: associationRejections, explicitRootComplexMembers: members)
  {
  case .success(let topology): return topology
  case .failure(let rejection):
    XCTFail("valid AER topology rejected: \(rejection)")
    return nil
  }
}

private final class AerRoutingCapabilities: @unchecked Sendable,
  PciAdvancedErrorRoutingShellCapabilities
{
  enum Call: Equatable {
    case invoke(DeviceLocation)
    case unroutable(
      DeviceLocation, PciAdvancedErrorRoutedMessage, PciAdvancedErrorRouteFailure)
    case unavailable(DeviceLocation, DeviceLocation, PciAdvancedErrorRoutedMessage)
    case failed(DeviceLocation, PciAdvancedErrorRootServiceFailure)
  }

  var liveEndpoints: Set<DeviceLocation>
  var calls: [Call] = []

  init(liveEndpoints: Set<DeviceLocation>) {
    self.liveEndpoints = liveEndpoints
  }

  func invokeAdvancedErrorEndpoint(at location: DeviceLocation) -> Bool {
    calls.append(.invoke(location))
    return liveEndpoints.contains(location)
  }

  func unroutableAdvancedError(
    root: DeviceLocation, message: PciAdvancedErrorRoutedMessage,
    failure: PciAdvancedErrorRouteFailure
  ) {
    calls.append(.unroutable(root, message, failure))
  }

  func unavailableAdvancedErrorEndpoint(
    root: DeviceLocation, location: DeviceLocation,
    message: PciAdvancedErrorRoutedMessage
  ) {
    calls.append(.unavailable(root, location, message))
  }

  func rootAdvancedErrorServiceFailed(
    root: DeviceLocation, failure: PciAdvancedErrorRootServiceFailure
  ) {
    calls.append(.failed(root, failure))
  }
}

final class PciAdvancedErrorRoutingTests: XCTestCase {
  func testTopologyResolvesADescendantAndCoalescesOneEndpointInterruptPerBatch() {
    guard let topology = composeAerTopology() else { return }
    let correctable = PciAdvancedErrorRootCorrectableEvent(requesterID: 0x0300, multiple: false)
    let uncorrectable = PciAdvancedErrorRootUncorrectableEvent(
      requesterID: 0x0300, multiple: false, firstFatal: false,
      nonfatalMessagesReceived: true, fatalMessagesReceived: false)
    let executor = PciAdvancedErrorRootRoutingExecutor(
      root: aerRootLocation, topology: topology,
      capabilities: AerRoutingCapabilities(liveEndpoints: [aerEndpointLocation]))
    XCTAssertNotNil(executor)
    guard let executor else { return }

    let executions = executor.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeCorrectable(correctable), .routeUncorrectable(uncorrectable)],
        acknowledgementPending: false))

    XCTAssertEqual(
      executions,
      [
        .endpointInvoked(aerEndpointLocation),
        .endpointInterruptCoalesced(aerEndpointLocation, .uncorrectable(uncorrectable)),
      ])
    XCTAssertEqual(
      executor.capabilities.calls,
      [.invoke(aerEndpointLocation)])
  }

  func testUnknownAndOutsideTopologyRequestersAreExactUnroutableEvidence() {
    guard let topology = composeAerTopology() else { return }
    let correctable = PciAdvancedErrorRootCorrectableEvent(requesterID: 0x1234, multiple: true)
    let uncorrectable = PciAdvancedErrorRootUncorrectableEvent(
      requesterID: 0x0900, multiple: false, firstFatal: true,
      nonfatalMessagesReceived: false, fatalMessagesReceived: true)
    let capabilities = AerRoutingCapabilities(liveEndpoints: [aerEndpointLocation])
    guard let executor = PciAdvancedErrorRootRoutingExecutor(
      root: aerRootLocation, topology: topology, capabilities: capabilities)
    else { return XCTFail("root executor rejected validated root") }

    let executions = executor.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeCorrectable(correctable), .routeUncorrectable(uncorrectable)],
        acknowledgementPending: false))

    let unknownLocation = DeviceLocation.pci(segment: 0, requester: 0x1234)
    XCTAssertEqual(
      executions,
      [
        .unroutable(
          root: aerRootLocation, failure: .unknownRequester(unknownLocation),
          message: .correctable(correctable)),
        .unroutable(
          root: aerRootLocation, failure: .outsideRootTopology(aerOutsideLocation),
          message: .uncorrectable(uncorrectable)),
      ])
    XCTAssertEqual(
      capabilities.calls,
      [
        .unroutable(
          aerRootLocation, .correctable(correctable), .unknownRequester(unknownLocation)),
        .unroutable(
          aerRootLocation, .uncorrectable(uncorrectable),
          .outsideRootTopology(aerOutsideLocation)),
      ])
  }

  func testAbsentAndMalformedEndpointEvidenceNeverBecomeServiceInvocations() {
    let withoutAer = DeviceLocation.pci(segment: 0, requester: 0x0500)
    let malformed = DeviceLocation.pci(segment: 0, requester: 0x0600)
    var devices = aerTopologyDevices()
    devices.append(aerDevice(withoutAer, parent: aerRootLocation, stableLow: 6))
    devices.append(aerDevice(malformed, parent: aerRootLocation, stableLow: 7))
    var facts = aerTopologyFacts()
    facts[withoutAer] = aerFacts(capability: false)
    guard let topology = composeAerTopology(
      devices: devices,
      facts: facts,
      rejections: [malformed: .malformedAdvancedErrorCapability])
    else { return }
    let capabilities = AerRoutingCapabilities(liveEndpoints: [withoutAer, malformed])
    guard let executor = PciAdvancedErrorRootRoutingExecutor(
      root: aerRootLocation, topology: topology, capabilities: capabilities)
    else { return XCTFail("root executor rejected validated root") }

    let correctable = PciAdvancedErrorRootCorrectableEvent(requesterID: 0x0500, multiple: false)
    let uncorrectable = PciAdvancedErrorRootUncorrectableEvent(
      requesterID: 0x0600, multiple: false, firstFatal: false,
      nonfatalMessagesReceived: true, fatalMessagesReceived: false)
    let executions = executor.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeCorrectable(correctable), .routeUncorrectable(uncorrectable)],
        acknowledgementPending: false))

    XCTAssertEqual(
      executions,
      [
        .unroutable(
          root: aerRootLocation, failure: .noAdvancedErrorCapability(withoutAer),
          message: .correctable(correctable)),
        .unroutable(
          root: aerRootLocation,
          failure: .malformedEndpointEvidence(malformed, .malformedAdvancedErrorCapability),
          message: .uncorrectable(uncorrectable)),
      ])
    XCTAssertFalse(capabilities.calls.contains { call in
      if case .invoke = call { return true }
      return false
    })
  }

  func testExplicitRootComplexMembershipRoutesEvidenceTheBridgeChainCannotDescribe() {
    let collector = DeviceLocation.pci(segment: 0, requester: 0x001f)
    let integrated = DeviceLocation.pci(segment: 0, requester: 0x0020)
    let devices = [
      aerDevice(collector, stableLow: 8),
      aerDevice(integrated, stableLow: 9),
    ]
    let facts: [DeviceLocation: PciAdvancedErrorConfigurationFacts] = [
      collector: aerFacts(root: true),
      integrated: aerFacts(),
    ]
    guard let withoutMembership = composeAerTopology(devices: devices, facts: facts) else {
      return
    }
    XCTAssertEqual(
      withoutMembership.resolve(root: collector, requester: 0x0020),
      .outsideRootTopology(integrated))

    guard let topology = composeAerTopology(
      devices: devices, facts: facts, members: [collector: [integrated]])
    else { return }
    XCTAssertEqual(
      topology.resolve(root: collector, requester: 0x0020), .endpoint(integrated))
  }

  func testCollectorAssociationBitmapAndBusRangeResolveRootComplexEndpoints() {
    let collector = DeviceLocation.pci(segment: 0, requester: 0x001f)
    let sameBus = DeviceLocation.pci(segment: 0, requester: 0x0020)
    let ranged = DeviceLocation.pci(segment: 0, requester: 0x0200)
    let unassociated = DeviceLocation.pci(segment: 0, requester: 0x0180)
    let devices = [
      aerDevice(collector, stableLow: 8),
      aerDevice(sameBus, stableLow: 9),
      aerDevice(ranged, stableLow: 10),
      aerDevice(unassociated, stableLow: 11),
    ]
    let facts: [DeviceLocation: PciAdvancedErrorConfigurationFacts] = [
      collector: aerFacts(root: true),
      sameBus: aerFacts(),
      ranged: aerFacts(),
      unassociated: aerFacts(),
    ]
    guard let association = PciRootComplexEventCollectorAssociation(
      capabilityOffset: 0x100, version: 2, sameBusDeviceBitmap: (1 << 4) | (1 << 3),
      associatedBuses: .range(next: 2, last: 3))
    else { return XCTFail("valid collector association rejected") }
    guard let topology = composeAerTopology(
      devices: devices, facts: facts, associations: [collector: association])
    else { return }

    XCTAssertEqual(topology.resolve(root: collector, requester: 0x0020), .endpoint(sameBus))
    XCTAssertEqual(topology.resolve(root: collector, requester: 0x0200), .endpoint(ranged))
    XCTAssertEqual(
      topology.resolve(root: collector, requester: 0x001f), .outsideRootTopology(collector))
    XCTAssertEqual(
      topology.resolve(root: collector, requester: 0x0180), .outsideRootTopology(unassociated))
  }

  func testMalformedCollectorAssociationIsExactUnroutableRootEvidence() {
    let collector = DeviceLocation.pci(segment: 0, requester: 0x001f)
    let integrated = DeviceLocation.pci(segment: 0, requester: 0x0020)
    let devices = [
      aerDevice(collector, stableLow: 8),
      aerDevice(integrated, stableLow: 9),
    ]
    let facts: [DeviceLocation: PciAdvancedErrorConfigurationFacts] = [
      collector: aerFacts(root: true),
      integrated: aerFacts(),
    ]
    guard let topology = composeAerTopology(
      devices: devices, facts: facts,
      associationRejections: [collector: .malformedAssociationCapability])
    else { return }

    XCTAssertEqual(
      topology.resolve(root: collector, requester: 0x0020),
      .malformedRootAssociation(collector, .malformedAssociationCapability))

    let capabilities = AerRoutingCapabilities(liveEndpoints: [integrated])
    guard let executor = PciAdvancedErrorRootRoutingExecutor(
      root: collector, topology: topology, capabilities: capabilities)
    else { return XCTFail("collector executor rejected validated root") }
    let correctable = PciAdvancedErrorRootCorrectableEvent(requesterID: 0x0020, multiple: false)
    let executions = executor.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeCorrectable(correctable)], acknowledgementPending: false))
    XCTAssertEqual(
      executions,
      [
        .unroutable(
          root: collector,
          failure: .malformedRootAssociation(collector, .malformedAssociationCapability),
          message: .correctable(correctable))
      ])
    XCTAssertEqual(
      capabilities.calls,
      [
        .unroutable(
          collector, .correctable(correctable),
          .malformedRootAssociation(collector, .malformedAssociationCapability))
      ])
  }

  func testMalformedTopologyCompositionFailsClosedExactly() {
    var incompleteFacts = aerTopologyFacts()
    incompleteFacts.removeValue(forKey: aerBridgeLocation)
    let incomplete = PciAdvancedErrorTopology.compose(
      devices: aerTopologyDevices(), advancedErrorFacts: incompleteFacts)
    if case .failure(let rejection) = incomplete {
      XCTAssertEqual(rejection, .missingAdvancedErrorEvidence(aerBridgeLocation))
    } else { XCTFail("inventory without AER evidence composed topology") }

    var facts = aerTopologyFacts()
    facts[.firmware(99)] = aerFacts()
    if case .failure(let rejection) = PciAdvancedErrorTopology.compose(
      devices: aerTopologyDevices(), advancedErrorFacts: facts)
    {
      XCTAssertEqual(rejection, .unknownAdvancedErrorFactsLocation(.firmware(99)))
    } else { XCTFail("facts outside the inventory composed topology") }

    let contradictory = PciAdvancedErrorTopology.compose(
      devices: aerTopologyDevices(), advancedErrorFacts: aerTopologyFacts(),
      advancedErrorRejections: [aerEndpointLocation: .capabilityListCycle])
    if case .failure(let rejection) = contradictory {
      XCTAssertEqual(rejection, .contradictoryAdvancedErrorEvidence(aerEndpointLocation))
    } else { XCTFail("contradictory enumeration evidence composed topology") }

    let danglingChild = DeviceLocation.pci(segment: 0, requester: 0x0a00)
    let danglingParent = DeviceLocation.pci(segment: 0, requester: 0x0b00)
    let dangling = PciAdvancedErrorTopology.compose(
      devices: [aerDevice(danglingChild, parent: danglingParent, stableLow: 10)],
      advancedErrorFacts: [:])
    if case .failure(let rejection) = dangling {
      XCTAssertEqual(
        rejection, .danglingPciParent(child: danglingChild, parent: danglingParent))
    } else { XCTFail("a dangling PCI parent composed topology") }

    let crossSegmentChild = DeviceLocation.pci(segment: 1, requester: 0x0100)
    let crossSegmentParent = DeviceLocation.pci(segment: 0, requester: 0x0200)
    let crossSegment = PciAdvancedErrorTopology.compose(
      devices: [
        aerDevice(crossSegmentParent, stableLow: 13),
        aerDevice(crossSegmentChild, parent: crossSegmentParent, stableLow: 14),
      ], advancedErrorFacts: [:])
    if case .failure(let rejection) = crossSegment {
      XCTAssertEqual(
        rejection,
        .pciParentOutsideSegment(child: crossSegmentChild, parent: crossSegmentParent))
    } else { XCTFail("a cross-segment PCI parent composed topology") }

    guard let association = PciRootComplexEventCollectorAssociation(
      capabilityOffset: 0x100, version: 1, sameBusDeviceBitmap: 1,
      associatedBuses: .capabilityOmitsBusNumbers)
    else { return XCTFail("valid collector association rejected") }
    let wrongAssociationRoot = PciAdvancedErrorTopology.compose(
      devices: aerTopologyDevices(), advancedErrorFacts: aerTopologyFacts(),
      collectorAssociations: [aerEndpointLocation: association])
    if case .failure(let rejection) = wrongAssociationRoot {
      XCTAssertEqual(rejection, .unknownAssociationRoot(aerEndpointLocation))
    } else { XCTFail("association evidence on an endpoint composed topology") }

    let contradictoryAssociation = PciAdvancedErrorTopology.compose(
      devices: aerTopologyDevices(), advancedErrorFacts: aerTopologyFacts(),
      collectorAssociations: [aerRootLocation: association],
      collectorAssociationRejections: [aerRootLocation: .malformedAssociationCapability])
    if case .failure(let rejection) = contradictoryAssociation {
      XCTAssertEqual(rejection, .contradictoryAssociationEvidence(aerRootLocation))
    } else { XCTFail("contradictory association evidence composed topology") }

    let first = DeviceLocation.pci(segment: 0, requester: 0x0c00)
    let second = DeviceLocation.pci(segment: 0, requester: 0x0d00)
    let cycle = PciAdvancedErrorTopology.compose(
      devices: [
        aerDevice(first, parent: second, stableLow: 11),
        aerDevice(second, parent: first, stableLow: 12),
      ], advancedErrorFacts: [:])
    if case .failure(let rejection) = cycle {
      guard case .parentCycle = rejection else {
        return XCTFail("cycle rejected as \(rejection), not parentCycle")
      }
    } else { XCTFail("a parent cycle composed topology") }
  }

  func testUnavailableEndpointAndRootServiceFailureReachTheirExactHooks() {
    guard let topology = composeAerTopology() else { return }
    let capabilities = AerRoutingCapabilities(liveEndpoints: [])
    guard let executor = PciAdvancedErrorRootRoutingExecutor(
      root: aerRootLocation, topology: topology, capabilities: capabilities)
    else { return XCTFail("root executor rejected validated root") }
    let correctable = PciAdvancedErrorRootCorrectableEvent(requesterID: 0x0300, multiple: false)
    let failure = PciAdvancedErrorRootServiceFailure.sampleReadFailed(offset: 0x130)

    let executions = executor.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeCorrectable(correctable), .serviceFailed(failure)],
        acknowledgementPending: true))

    XCTAssertEqual(
      executions,
      [
        .endpointUnavailable(
          root: aerRootLocation, location: aerEndpointLocation,
          message: .correctable(correctable)),
        .rootServiceFailed(aerRootLocation, failure),
      ])
    XCTAssertEqual(
      capabilities.calls,
      [
        .invoke(aerEndpointLocation),
        .unavailable(aerRootLocation, aerEndpointLocation, .correctable(correctable)),
        .failed(aerRootLocation, failure),
      ])
  }

  func testExecutorRequiresValidatedRootErrorEvidenceInTheSameTopology() {
    guard let topology = composeAerTopology() else { return }
    XCTAssertNil(
      PciAdvancedErrorRootRoutingExecutor(
        root: aerEndpointLocation, topology: topology,
        capabilities: AerRoutingCapabilities(liveEndpoints: [])))
    XCTAssertNil(
      PciAdvancedErrorRootRoutingExecutor(
        root: .firmware(1), topology: topology,
        capabilities: AerRoutingCapabilities(liveEndpoints: [])))
  }
}
