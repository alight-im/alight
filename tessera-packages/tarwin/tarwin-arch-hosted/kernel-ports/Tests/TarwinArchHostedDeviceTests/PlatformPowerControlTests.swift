import Foundation
import TarwinArchHostedMachine
import TarwinDevice
import XCTest

@testable import TarwinArchHostedDevice

private final class PlatformPowerLatch: HostedDeviceRegisters, @unchecked Sendable {
  private let lock = NSLock()
  private var words: [UInt64: UInt64] = [:]
  private var lossesTaken: [HostedPowerLoss] = []

  func load(offset: UInt64, width: Int) -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return words[offset] ?? 0
  }

  func store(offset: UInt64, width: Int, value: UInt64) {
    lock.lock()
    words[offset] = value
    lock.unlock()
  }

  func lose(_ loss: HostedPowerLoss) {
    lock.lock()
    words.removeAll()
    lossesTaken.append(loss)
    lock.unlock()
  }

  var losses: [HostedPowerLoss] {
    lock.lock()
    defer { lock.unlock() }
    return lossesTaken
  }
}

/// tarwin-device's power and reset controllers over a hosted platform
/// power domain. The adapter is not scripted: the controllers make the
/// domain operations, and the hosted register model decides when the
/// domain rises, what the device loses and whether it answers.
final class HostedPlatformPowerControlTests: XCTestCase {
  private func poweredDevice(
    machine: HostedMachine, riseTicks: UInt64 = 1_000
  ) throws -> (
    power: HostedPowerController, latch: PlatformPowerLatch, gate: HostedGatedDevice,
    control: HostedPlatformDeviceControl
  ) {
    let power = try XCTUnwrap(
      HostedPowerController(
        machine: machine,
        domains: [HostedPowerDomainDescription(riseTicks: riseTicks, onAtBoot: true)]))
    let latch = PlatformPowerLatch()
    let gate = try XCTUnwrap(
      power.gate(latch, domain: 0, onStateLost: { latch.lose($0) }))
    let control = try XCTUnwrap(HostedPlatformDeviceControl(power: power, domain: 0))
    return (power, latch, gate, control)
  }

  func testPowerTransitionsRunTarwinDevicesSequenceOnTheHostedDomain() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let (power, latch, gate, initialControl) = try poweredDevice(machine: machine)
    var control = initialControl
    var controller = try XCTUnwrap(
      DevicePowerController(
        supported: DevicePowerState.d0.bit | DevicePowerState.d3cold.bit))

    gate.store(offset: 8, width: 4, value: 0x1234)
    XCTAssertEqual(gate.load(offset: 8, width: 4), 0x1234)

    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &control), .complete)
    XCTAssertEqual(controller.current, .d3cold)
    XCTAssertFalse(power.isRequested(0))
    XCTAssertEqual(latch.losses, [.power])
    XCTAssertEqual(gate.load(offset: 8, width: 4), 0xffff_ffff)
    XCTAssertEqual(gate.unansweredAccessCount, 1)

    // The domain's rise is real hardware time. Every uncertain retry is
    // tarwin-device repeating only the domain step; no bus write is needed
    // for a platform device with no power substate.
    XCTAssertEqual(controller.transition(to: .d0, hardware: &control), .uncertain)
    XCTAssertEqual(controller.pendingTarget, .d0)
    XCTAssertTrue(power.isRequested(0))
    XCTAssertFalse(power.isUp(0))
    machine.advanceCounter(by: 999)
    XCTAssertEqual(controller.transition(to: .d0, hardware: &control), .uncertain)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(controller.transition(to: .d0, hardware: &control), .uncertain)
    machine.advanceCounter(by: 1)
    XCTAssertEqual(controller.transition(to: .d0, hardware: &control), .complete)
    XCTAssertEqual(controller.current, .d0)
    XCTAssertTrue(power.isUp(0))

    // What was stored before the power loss did not return; new state can
    // now be written through the same device window.
    XCTAssertEqual(gate.load(offset: 8, width: 4), 0)
    gate.store(offset: 8, width: 4, value: 0x5678)
    XCTAssertEqual(gate.load(offset: 8, width: 4), 0x5678)
    XCTAssertEqual(latch.losses, [.power])
  }

  func testABusPowerSubstateThePlatformDeviceDoesNotHaveIsUnsupported() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let (_, _, _, initialControl) = try poweredDevice(machine: machine)
    var control = initialControl
    var controller = try XCTUnwrap(
      DevicePowerController(
        supported: DevicePowerState.d0.bit | DevicePowerState.d3hot.bit))
    XCTAssertEqual(controller.transition(to: .d3hot, hardware: &control), .unsupported)
    XCTAssertNil(controller.pendingTarget)
    XCTAssertEqual(controller.current, .d0)
  }

  func testPlatformResetRunsTarwinDevicesControllerOnTheHostedLine() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let (power, latch, gate, initialControl) = try poweredDevice(machine: machine)
    var control = initialControl
    var reset = DeviceResetController()

    gate.store(offset: 8, width: 4, value: 42)
    XCTAssertEqual(gate.load(offset: 8, width: 4), 42)
    XCTAssertEqual(reset.reset(.platform, hardware: &control), .complete)
    XCTAssertEqual(latch.losses, [.reset])
    XCTAssertEqual(power.resetCount(0), 1)
    XCTAssertEqual(gate.load(offset: 8, width: 4), 0)

    // The adapter never substitutes another reset kind.
    XCTAssertEqual(reset.reset(.function, hardware: &control), .unsupported)
    XCTAssertEqual(reset.reset(.bus, hardware: &control), .unsupported)
    XCTAssertEqual(power.resetCount(0), 1)
  }

  private func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Nanoseconds for repeated domain off/on/read cycles of the last domain
  /// of a controller that already has `domains` independent domains.
  private func controlCost(domains: Int, operations: Int) throws -> UInt64 {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 1)))
    let descriptions = (0..<domains).map { _ in HostedPowerDomainDescription() }
    let power = try XCTUnwrap(HostedPowerController(machine: machine, domains: descriptions))
    var control = try XCTUnwrap(
      HostedPlatformDeviceControl(power: power, domain: domains - 1))
    var successes = 0
    let elapsed = best(5) {
      for _ in 0..<operations {
        if control.configurePowerDomain(for: .d3cold) == .complete,
          control.configurePowerDomain(for: .d0) == .complete,
          control.readBusPower() == .state(.d0)
        {
          successes += 1
        }
      }
    }
    XCTAssertEqual(successes, operations * 5)
    return elapsed
  }

  /// Domain control is indexed register access, never a scan of unrelated
  /// domains.
  func testBenchmarkDomainControlDoesNotGrowWithDomainCount() throws {
    let operations = 200
    _ = try controlCost(domains: 2, operations: operations)
    let small = try controlCost(domains: 2, operations: operations)
    let large = try controlCost(domains: 4_096, operations: operations)
    print(
      "platform power control, \(operations) cycles:",
      "\(small) ns with 2 domains, \(large) ns with 4096")
    XCTAssertLessThan(large, small * 4 + 1_000_000)
  }
}
