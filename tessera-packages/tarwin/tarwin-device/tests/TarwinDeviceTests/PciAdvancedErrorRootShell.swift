import TarwinDevice
import TarwinDeviceKit
import XCTest

private let aerRootShellRoot = DeviceLocation.pci(segment: 0, requester: 0x0100)
private let aerRootShellEndpoint = DeviceLocation.pci(segment: 0, requester: 0x0300)

private final class AerRootShellConfigMachine {
  var words = [UInt32](repeating: 0, count: 1_024)
  var writes: [(offset: UInt32, value: UInt32)] = []
  var recurRootStatusBits = false
  var refuseRootStatusWrite = false

  func set32(_ offset: UInt32, _ value: UInt32) {
    words[Int(offset / 4)] = value
  }

  func read32(_ offset: UInt32) -> UInt32? {
    words[Int(offset / 4)]
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    writes.append((offset, value))
    if offset == 0x130, refuseRootStatusWrite { return false }
    if offset == 0x130 {
      words[Int(offset / 4)] &= ~value
      if recurRootStatusBits { words[Int(offset / 4)] |= value & 0x7f }
    } else {
      words[Int(offset / 4)] = value
    }
    return true
  }
}

private struct AerRootShellAccess: PciAdvancedErrorConfigAccess {
  let machine: AerRootShellConfigMachine
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private func makeAerRootShellService(
  _ machine: AerRootShellConfigMachine
) -> PciAdvancedErrorRootService<AerRootShellAccess> {
  PciAdvancedErrorRootService(
    access: AerRootShellAccess(machine: machine),
    facts: PciAdvancedErrorConfigurationFacts(
      capability: PciAdvancedErrorCapabilityFacts(
        offset: 0x100, rootErrorRegisters: true)!))!
}

private func makeAerRootShellDevice(
  _ location: DeviceLocation, parent: DeviceLocation? = nil, stableLow: UInt64
) -> HardwareDevice {
  HardwareDevice(
    location: location, parent: parent,
    stable: StableDeviceID(high: 0x4145_5200_0000_0000, low: stableLow),
    identity: stableLow, deviceClass: 0x0604_00, group: nil, mmio: MmioApertureList(),
    wiredInterrupts: 0, powerStates: 1, wakeCapable: false)
}

private func makeAerRootShellTopology() -> PciAdvancedErrorTopology? {
  let rootFacts = PciAdvancedErrorConfigurationFacts(
    capability: PciAdvancedErrorCapabilityFacts(
      offset: 0x100, rootErrorRegisters: true)!)
  let endpointFacts = PciAdvancedErrorConfigurationFacts(
    capability: PciAdvancedErrorCapabilityFacts(offset: 0x100)!)
  switch PciAdvancedErrorTopology.compose(
    devices: [
      makeAerRootShellDevice(aerRootShellRoot, stableLow: 1),
      makeAerRootShellDevice(aerRootShellEndpoint, parent: aerRootShellRoot, stableLow: 2),
    ],
    advancedErrorFacts: [
      aerRootShellRoot: rootFacts,
      aerRootShellEndpoint: endpointFacts,
    ])
  {
  case .success(let topology): return topology
  case .failure(let rejection):
    XCTFail("valid root-shell topology rejected: \(rejection)")
    return nil
  }
}

private final class AerRootShellRoutingCapabilities: @unchecked Sendable,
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

final class PciAdvancedErrorRootShellTests: XCTestCase {
  func testInterruptRoutesTheCapturedRequesterInTheSameSerializedTurn() {
    let machine = AerRootShellConfigMachine()
    machine.set32(0x130, 1)
    machine.set32(0x134, 0x0000_0300)
    var service = makeAerRootShellService(machine)
    guard let topology = makeAerRootShellTopology() else { return }
    let capabilities = AerRootShellRoutingCapabilities(
      liveEndpoints: [aerRootShellEndpoint])
    guard let executor = PciAdvancedErrorRootShellExecutor(
      root: aerRootShellRoot, topology: topology, capabilities: capabilities)
    else { return XCTFail("validated root-shell executor rejected") }

    let turn = executor.interrupt(service: &service)

    XCTAssertFalse(turn.serviceBatch.acknowledgementPending)
    XCTAssertEqual(turn.serviceBatch.effects.count, 1)
    guard case .routeCorrectable(let correctable) = turn.serviceBatch.effects[0] else {
      return XCTFail("root capture did not emit correctable routing first")
    }
    XCTAssertEqual(correctable.requesterID, 0x0300)
    XCTAssertEqual(turn.routingExecutions, [.endpointInvoked(aerRootShellEndpoint)])
    XCTAssertEqual(capabilities.calls, [.invoke(aerRootShellEndpoint)])
    XCTAssertEqual(machine.writes.map(\.offset), [0x130])
    XCTAssertEqual(machine.writes.map(\.value), [1])
  }

  func testUncertainAcknowledgementPollNeverDuplicatesEndpointRouting() {
    let machine = AerRootShellConfigMachine()
    machine.recurRootStatusBits = true
    machine.set32(0x130, 1)
    machine.set32(0x134, 0x0000_0300)
    var service = makeAerRootShellService(machine)
    guard let topology = makeAerRootShellTopology() else { return }
    let capabilities = AerRootShellRoutingCapabilities(
      liveEndpoints: [aerRootShellEndpoint])
    guard let executor = PciAdvancedErrorRootShellExecutor(
      root: aerRootShellRoot, topology: topology, capabilities: capabilities)
    else { return XCTFail("validated root-shell executor rejected") }

    let interruptTurn = executor.interrupt(service: &service)
    let pollTurn = executor.poll(service: &service)

    XCTAssertTrue(interruptTurn.serviceBatch.acknowledgementPending)
    XCTAssertEqual(interruptTurn.routingExecutions, [.endpointInvoked(aerRootShellEndpoint)])
    XCTAssertTrue(pollTurn.serviceBatch.acknowledgementPending)
    XCTAssertEqual(pollTurn.serviceBatch.effects, [])
    XCTAssertEqual(pollTurn.routingExecutions, [])
    XCTAssertEqual(capabilities.calls, [.invoke(aerRootShellEndpoint)])
    XCTAssertEqual(machine.writes.map(\.offset), [0x130, 0x130])
  }

  func testFailedAcknowledgementPollReachesOnlyTheRootFailureHook() {
    let machine = AerRootShellConfigMachine()
    machine.recurRootStatusBits = true
    machine.set32(0x130, 1)
    machine.set32(0x134, 0x0000_0300)
    var service = makeAerRootShellService(machine)
    guard let topology = makeAerRootShellTopology() else { return }
    let capabilities = AerRootShellRoutingCapabilities(
      liveEndpoints: [aerRootShellEndpoint])
    guard let executor = PciAdvancedErrorRootShellExecutor(
      root: aerRootShellRoot, topology: topology, capabilities: capabilities)
    else { return XCTFail("validated root-shell executor rejected") }

    let interruptTurn = executor.interrupt(service: &service)
    machine.recurRootStatusBits = false
    machine.refuseRootStatusWrite = true
    let pollTurn = executor.poll(service: &service)

    XCTAssertTrue(interruptTurn.serviceBatch.acknowledgementPending)
    XCTAssertEqual(interruptTurn.routingExecutions, [.endpointInvoked(aerRootShellEndpoint)])
    XCTAssertEqual(pollTurn.serviceBatch.effects.count, 1)
    guard case .serviceFailed(let failure) = pollTurn.serviceBatch.effects[0] else {
      return XCTFail("failed root acknowledgement did not produce service failure")
    }
    XCTAssertEqual(failure, .acknowledgementTransactionFault(offset: 0x130))
    XCTAssertEqual(
      pollTurn.routingExecutions, [.rootServiceFailed(aerRootShellRoot, failure)])
    XCTAssertEqual(
      capabilities.calls,
      [.invoke(aerRootShellEndpoint), .failed(aerRootShellRoot, failure)])
  }

  func testCommandControlUsesTheSameSerializedRootService() {
    let machine = AerRootShellConfigMachine()
    var service = makeAerRootShellService(machine)
    guard let topology = makeAerRootShellTopology() else { return }
    let capabilities = AerRootShellRoutingCapabilities(liveEndpoints: [])
    guard let executor = PciAdvancedErrorRootShellExecutor(
      root: aerRootShellRoot, topology: topology, capabilities: capabilities)
    else { return XCTFail("validated root-shell executor rejected") }

    XCTAssertEqual(
      executor.writeCommand(service: &service, command: .all), .complete)
    XCTAssertEqual(machine.writes.map(\.offset), [0x12c])
    XCTAssertEqual(machine.writes.map(\.value), [PciAdvancedErrorRootCommand.all.rawValue])
    XCTAssertEqual(
      try? executor.readCommand(service: &service).get(), .all)
    XCTAssertEqual(
      executor.writeCommand(
        service: &service,
        command: PciAdvancedErrorRootCommand(rawValue: 1 << 8)),
      .invalidCommand(rawValue: 1 << 8))
    XCTAssertEqual(machine.writes.map(\.offset), [0x12c])
    XCTAssertEqual(capabilities.calls, [])
  }

  func testQuiescentPollInvokesNoRoutingCapability() {
    let machine = AerRootShellConfigMachine()
    var service = makeAerRootShellService(machine)
    guard let topology = makeAerRootShellTopology() else { return }
    let capabilities = AerRootShellRoutingCapabilities(liveEndpoints: [])
    guard let executor = PciAdvancedErrorRootShellExecutor(
      root: aerRootShellRoot, topology: topology, capabilities: capabilities)
    else { return XCTFail("validated root-shell executor rejected") }

    let turn = executor.poll(service: &service)

    XCTAssertEqual(turn.serviceBatch, .quiescent)
    XCTAssertEqual(turn.routingExecutions, [])
    XCTAssertEqual(capabilities.calls, [])
  }
}
