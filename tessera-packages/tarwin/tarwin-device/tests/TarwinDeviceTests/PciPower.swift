import Foundation
import TarwinDevice
import XCTest

/// A PCI function's power-management configuration space. A state write is
/// accepted at once, the old state remains visible for the mandatory transition
/// time, and a D3hot-to-D0 transition with No_Soft_Reset clear can make
/// configuration access retry while the function reinitializes.
private final class PowerMachine {
  var clock: UInt64 = 1_000
  var function = [UInt32](repeating: 0, count: 64)
  var powered = true
  var pendingState: UInt8?
  var visibleAt: UInt64 = 0
  var deafUntil: UInt64 = 0
  var configurationOutage: UInt64 = 0
  var refuseWrites = false

  var writes: [(offset: UInt32, value: UInt16)] = []
  var controlReads = 0
  var earlyControlAccess = false
  var domainEvents: [Bool] = []
  var domainReads = 0

  init(d1: Bool = true, d2: Bool = true, noSoftReset: Bool = false) {
    function[0] = 0x1040_1af4
    function[1] = 0x0010_0000
    var pmc: UInt32 = 3
    if d1 { pmc |= 0x0200 }
    if d2 { pmc |= 0x0400 }
    pmc |= 0x7000  // PME from D1, D2 and D3hot.
    function[0x34 / 4] = 0x40
    function[0x40 / 4] = 0x0000_0001 | pmc << 16
    if noSoftReset { function[0x44 / 4] = 0x0008 }
  }

  private func delay(from source: UInt8, to target: UInt8) -> UInt64 {
    if source == target { return 0 }
    if source == 3 || target == 3 { return 10_000_000 }
    if source == 2 || target == 2 { return 200_000 }
    return 0
  }

  private func commitIfVisible() {
    guard let pendingState, clock >= visibleAt else { return }
    let old = UInt16(truncatingIfNeeded: function[0x44 / 4])
    function[0x44 / 4] = UInt32(old & ~3 | UInt16(pendingState))
    self.pendingState = nil
  }

  func read32(_ offset: UInt32) -> UInt32? {
    precondition(offset & 3 == 0 && offset < 256)
    guard powered else { return nil }
    if clock < visibleAt {
      if offset == 0x44 {
        controlReads += 1
        earlyControlAccess = true
        return function[Int(offset) / 4]
      }
      return nil
    }
    commitIfVisible()
    guard clock >= deafUntil else { return nil }
    if offset == 0x44 { controlReads += 1 }
    return function[Int(offset) / 4]
  }

  func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    precondition(offset & 1 == 0 && offset < 256)
    guard powered, !refuseWrites else { return false }
    writes.append((offset, value))
    let shift = (offset & 3) * 8
    let mask: UInt32 = 0xffff << shift
    let index = Int(offset) / 4
    let old = function[index]
    var next = old & ~mask | UInt32(value) << shift & mask
    if offset == 0x44 {
      let source = UInt8(truncatingIfNeeded: old & 3)
      let target = UInt8(truncatingIfNeeded: value & 3)
      if source != target {
        let interval = delay(from: source, to: target)
        pendingState = target
        visibleAt = clock + interval
        next = old & ~mask | (UInt32(value) & ~3 | UInt32(source)) << shift & mask
        if source == 3 && target == 0 && value & 0x0008 == 0 {
          deafUntil = visibleAt + configurationOutage
        }
      } else {
        commitIfVisible()
        next = old & ~mask | UInt32(value) << shift & mask
      }
    }
    function[index] = next
    return true
  }
}

private struct PowerBus: PciPowerBus {
  let machine: PowerMachine
  func now() -> UInt64 { machine.clock }
  mutating func read32(_ offset: UInt32) -> UInt32? { machine.read32(offset) }
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool {
    machine.write16(offset, value)
  }
}

private struct PowerDomain: PciPowerDomain {
  let machine: PowerMachine
  let separatesD3cold: Bool
  mutating func setPowered(_ powered: Bool) -> DeviceControlCompletion {
    machine.domainEvents.append(powered)
    machine.powered = powered
    return .complete
  }
  mutating func readPower() -> PciPowerDomainRead {
    machine.domainReads += 1
    return machine.powered ? .powered : .unpowered
  }
}

private func makePower(
  _ machine: PowerMachine, separatesD3cold: Bool = true
) -> PciFunctionPower<PowerBus, PowerDomain> {
  let facts = PciPowerFacts.discover { machine.read32($0) }!
  return PciFunctionPower(
    bus: PowerBus(machine: machine),
    domain: PowerDomain(machine: machine, separatesD3cold: separatesD3cold), facts: facts)
}

final class PciPowerTests: XCTestCase {
  private func finishWrite(
    _ power: inout PciFunctionPower<PowerBus, PowerDomain>, _ target: DevicePowerState,
    _ machine: PowerMachine, first: DeviceControlCompletion, step: UInt64 = 100_000,
    limit: Int = 2_000_000
  ) -> DeviceControlCompletion {
    var result = first
    var polls = 0
    while result == .uncertain, polls < limit {
      machine.clock += step
      result = power.writeBusPower(target)
      polls += 1
    }
    return result
  }

  func testDiscoveryReadsSupportAndWakeEvidenceAndRejectsUnknownEvidence() {
    let machine = PowerMachine()
    let facts = PciPowerFacts.discover { machine.read32($0) }!
    XCTAssertEqual(facts.capability, 0x40)
    XCTAssertEqual(facts.version, 3)
    XCTAssertEqual(
      facts.busSupported,
      DevicePowerState.d0.bit | DevicePowerState.d1.bit | DevicePowerState.d2.bit
        | DevicePowerState.d3hot.bit)
    XCTAssertEqual(facts.pmeSupport & DevicePowerState.d1.bit, DevicePowerState.d1.bit)
    XCTAssertEqual(facts.pmeSupport & DevicePowerState.d2.bit, DevicePowerState.d2.bit)
    XCTAssertEqual(facts.pmeSupport & DevicePowerState.d3hot.bit, DevicePowerState.d3hot.bit)
    XCTAssertEqual(facts.supportedMask(domainSeparatesD3cold: true) & DevicePowerState.d3cold.bit,
      DevicePowerState.d3cold.bit)
    XCTAssertEqual(facts.supportedMask(domainSeparatesD3cold: false) & DevicePowerState.d3cold.bit, 0)

    machine.function[0x40 / 4] = 0x0000_4001
    XCTAssertNil(PciPowerFacts.discover { machine.read32($0) })

    machine.function[0x40 / 4] = 0x0004_0001
    XCTAssertNil(PciPowerFacts.discover { machine.read32($0) })

    machine.function[1] &= ~0x0010_0000
    let plain = PciPowerFacts.discover { machine.read32($0) }!
    XCTAssertEqual(plain.capability, 0)
    XCTAssertEqual(plain.supportedMask(domainSeparatesD3cold: true), DevicePowerState.d0.bit)
  }

  func testEnteringD3hotWaitsForTheMandatoryTransitionBeforeCompletion() {
    let machine = PowerMachine()
    var power = makePower(machine)
    let first = power.writeBusPower(.d3hot)
    XCTAssertEqual(first, .uncertain)
    XCTAssertEqual(machine.writes.count, 1)
    XCTAssertEqual(machine.writes[0].offset, 0x44)
    XCTAssertEqual(machine.writes[0].value & 3, 3)

    machine.clock += 9_999_999
    XCTAssertEqual(power.writeBusPower(.d3hot), .uncertain)
    XCTAssertEqual(machine.writes.count, 1)
    machine.clock += 1
    XCTAssertEqual(power.writeBusPower(.d3hot), .complete)
    XCTAssertEqual(machine.writes.count, 1)
    XCTAssertFalse(machine.earlyControlAccess)
    XCTAssertEqual(power.readBusPower(), .state(.d3hot))
  }

  func testD3coldIsBusD3hotThenMainPowerOffAndD0IsTheReverse() {
    let machine = PowerMachine()
    var power = makePower(machine)
    let facts = PciPowerFacts.discover { machine.read32($0) }!
    var controller = DevicePowerController(
      supported: facts.supportedMask(domainSeparatesD3cold: true), initial: .d0)!

    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &power), .uncertain)
    XCTAssertEqual(machine.domainEvents, [])
    XCTAssertEqual(
      finishWrite(&power, .d3cold, machine, first: .uncertain, step: 1_000_000), .complete)
    XCTAssertEqual(machine.domainEvents, [])
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &power), .complete)
    XCTAssertEqual(machine.domainEvents, [false])
    XCTAssertEqual(controller.current, .d3cold)
    XCTAssertEqual(power.readBusPower(), .state(.d3cold))

    machine.domainEvents.removeAll()
    machine.writes.removeAll()
    XCTAssertEqual(controller.transition(to: .d0, hardware: &power), .uncertain)
    XCTAssertEqual(machine.domainEvents, [true])
    XCTAssertEqual(machine.writes.count, 1)
    XCTAssertEqual(machine.writes[0].value & 3, 0)
    XCTAssertEqual(
      finishWrite(&power, .d0, machine, first: .uncertain, step: 1_000_000), .complete)
    XCTAssertEqual(controller.transition(to: .d0, hardware: &power), .complete)
    XCTAssertEqual(controller.current, .d0)
  }

  func testAShallowNonzeroTransitionPassesThroughD0RatherThanViolatingTheBusRule() {
    let machine = PowerMachine()
    machine.function[0x44 / 4] = 3
    var power = makePower(machine)

    XCTAssertEqual(power.writeBusPower(.d1), .uncertain)
    XCTAssertEqual(machine.writes.count, 1)
    XCTAssertEqual(machine.writes[0].value & 3, 0)

    machine.clock += 10_000_000
    XCTAssertEqual(power.writeBusPower(.d1), .complete)
    XCTAssertEqual(machine.writes.count, 2)
    XCTAssertEqual(machine.writes[1].value & 3, 1)
    XCTAssertEqual(power.readBusPower(), .state(.d1))
  }

  func testD3hotToD0WaitsForConfigurationReadinessWhenSoftResetIsPossible() {
    let machine = PowerMachine()
    machine.function[0x44 / 4] = 3
    machine.configurationOutage = 500_000_000
    var power = makePower(machine)

    XCTAssertEqual(power.writeBusPower(.d0), .uncertain)
    machine.clock += 10_000_000
    XCTAssertEqual(power.writeBusPower(.d0), .uncertain)
    machine.clock += 499_999_999
    XCTAssertEqual(power.writeBusPower(.d0), .uncertain)
    machine.clock += 1
    XCTAssertEqual(power.writeBusPower(.d0), .complete)
    XCTAssertEqual(power.readBusPower(), .state(.d0))

    let gone = PowerMachine()
    gone.function[0x44 / 4] = 3
    gone.configurationOutage = 60_000_000_000
    var second = makePower(gone)
    XCTAssertEqual(
      finishWrite(&second, .d0, gone, first: second.writeBusPower(.d0), step: 100_000_000),
      .fault)
  }

  func testPowerStateWritesPreserveWakeAndDataControlWithoutClearingPmeStatus() {
    let machine = PowerMachine()
    machine.function[0x44 / 4] = 0xa700
    var power = makePower(machine)
    XCTAssertEqual(power.writeBusPower(.d2), .uncertain)
    XCTAssertEqual(machine.writes.count, 1)
    let written = machine.writes[0].value
    XCTAssertEqual(written & 0x8000, 0)
    XCTAssertEqual(written & 0x2700, 0x2700)
    XCTAssertEqual(written & 3, 2)
  }

  func testAFunctionWithoutPowerManagementHasOnlyD0() {
    let machine = PowerMachine()
    machine.function[1] &= ~0x0010_0000
    var power = makePower(machine)
    XCTAssertEqual(power.writeBusPower(.d0), .complete)
    XCTAssertEqual(power.writeBusPower(.d3hot), .unsupported)
    XCTAssertEqual(power.writeBusPower(.d3cold), .unsupported)
    XCTAssertEqual(power.readBusPower(), .state(.d0))
    XCTAssertEqual(machine.writes.count, 0)
  }

  func testRefusedConfigurationAccessIsAFaultNotARepeatedWrite() {
    let machine = PowerMachine()
    machine.refuseWrites = true
    var power = makePower(machine)
    XCTAssertEqual(power.writeBusPower(.d3hot), .fault)
    XCTAssertEqual(machine.writes.count, 0)
  }

  /// While the mandatory delay is running, polling costs one clock read and
  /// does not touch configuration space again. The evidence compares a few
  /// coarse polls with a hundred thousand fine polls over the same wait.
  func testBenchmarkAnIdlePowerPollStaysConstantCost() {
    func run(step: UInt64) -> (writes: Int, reads: Int, nanoseconds: Double) {
      var best = Double.infinity
      var writes = 0
      var reads = 0
      for _ in 0..<5 {
        let machine = PowerMachine()
        var power = makePower(machine)
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        let started = UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
        let result = finishWrite(
          &power, .d3hot, machine, first: power.writeBusPower(.d3hot), step: step)
        clock_gettime(CLOCK_MONOTONIC, &ts)
        let ended = UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
        XCTAssertEqual(result, .complete)
        writes = machine.writes.count
        reads = machine.controlReads
        best = min(best, Double(ended - started))
      }
      return (writes, reads, best)
    }
    let coarse = run(step: 10_000_000)
    let fine = run(step: 100)
    XCTAssertEqual(coarse.writes, fine.writes)
    XCTAssertEqual(coarse.reads, fine.reads)
    let polls = 100_000_000.0 / 100
    print(
      "pci power: \(coarse.writes) writes, \(coarse.reads) control reads;"
        + " \(fine.nanoseconds / polls) ns per idle poll")
    XCTAssertLessThan(fine.nanoseconds / polls, 1_000)
  }
}
