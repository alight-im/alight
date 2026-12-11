import TarwinDevice
import TarwinDeviceKit
import XCTest

private let aerRegistryRoot = DeviceLocation.pci(segment: 0, requester: 0x0100)
private let aerRegistryEndpoint = DeviceLocation.pci(segment: 0, requester: 0x0300)
private let aerRegistryForeign = DeviceLocation.pci(segment: 0, requester: 0x0400)

private final class AerRegistryConfigMachine {
  var words = [UInt32](repeating: 0, count: 1_024)
  var writes: [(offset: UInt32, value: UInt32)] = []
  var recurUncorrectableBits = false

  func set32(_ offset: UInt32, _ value: UInt32) {
    words[Int(offset / 4)] = value
  }

  func read32(_ offset: UInt32) -> UInt32? {
    words[Int(offset / 4)]
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    writes.append((offset, value))
    if offset == 0x104 || offset == 0x110 {
      words[Int(offset / 4)] &= ~value
      if offset == 0x104, recurUncorrectableBits {
        words[Int(offset / 4)] |= value
      }
    } else {
      words[Int(offset / 4)] = value
    }
    return true
  }
}

private struct AerRegistryConfigAccess: PciAdvancedErrorConfigAccess {
  let machine: AerRegistryConfigMachine
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private final class AerRegistryEndpointCapabilities: @unchecked Sendable,
  PciAdvancedErrorEndpointShellCapabilities
{
  enum Call: Equatable {
    case event(DeviceLocation, PciAdvancedErrorEvent)
    case recovery(DeviceLocation)
    case restart(DeviceLocation)
    case failed(DeviceLocation, PciAdvancedErrorServiceFailure)
  }

  var calls: [Call] = []

  func deliverAdvancedErrorEvent(at location: DeviceLocation, event: PciAdvancedErrorEvent) {
    calls.append(.event(location, event))
  }

  func requestAdvancedErrorDriverRecovery(at location: DeviceLocation) {
    calls.append(.recovery(location))
  }

  func restartAdvancedErrorDriver(at location: DeviceLocation) {
    calls.append(.restart(location))
  }

  func advancedErrorEndpointServiceFailed(
    at location: DeviceLocation, failure: PciAdvancedErrorServiceFailure
  ) {
    calls.append(.failed(location, failure))
  }
}

private final class AerRegistryDiagnostics: @unchecked Sendable,
  PciAdvancedErrorRoutingDiagnostics
{
  enum Call: Equatable {
    case unroutable(
      DeviceLocation, PciAdvancedErrorRoutedMessage, PciAdvancedErrorRouteFailure)
    case unavailable(DeviceLocation, DeviceLocation, PciAdvancedErrorRoutedMessage)
    case failed(DeviceLocation, PciAdvancedErrorRootServiceFailure)
  }

  var calls: [Call] = []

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

private typealias AerRegistryNode =
  PciAdvancedErrorEndpointServiceNode<AerRegistryConfigAccess, AerRegistryEndpointCapabilities>
private typealias AerRegistry =
  PciAdvancedErrorEndpointServiceRegistry<AerRegistryConfigAccess, AerRegistryEndpointCapabilities>

private func makeAerRegistryDevice(
  _ location: DeviceLocation, parent: DeviceLocation? = nil, stableLow: UInt64
) -> HardwareDevice {
  HardwareDevice(
    location: location, parent: parent,
    stable: StableDeviceID(high: 0x4145_5200_0000_0000, low: stableLow),
    identity: stableLow, deviceClass: 0x0604_00, group: nil, mmio: MmioApertureList(),
    wiredInterrupts: 0, powerStates: 1, wakeCapable: false)
}

private func makeAerRegistryFacts(root: Bool) -> PciAdvancedErrorConfigurationFacts {
  PciAdvancedErrorConfigurationFacts(
    capability: PciAdvancedErrorCapabilityFacts(
      offset: 0x100, rootErrorRegisters: root)!)
}

private func makeAerRegistryTopology(
  endpointCapable: Bool = true,
  endpointRejection: PciAdvancedErrorDiscoveryRejection? = nil
) -> PciAdvancedErrorTopology? {
  let endpointFacts = endpointCapable
    ? makeAerRegistryFacts(root: false)
    : PciAdvancedErrorConfigurationFacts(capability: nil)
  var facts: [DeviceLocation: PciAdvancedErrorConfigurationFacts] = [
    aerRegistryRoot: makeAerRegistryFacts(root: true)
  ]
  var rejections: [DeviceLocation: PciAdvancedErrorDiscoveryRejection] = [:]
  if let endpointRejection {
    rejections[aerRegistryEndpoint] = endpointRejection
  } else {
    facts[aerRegistryEndpoint] = endpointFacts
  }
  switch PciAdvancedErrorTopology.compose(
    devices: [
      makeAerRegistryDevice(aerRegistryRoot, stableLow: 1),
      makeAerRegistryDevice(aerRegistryEndpoint, parent: aerRegistryRoot, stableLow: 2),
    ],
    advancedErrorFacts: facts,
    advancedErrorRejections: rejections)
  {
  case .success(let topology): return topology
  case .failure(let rejection):
    XCTFail("valid registry topology rejected: \(rejection)")
    return nil
  }
}

private func makeAerRegistryService(
  _ machine: AerRegistryConfigMachine
) -> PciAdvancedErrorService<AerRegistryConfigAccess> {
  PciAdvancedErrorService(
    access: AerRegistryConfigAccess(machine: machine),
    facts: makeAerRegistryFacts(root: false))!
}

private func makeAerRegistryNode(
  at location: DeviceLocation,
  machine: AerRegistryConfigMachine,
  endpointCapabilities: AerRegistryEndpointCapabilities
) -> AerRegistryNode {
  AerRegistryNode(
    location: location,
    service: makeAerRegistryService(machine),
    shellExecutor: PciAdvancedErrorEndpointShellExecutor(
      capabilities: endpointCapabilities))
}

private func makeAerRegistryUncorrectableMessage() -> PciAdvancedErrorRootUncorrectableEvent {
  PciAdvancedErrorRootUncorrectableEvent(
    requesterID: 0x0300, multiple: false, firstFatal: false,
    nonfatalMessagesReceived: true, fatalMessagesReceived: false)
}

final class PciAdvancedErrorEndpointRegistryTests: XCTestCase {
  func testRegistryRoutingShellInvokesTheCompleteEndpointTurn() {
    let machine = AerRegistryConfigMachine()
    machine.set32(0x104, PciUncorrectableErrors.poisonedTlp.rawValue)
    let endpointCapabilities = AerRegistryEndpointCapabilities()
    let node = makeAerRegistryNode(
      at: aerRegistryEndpoint, machine: machine, endpointCapabilities: endpointCapabilities)
    guard let topology = makeAerRegistryTopology() else { return }
    guard case .success(let registry) = AerRegistry.compose(
      nodes: [node], topology: topology)
    else { return XCTFail("valid endpoint registry rejected") }
    let diagnostics = AerRegistryDiagnostics()
    let shell = PciAdvancedErrorEndpointRegistryRoutingShell(
      registry: registry, diagnostics: diagnostics)
    guard let routing = PciAdvancedErrorRootRoutingExecutor(
      root: aerRegistryRoot, topology: topology, capabilities: shell)
    else { return XCTFail("valid routing executor rejected") }
    let message = makeAerRegistryUncorrectableMessage()

    let executions = routing.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeUncorrectable(message)], acknowledgementPending: false))

    XCTAssertEqual(executions, [.endpointInvoked(aerRegistryEndpoint)])
    XCTAssertEqual(endpointCapabilities.calls.count, 2)
    guard case .event(aerRegistryEndpoint, let event) = endpointCapabilities.calls[0] else {
      return XCTFail("registry invocation did not deliver the endpoint event first")
    }
    XCTAssertEqual(event.nonfatalUncorrectable, [.poisonedTlp])
    XCTAssertEqual(endpointCapabilities.calls[1], .recovery(aerRegistryEndpoint))
    XCTAssertEqual(diagnostics.calls, [])
    XCTAssertEqual(machine.writes.map(\.offset), [0x104])
  }

  func testRegistryAbsenceIsExactUnavailableServiceEvidence() {
    guard let topology = makeAerRegistryTopology() else { return }
    guard case .success(let registry) = AerRegistry.compose(nodes: [], topology: topology)
    else { return XCTFail("empty endpoint registry rejected") }
    let diagnostics = AerRegistryDiagnostics()
    let shell = PciAdvancedErrorEndpointRegistryRoutingShell(
      registry: registry, diagnostics: diagnostics)
    guard let routing = PciAdvancedErrorRootRoutingExecutor(
      root: aerRegistryRoot, topology: topology, capabilities: shell)
    else { return XCTFail("valid routing executor rejected") }
    let message = makeAerRegistryUncorrectableMessage()

    let executions = routing.execute(
      PciAdvancedErrorRootServiceBatch(
        effects: [.routeUncorrectable(message)], acknowledgementPending: false))

    XCTAssertEqual(
      executions,
      [
        .endpointUnavailable(
          root: aerRegistryRoot, location: aerRegistryEndpoint,
          message: .uncorrectable(message))
      ])
    XCTAssertEqual(
      diagnostics.calls,
      [.unavailable(aerRegistryRoot, aerRegistryEndpoint, .uncorrectable(message))])
  }

  func testAcknowledgementPollRetriesHardwareWithoutDuplicatingDriverEvidence() {
    let machine = AerRegistryConfigMachine()
    machine.recurUncorrectableBits = true
    machine.set32(0x104, PciUncorrectableErrors.poisonedTlp.rawValue)
    let endpointCapabilities = AerRegistryEndpointCapabilities()
    let node = makeAerRegistryNode(
      at: aerRegistryEndpoint, machine: machine, endpointCapabilities: endpointCapabilities)
    guard let topology = makeAerRegistryTopology() else { return }
    guard case .success(let registry) = AerRegistry.compose(
      nodes: [node], topology: topology)
    else { return XCTFail("valid endpoint registry rejected") }

    XCTAssertTrue(registry.invokeAdvancedErrorEndpoint(at: aerRegistryEndpoint))
    XCTAssertTrue(registry.acknowledgementPending(at: aerRegistryEndpoint))
    XCTAssertTrue(registry.pollAdvancedErrorEndpoint(at: aerRegistryEndpoint))

    XCTAssertTrue(registry.acknowledgementPending(at: aerRegistryEndpoint))
    XCTAssertEqual(endpointCapabilities.calls.count, 2)
    guard case .event = endpointCapabilities.calls[0] else {
      return XCTFail("endpoint interrupt did not deliver an event")
    }
    XCTAssertEqual(endpointCapabilities.calls[1], .recovery(aerRegistryEndpoint))
    XCTAssertEqual(machine.writes.map(\.offset), [0x104, 0x104])
  }

  func testEcrcPolicyAndServiceReplacementUseTheExactLiveRegistryNode() {
    let machine = AerRegistryConfigMachine()
    machine.set32(0x118, 0xa0)
    let endpointCapabilities = AerRegistryEndpointCapabilities()
    let node = makeAerRegistryNode(
      at: aerRegistryEndpoint, machine: machine, endpointCapabilities: endpointCapabilities)
    guard let topology = makeAerRegistryTopology() else { return }
    guard case .success(let registry) = AerRegistry.compose(
      nodes: [node], topology: topology)
    else { return XCTFail("valid endpoint registry rejected") }

    XCTAssertEqual(
      registry.applyEcrcPolicy(at: aerRegistryEndpoint, policy: .enableSupported), .complete)
    XCTAssertNil(registry.applyEcrcPolicy(at: aerRegistryForeign, policy: .enableSupported))
    XCTAssertEqual(machine.writes.map(\.offset), [0x118])
    XCTAssertEqual(machine.writes.map(\.value), [0x1e0])

    XCTAssertTrue(
      registry.replaceService(
        at: aerRegistryEndpoint, replacement: makeAerRegistryService(machine)))
    XCTAssertFalse(
      registry.replaceService(
        at: aerRegistryForeign, replacement: makeAerRegistryService(machine)))
    XCTAssertTrue(registry.pollAdvancedErrorEndpoint(at: aerRegistryEndpoint))
    XCTAssertEqual(endpointCapabilities.calls, [])
  }

  func testRegistryCompositionRejectsContradictoryOrForeignServiceNodes() {
    let machine = AerRegistryConfigMachine()
    let endpointCapabilities = AerRegistryEndpointCapabilities()
    let validNode = makeAerRegistryNode(
      at: aerRegistryEndpoint, machine: machine, endpointCapabilities: endpointCapabilities)
    let foreignNode = makeAerRegistryNode(
      at: aerRegistryForeign, machine: machine, endpointCapabilities: endpointCapabilities)
    guard let topology = makeAerRegistryTopology() else { return }

    if case .failure(let rejection) = AerRegistry.compose(
      nodes: [foreignNode], topology: topology)
    {
      XCTAssertEqual(rejection, .endpointOutsideTopology(aerRegistryForeign))
    } else { XCTFail("foreign endpoint service composed") }

    let duplicateNode = makeAerRegistryNode(
      at: aerRegistryEndpoint, machine: machine, endpointCapabilities: endpointCapabilities)
    if case .failure(let rejection) = AerRegistry.compose(
      nodes: [validNode, duplicateNode], topology: topology)
    {
      XCTAssertEqual(rejection, .duplicateLocation(aerRegistryEndpoint))
    } else { XCTFail("duplicate endpoint service composed") }

    guard let capabilitylessTopology = makeAerRegistryTopology(endpointCapable: false)
    else { return }
    if case .failure(let rejection) = AerRegistry.compose(
      nodes: [validNode], topology: capabilitylessTopology)
    {
      XCTAssertEqual(
        rejection, .endpointWithoutAdvancedErrorCapability(aerRegistryEndpoint))
    } else { XCTFail("capability-less endpoint service composed") }

    guard let malformedTopology = makeAerRegistryTopology(
      endpointRejection: .malformedAdvancedErrorCapability)
    else { return }
    if case .failure(let rejection) = AerRegistry.compose(
      nodes: [validNode], topology: malformedTopology)
    {
      XCTAssertEqual(
        rejection,
        .endpointHasMalformedEvidence(
          aerRegistryEndpoint, .malformedAdvancedErrorCapability))
    } else { XCTFail("malformed endpoint evidence accepted a service") }
  }
}
