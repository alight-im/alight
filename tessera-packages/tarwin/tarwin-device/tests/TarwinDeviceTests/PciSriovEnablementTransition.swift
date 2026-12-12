import TarwinDevice
import TarwinDeviceKit
import XCTest

private func sriovBars(perVF: UInt64 = 4_096, aperture: UInt64 = 16_384) -> [PciSriovBar] {
  [PciSriovBar(perVirtualFunctionBytes: perVF, assignedApertureBytes: aperture)!]
}

private func makeTransition(
  _ machine: SriovConfigMachine,
  subordinateBus: UInt8 = 4,
  bars: [PciSriovBar] = sriovBars()
) -> PciSriovEnablementTransition<SriovAccess> {
  PciSriovEnablementTransition(
    access: SriovAccess(machine: machine), facts: sriovFacts(),
    physicalFunction: 0x0308, count: 3, hostPageBytes: 4_096,
    subordinateBus: subordinateBus, bars: bars)!
}

private func transitionConstructs(
  _ machine: SriovConfigMachine,
  hostPageBytes: UInt64
) -> Bool {
  let transition = PciSriovEnablementTransition(
    access: SriovAccess(machine: machine), facts: sriovFacts(),
    physicalFunction: 0x0308, count: 3, hostPageBytes: hostPageBytes,
    subordinateBus: 4, bars: sriovBars())
  switch transition {
  case .none: return false
  case .some: return true
  }
}

final class PciSriovEnablementTransitionTests: XCTestCase {
  func testCompletedTransitionReturnsExactlyTheValidatedAscendingNodePlans() {
    let machine = SriovConfigMachine()
    var transition = makeTransition(machine)

    XCTAssertEqual(transition.enable(), .uncertain)
    XCTAssertTrue(transition.inProgress)
    XCTAssertEqual(
      machine.writes.map { $0.offset }, [0x120, 0x110, 0x108])
    XCTAssertEqual(machine.writes[0].value, 1)

    machine.now = PciSriovFeatureProgrammer<SriovAccess>.enableNanoseconds
    XCTAssertEqual(
      transition.enable(),
      .complete([
        PciVirtualFunctionNodePlan(index: 0, requester: 0x0320, deviceID: 0x1042),
        PciVirtualFunctionNodePlan(index: 1, requester: 0x0323, deviceID: 0x1042),
        PciVirtualFunctionNodePlan(index: 2, requester: 0x0326, deviceID: 0x1042),
      ]))
    XCTAssertFalse(transition.inProgress)
  }

  func testLiveGeometryOutsideTheBridgeWindowUnwindsBeforeVisibility() {
    let machine = SriovConfigMachine()
    var transition = makeTransition(machine, subordinateBus: 2)

    XCTAssertEqual(transition.enable(), .unsupported)
    XCTAssertEqual(machine.read16(0x108), 0x10)
    XCTAssertEqual(machine.read16(0x110), 0)
    XCTAssertEqual(machine.writes.map { $0.offset }, [0x120, 0x110, 0x110])
  }

  func testInsufficientVfBarCapacityAndMalformedLiveGeometryAreUnsupported() {
    let smallBarMachine = SriovConfigMachine()
    var smallBar = makeTransition(
      smallBarMachine, bars: sriovBars(aperture: 8_192))
    XCTAssertEqual(smallBar.enable(), .unsupported)
    XCTAssertEqual(smallBarMachine.read16(0x110), 0)

    let aliasedMachine = SriovConfigMachine()
    aliasedMachine.geometryWithVfs = 0
    var aliased = makeTransition(aliasedMachine)
    XCTAssertEqual(aliased.enable(), .unsupported)
    XCTAssertEqual(aliasedMachine.read16(0x108), 0x10)
  }

  func testConstructorUsesTheSameHostPageSelectionAsThePolicyDecision() {
    let machine = SriovConfigMachine()
    XCTAssertTrue(transitionConstructs(machine, hostPageBytes: 4_096))
    XCTAssertTrue(transitionConstructs(machine, hostPageBytes: 65_536))
    XCTAssertFalse(transitionConstructs(machine, hostPageBytes: 131_072))
    XCTAssertFalse(transitionConstructs(machine, hostPageBytes: 2_048))
  }
}
