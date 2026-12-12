import TarwinDevice
import TarwinDeviceKit
import XCTest

/// A synchronous pair of configuration spaces behind one mediated link
/// access. Offsets are architectural byte offsets; absent bytes read as zero.
final class L1SubstateLinkMachine {
  struct Write: Equatable {
    let port: PciL1SubstateLinkPort
    let offset: UInt32
    let value: UInt32
  }

  var upstream: [UInt32: UInt32] = [:]
  var downstream: [UInt32: UInt32] = [:]
  var writes: [Write] = []
  var failNextWrite = false
  var refuseWrites = false
  var dropReads = false

  func read(port: PciL1SubstateLinkPort, offset: UInt32) -> UInt32? {
    guard !dropReads else { return nil }
    return (port == .upstream ? upstream : downstream)[offset] ?? 0
  }

  func write(port: PciL1SubstateLinkPort, offset: UInt32, value: UInt32) -> Bool {
    guard !refuseWrites else { return false }
    guard !failNextWrite else {
      failNextWrite = false
      return false
    }
    writes.append(Write(port: port, offset: offset, value: value))
    if port == .upstream { upstream[offset] = value } else { downstream[offset] = value }
    return true
  }

  func setControl1(port: PciL1SubstateLinkPort, capabilityOffset: UInt32, value: UInt32) {
    if port == .upstream { upstream[capabilityOffset + 8] = value }
    else { downstream[capabilityOffset + 8] = value }
  }

  func setControl2(port: PciL1SubstateLinkPort, capabilityOffset: UInt32, value: UInt32) {
    if port == .upstream { upstream[capabilityOffset + 12] = value }
    else { downstream[capabilityOffset + 12] = value }
  }
}

struct L1SubstateAccess: PciL1SubstateLinkConfigAccess {
  let machine: L1SubstateLinkMachine

  mutating func read32(port: PciL1SubstateLinkPort, offset: UInt32) -> UInt32? {
    machine.read(port: port, offset: offset)
  }

  mutating func write32(port: PciL1SubstateLinkPort, offset: UInt32, value: UInt32) -> Bool {
    machine.write(port: port, offset: offset, value: value)
  }
}

private func l1Facts(
  offset: UInt32,
  support: UInt32 = 0x1f,
  common: UInt8,
  powerScale: UInt8,
  powerValue: UInt8,
  control1: UInt32 = 0,
  control2: UInt32 = 0
) -> PciL1SubstateConfigurationFacts {
  var dwords = InlineArray<4, UInt32>(repeating: 0)
  dwords[0] = 0x0001_001e
  dwords[1] = support | UInt32(common) << 8 | UInt32(powerScale) << 16
    | UInt32(powerValue) << 19
  dwords[2] = control1
  dwords[3] = control2
  return PciL1SubstateConfigurationFacts(
    capability: PciL1SubstateCapabilityFacts(offset: offset, dwords: dwords)!)
}

private func upstreamL1Facts(
  support: UInt32 = 0x1f, control1: UInt32 = 0, control2: UInt32 = 0
) -> PciL1SubstateConfigurationFacts {
  l1Facts(
    offset: 0x100, support: support, common: 20, powerScale: 1, powerValue: 10,
    control1: control1, control2: control2)
}

private func downstreamL1Facts(
  support: UInt32 = 0x1f, control1: UInt32 = 0, control2: UInt32 = 0
) -> PciL1SubstateConfigurationFacts {
  l1Facts(
    offset: 0x180, support: support, common: 35, powerScale: 2, powerValue: 1,
    control1: control1, control2: control2)
}

private var linkTiming: (control1: UInt32, control2: UInt32) {
  // max(Common_Mode) = 35 µs; both T_POWER_ON encodings denote 100 µs and
  // the downstream encoding wins ties. The 141 µs L0→L1.2→L0 budget rounds
  // upward to 138 × 1024 ns.
  (35 << 8 | 138 << 16 | 2 << 29, 2 | 1 << 3)
}

private func makeProgrammer(
  _ machine: L1SubstateLinkMachine,
  enableMask: UInt8 = 0x0f,
  upstreamFacts: PciL1SubstateConfigurationFacts = upstreamL1Facts(),
  downstreamFacts: PciL1SubstateConfigurationFacts = downstreamL1Facts()
) -> PciL1SubstateLinkProgrammer<L1SubstateAccess> {
  let timing = linkTiming
  let program = PciL1SubstateRegisterProgram(
    enableMask: enableMask,
    control1Timing: enableMask & 0x5 != 0 ? timing.control1 : 0,
    control2: enableMask & 0x5 != 0 ? timing.control2 : 0)!
  return PciL1SubstateLinkProgrammer(
    access: L1SubstateAccess(machine: machine),
    upstreamFacts: upstreamFacts,
    downstreamFacts: downstreamFacts,
    program: program)!
}

final class PciL1SubstateProgrammingTests: XCTestCase {
  func testEnableFencesProgramsAndEnablesInArchitectedLinkOrder() {
    let machine = L1SubstateLinkMachine()
    machine.setControl1(port: .downstream, capabilityOffset: 0x180, value: 0x0f)
    machine.setControl1(port: .upstream, capabilityOffset: 0x100, value: 0x0f)
    machine.setControl2(port: .downstream, capabilityOffset: 0x180, value: 0x11)
    machine.setControl2(port: .upstream, capabilityOffset: 0x100, value: 0x11)
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.enable(), .complete)
    XCTAssertFalse(programmer.inProgress)

    let timing = linkTiming
    let downstreamTiming = timing.control1 & 0xe3ff_0000
    XCTAssertEqual(
      machine.writes,
      [
        .init(port: .downstream, offset: 0x188, value: 0),
        .init(port: .upstream, offset: 0x108, value: 0),
        .init(port: .upstream, offset: 0x10c, value: timing.control2),
        .init(port: .downstream, offset: 0x18c, value: timing.control2),
        .init(port: .upstream, offset: 0x108, value: timing.control1),
        .init(port: .downstream, offset: 0x188, value: downstreamTiming),
        .init(port: .upstream, offset: 0x108, value: timing.control1 | 0x0f),
        .init(port: .downstream, offset: 0x188, value: downstreamTiming | 0x0f),
      ])
    XCTAssertEqual(machine.upstream[0x108], timing.control1 | 0x0f)
    XCTAssertEqual(machine.downstream[0x188], downstreamTiming | 0x0f)
    XCTAssertEqual(machine.upstream[0x10c], timing.control2)
    XCTAssertEqual(machine.downstream[0x18c], timing.control2)
  }

  func testL11OnlyEnableSkipsTimingButKeepsChildParentOrdering() {
    let machine = L1SubstateLinkMachine()
    machine.setControl1(port: .downstream, capabilityOffset: 0x180, value: 0x0f)
    machine.setControl1(port: .upstream, capabilityOffset: 0x100, value: 0x0f)
    // PCI-PM and ASPM L1.1 are bits 1 and 3; neither L1.2 bit is selected.
    var programmer = makeProgrammer(machine, enableMask: 0x0a)

    XCTAssertEqual(programmer.enable(), .complete)
    XCTAssertEqual(
      machine.writes,
      [
        .init(port: .downstream, offset: 0x188, value: 0),
        .init(port: .upstream, offset: 0x108, value: 0),
        .init(port: .upstream, offset: 0x108, value: 0x0a),
        .init(port: .downstream, offset: 0x188, value: 0x0a),
      ])
    XCTAssertNil(machine.upstream[0x10c])
    XCTAssertNil(machine.downstream[0x18c])
  }

  func testDisableClearsDownstreamBeforeUpstreamAndLeavesTimingInert() {
    let machine = L1SubstateLinkMachine()
    let timing = linkTiming
    let downstreamTiming = timing.control1 & 0xe3ff_0000
    machine.setControl1(
      port: .downstream, capabilityOffset: 0x180, value: downstreamTiming | 0x0f)
    machine.setControl1(
      port: .upstream, capabilityOffset: 0x100, value: timing.control1 | 0x0f)
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.disable(), .complete)
    XCTAssertEqual(
      machine.writes,
      [
        .init(port: .downstream, offset: 0x188, value: downstreamTiming),
        .init(port: .upstream, offset: 0x108, value: timing.control1),
      ])
    XCTAssertEqual(programmer.disable(), .complete)
    XCTAssertEqual(machine.writes.count, 2)
  }

  func testConstructorRejectsUnsupportedOrMalformedPrograms() {
    let machine = L1SubstateLinkMachine()
    let timing = linkTiming

    XCTAssertNil(PciL1SubstateRegisterProgram(enableMask: 0))
    XCTAssertNil(PciL1SubstateRegisterProgram(enableMask: 0x10))
    XCTAssertNil(PciL1SubstateRegisterProgram(
      enableMask: 0x1, control1Timing: timing.control1 | 1, control2: timing.control2))
    XCTAssertNil(PciL1SubstateRegisterProgram(
      enableMask: 0x1, control1Timing: timing.control1, control2: 3))
    XCTAssertNotNil(PciL1SubstateRegisterProgram(enableMask: 0x2))
    XCTAssertNil(PciL1SubstateRegisterProgram(
      enableMask: 0x2, control1Timing: timing.control1, control2: timing.control2))

    let unsupportedDownstream = downstreamL1Facts(support: 0x17)
    let unsupportedProgrammer = PciL1SubstateLinkProgrammer(
      access: L1SubstateAccess(machine: machine),
      upstreamFacts: upstreamL1Facts(), downstreamFacts: unsupportedDownstream,
      program: PciL1SubstateRegisterProgram(
        enableMask: 0x8, control1Timing: 0, control2: 0)!)
    switch unsupportedProgrammer {
    case .some: XCTFail("unsupported one-sided L1.1 feature admitted")
    case .none: break
    }
  }

  func testFailedTransactionRetriesSamePhaseAndOppositeOperationIsBusy() {
    let machine = L1SubstateLinkMachine()
    machine.setControl1(port: .downstream, capabilityOffset: 0x180, value: 0x0f)
    machine.failNextWrite = true
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.enable(), .fault)
    XCTAssertTrue(programmer.inProgress)
    XCTAssertEqual(programmer.disable(), .busy)
    XCTAssertEqual(machine.downstream[0x188], 0x0f)

    XCTAssertEqual(programmer.enable(), .complete)
    XCTAssertFalse(programmer.inProgress)
    XCTAssertEqual(machine.downstream[0x188]! & 0x0f, 0x0f)
    XCTAssertEqual(machine.writes.first, .init(port: .downstream, offset: 0x188, value: 0))
  }

  func testMalformedLiveControlEvidenceFailsClosedBeforeMutation() {
    let machine = L1SubstateLinkMachine()
    // Control 1 bit 4 is reserved. It is not a benign bit to mask off.
    machine.setControl1(port: .downstream, capabilityOffset: 0x180, value: 0x10)
    var programmer = makeProgrammer(machine)

    XCTAssertEqual(programmer.enable(), .fault)
    XCTAssertTrue(machine.writes.isEmpty)
    XCTAssertEqual(machine.downstream[0x188], 0x10)

    machine.dropReads = true
    var disabled = makeProgrammer(machine)
    XCTAssertEqual(disabled.disable(), .fault)
    XCTAssertTrue(machine.writes.isEmpty)
  }
}

final class PciL1SubstateLinkTransitionTests: XCTestCase {
  private func makeTransition(
    _ machine: L1SubstateLinkMachine,
    selection: PciL1SubstateFeatureSelection,
    downstreamLtrPath: Bool = true
  ) -> PciL1SubstateLinkTransition<L1SubstateAccess> {
    PciL1SubstateLinkTransition(
      access: L1SubstateAccess(machine: machine),
      upstreamFacts: upstreamL1Facts(), downstreamFacts: downstreamL1Facts(),
      downstreamLtrPath: downstreamLtrPath,
      selection: selection)!
  }

  private func transitionConstructs(
    _ machine: L1SubstateLinkMachine,
    selection: PciL1SubstateFeatureSelection,
    downstreamLtrPath: Bool = true,
    downstreamFacts: PciL1SubstateConfigurationFacts = downstreamL1Facts()
  ) -> Bool {
    let transition = PciL1SubstateLinkTransition(
      access: L1SubstateAccess(machine: machine),
      upstreamFacts: upstreamL1Facts(), downstreamFacts: downstreamFacts,
      downstreamLtrPath: downstreamLtrPath,
      selection: selection)
    switch transition {
    case .none: return false
    case .some: return true
    }
  }

  func testAdapterUsesProductionIntersectionAndTimingCalculation() {
    let machine = L1SubstateLinkMachine()
    machine.setControl1(port: .downstream, capabilityOffset: 0x180, value: 0x04)
    machine.setControl1(port: .upstream, capabilityOffset: 0x100, value: 0x04)
    let selection = PciL1SubstateFeatureSelection(aspmL12: true)!
    var transition = makeTransition(machine, selection: selection)

    XCTAssertEqual(transition.support.timing?.control1, linkTiming.control1)
    XCTAssertEqual(transition.support.timing?.control2, linkTiming.control2)
    XCTAssertEqual(transition.enable(), .complete)

    let timing = linkTiming
    let downstreamTiming = timing.control1 & 0xe3ff_0000
    XCTAssertEqual(machine.upstream[0x108], timing.control1 | 0x04)
    XCTAssertEqual(machine.downstream[0x188], downstreamTiming | 0x04)
  }

  func testAdapterRejectsSelectionOutsideSupportOrLtrEvidence() {
    let machine = L1SubstateLinkMachine()
    let aspmL12 = PciL1SubstateFeatureSelection(aspmL12: true)!
    XCTAssertFalse(transitionConstructs(
      machine, selection: aspmL12, downstreamLtrPath: false))

    let pciPmL11OnlyUpstream = PciL1SubstateFeatureSelection(pciPmL11: true)!
    XCTAssertTrue(transitionConstructs(machine, selection: pciPmL11OnlyUpstream))

    XCTAssertFalse(transitionConstructs(
      machine,
      selection: PciL1SubstateFeatureSelection(aspmL11: true)!,
      downstreamFacts: downstreamL1Facts(support: 0x17)))
  }

  func testAdapterL11OnlyTransitionDoesNotInventL12Timing() {
    let machine = L1SubstateLinkMachine()
    let selection = PciL1SubstateFeatureSelection(pciPmL11: true, aspmL11: true)!
    var transition = makeTransition(machine, selection: selection)

    XCTAssertEqual(transition.enable(), .complete)
    XCTAssertNil(machine.upstream[0x10c])
    XCTAssertNil(machine.downstream[0x18c])
    XCTAssertEqual(machine.upstream[0x108], 0x0a)
    XCTAssertEqual(machine.downstream[0x188], 0x0a)
  }
}
