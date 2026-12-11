import TarwinDevice
import TarwinDeviceKit
import XCTest

private let aerEndpointShellLocation = DeviceLocation.pci(segment: 0, requester: 0x0300)

private final class AerEndpointShellCapabilities: @unchecked Sendable,
  PciAdvancedErrorEndpointShellCapabilities
{
  enum Call: Equatable {
    case event(DeviceLocation, PciAdvancedErrorEvent)
    case recovery(DeviceLocation)
    case restart(DeviceLocation)
    case failed(DeviceLocation, PciAdvancedErrorServiceFailure)
  }

  var calls: [Call] = []

  func deliverAdvancedErrorEvent(
    at location: DeviceLocation, event: PciAdvancedErrorEvent
  ) {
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

private func aerEndpointEvent(
  correctable: PciCorrectableErrors = [],
  nonfatal: PciUncorrectableErrors = [],
  fatal: PciUncorrectableErrors = []
) -> PciAdvancedErrorEvent {
  PciAdvancedErrorEvent(
    correctable: correctable, nonfatalUncorrectable: nonfatal,
    fatalUncorrectable: fatal)
}

private final class EndpointShellConfigMachine {
  var words = [UInt32](repeating: 0, count: 1_024)
  var writes: [(offset: UInt32, value: UInt32)] = []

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
    } else {
      words[Int(offset / 4)] = value
    }
    return true
  }
}

private struct EndpointShellConfigAccess: PciAdvancedErrorConfigAccess {
  let machine: EndpointShellConfigMachine
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.write32(offset, value)
  }
}

private func makeEndpointShellService(
  _ machine: EndpointShellConfigMachine
) -> PciAdvancedErrorService<EndpointShellConfigAccess> {
  PciAdvancedErrorService(
    access: EndpointShellConfigAccess(machine: machine),
    facts: PciAdvancedErrorConfigurationFacts(
      capability: PciAdvancedErrorCapabilityFacts(offset: 0x100)!))!
}

final class PciAdvancedErrorEndpointShellTests: XCTestCase {
  func testCorrectableEventReachesOnlyDriverEventTransport() {
    let capabilities = AerEndpointShellCapabilities()
    let executor = PciAdvancedErrorEndpointShellExecutor(capabilities: capabilities)
    let event = aerEndpointEvent(correctable: [.receiver, .badTlp])

    let executions = executor.execute(
      PciAdvancedErrorServiceBatch(effects: [.deliverEvent(event)], acknowledgementPending: false),
      at: aerEndpointShellLocation)

    XCTAssertEqual(executions, [.eventDelivered(aerEndpointShellLocation, event)])
    XCTAssertEqual(capabilities.calls, [.event(aerEndpointShellLocation, event)])
  }

  func testNonfatalRecoveryAndFatalRestartKeepEventBeforeManagementAction() {
    let capabilities = AerEndpointShellCapabilities()
    let executor = PciAdvancedErrorEndpointShellExecutor(capabilities: capabilities)
    let nonfatalEvent = aerEndpointEvent(nonfatal: [.poisonedTlp])
    let fatalEvent = aerEndpointEvent(
      nonfatal: [.completionTimeout], fatal: [.malformedTlp])

    let nonfatalExecutions = executor.execute(
      PciAdvancedErrorServiceBatch(
        effects: [.deliverEvent(nonfatalEvent), .requestDriverRecovery],
        acknowledgementPending: false),
      at: aerEndpointShellLocation)
    let fatalExecutions = executor.execute(
      PciAdvancedErrorServiceBatch(
        effects: [.deliverEvent(fatalEvent), .restartDriver], acknowledgementPending: false),
      at: aerEndpointShellLocation)

    XCTAssertEqual(
      nonfatalExecutions,
      [
        .eventDelivered(aerEndpointShellLocation, nonfatalEvent),
        .driverRecoveryRequested(aerEndpointShellLocation),
      ])
    XCTAssertEqual(
      fatalExecutions,
      [
        .eventDelivered(aerEndpointShellLocation, fatalEvent),
        .driverRestartDeclared(aerEndpointShellLocation),
      ])
    XCTAssertEqual(
      capabilities.calls,
      [
        .event(aerEndpointShellLocation, nonfatalEvent),
        .recovery(aerEndpointShellLocation),
        .event(aerEndpointShellLocation, fatalEvent),
        .restart(aerEndpointShellLocation),
      ])
  }

  func testServiceFailureIsTransportedExactlyWithoutBecomingDeviceErrorEvidence() {
    let capabilities = AerEndpointShellCapabilities()
    let executor = PciAdvancedErrorEndpointShellExecutor(capabilities: capabilities)
    let event = aerEndpointEvent(correctable: [.advisoryNonfatal])
    let failure = PciAdvancedErrorServiceFailure.acknowledgementTransactionFault(offset: 0x104)

    let executions = executor.execute(
      PciAdvancedErrorServiceBatch(
        effects: [.deliverEvent(event), .serviceFailed(failure)], acknowledgementPending: false),
      at: aerEndpointShellLocation)

    XCTAssertEqual(
      executions,
      [
        .eventDelivered(aerEndpointShellLocation, event),
        .serviceFailed(aerEndpointShellLocation, failure),
      ])
    XCTAssertEqual(
      capabilities.calls,
      [
        .event(aerEndpointShellLocation, event),
        .failed(aerEndpointShellLocation, failure),
      ])
  }

  func testInterruptExecutesTheCompleteServiceTurnAndReportsAcknowledgementEvidence() {
    let machine = EndpointShellConfigMachine()
    machine.set32(0x104, PciUncorrectableErrors.poisonedTlp.rawValue)
    var service = makeEndpointShellService(machine)
    let capabilities = AerEndpointShellCapabilities()
    let executor = PciAdvancedErrorEndpointShellExecutor(capabilities: capabilities)

    let turn = executor.interrupt(service: &service, at: aerEndpointShellLocation)

    XCTAssertFalse(turn.serviceBatch.acknowledgementPending)
    XCTAssertEqual(turn.serviceBatch.effects.count, 2)
    guard case .deliverEvent(let event) = turn.serviceBatch.effects[0] else {
      return XCTFail("endpoint interrupt did not deliver its event first")
    }
    XCTAssertEqual(event.nonfatalUncorrectable, [.poisonedTlp])
    XCTAssertEqual(turn.serviceBatch.effects[1], .requestDriverRecovery)
    XCTAssertEqual(
      turn.executions,
      [
        .eventDelivered(aerEndpointShellLocation, event),
        .driverRecoveryRequested(aerEndpointShellLocation),
      ])
    XCTAssertEqual(
      capabilities.calls,
      [.event(aerEndpointShellLocation, event), .recovery(aerEndpointShellLocation)])
    XCTAssertEqual(machine.writes.map(\.offset), [0x104])
  }

  func testPollInvokesNoDriverEffectWhenAcknowledgementIsAlreadyComplete() {
    let machine = EndpointShellConfigMachine()
    var service = makeEndpointShellService(machine)
    let capabilities = AerEndpointShellCapabilities()
    let executor = PciAdvancedErrorEndpointShellExecutor(capabilities: capabilities)

    let turn = executor.poll(service: &service, at: aerEndpointShellLocation)

    XCTAssertEqual(turn.serviceBatch, .quiescent)
    XCTAssertEqual(turn.executions, [])
    XCTAssertEqual(capabilities.calls, [])
  }
}
