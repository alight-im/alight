import XCTest

@testable import PCA9555GPIO
import GPIOBus
import PCA9555Simulation
import TarwinDeviceKit

/// A test environment: records notifications, and can be told to fail
/// them so the bus drops the line's interrupt.
private final class TestEnvironment: PCA9555Environment, @unchecked Sendable {
  var notifications: [(port: UInt64, key: UInt64)] = []
  var failNotify = false

  func interrupt(_ slot: DeviceSlotHandle) -> Result<(controller: NodeHandle, line: Int)?, DriverError> {
    .success(nil)
  }
  func notify(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    if failNotify { return .failure(.deviceRemoved) }
    notifications.append((port, key))
    return .success(())
  }
  func reset() {
    notifications.removeAll()
    failNotify = false
  }
}

/// The `GPIO` family surface: lifecycle phases, notification delivery and
/// the interrupt backend contract.
final class BusTests: XCTestCase {
  private func make() throws -> (PCA9555Bus, SimulatedPCA9555, TestEnvironment) {
    let chip = SimulatedPCA9555()
    let environment = TestEnvironment()
    let lines = try PCA9555Lines(device: chip, interrupts: true)
    return (PCA9555Bus(lines: lines, environment: environment), chip, environment)
  }

  func testLineCount() throws {
    let (bus, _, _) = try make()
    XCTAssertEqual(bus.lineCount, 16)
  }

  func testNotificationReachesEnvironment() throws {
    let (bus, chip, environment) = try make()
    // A PCA9555 input's own pull-up already reads high; the rising edge
    // the claim is for starts from a board-driven low.
    chip.driveBoard(line: 2, high: false)
    guard case .success = bus.service() else { return XCTFail("baseline sample failed") }
    guard case .success(let backend) = bus.interrupt(line: 2, trigger: .risingEdge) else {
      return XCTFail("claim refused")
    }
    guard case .success = backend.bind(port: 42, key: 43) else { return XCTFail("bind refused") }
    chip.driveBoard(line: 2, high: true)
    guard case .success = bus.service() else { return XCTFail("service failed") }
    XCTAssertEqual(environment.notifications.map(\.port), [42])
    XCTAssertEqual(environment.notifications.map(\.key), [43])
  }

  func testFailedNotifyReleasesTheLine() throws {
    let (bus, chip, environment) = try make()
    chip.driveBoard(line: 2, high: false)
    guard case .success = bus.service() else { return XCTFail("baseline sample failed") }
    guard case .success(let backend) = bus.interrupt(line: 2, trigger: .risingEdge) else {
      return XCTFail("claim refused")
    }
    _ = backend.bind(port: 42, key: 43)
    environment.failNotify = true
    chip.driveBoard(line: 2, high: true)
    _ = bus.service()
    // The line was released rather than left to storm: a fresh interrupt
    // request must succeed for a new owner.
    guard case .success = bus.interrupt(line: 2, trigger: .risingEdge) else {
      return XCTFail("line was not released")
    }
  }

  func testCompleteThroughBackend() throws {
    let (bus, chip, environment) = try make()
    chip.driveBoard(line: 5, high: true)
    guard case .success(let backend) = bus.interrupt(line: 5, trigger: .levelHigh) else {
      return XCTFail("claim refused")
    }
    _ = backend.bind(port: 1, key: 1)
    _ = bus.service()
    XCTAssertEqual(environment.notifications.count, 1)
    guard case .success = backend.complete() else { return XCTFail("complete refused") }
    // Level still held: one more notification.
    XCTAssertEqual(environment.notifications.count, 2)
  }

  func testSuspendedRefusesOperations() throws {
    let (bus, chip, _) = try make()
    guard case .success = bus.move(to: .suspended, from: [.running]) else {
      return XCTFail("suspend refused")
    }
    switch bus.read(line: 0) {
    case .failure(.invalidRequest): break
    case let other: XCTFail("read while suspended: \(other)")
    }
    // INT during the sleep is not served; the resume sample catches up.
    chip.driveBoard(line: 0, high: true)
    switch bus.service() {
    case .failure(.invalidRequest): break
    case let other: XCTFail("service while suspended: \(other)")
    }
    guard case .success = bus.resume() else { return XCTFail("resume refused") }
    switch bus.read(line: 0) {
    case .success(let level): XCTAssertTrue(level)
    case .failure(let error): XCTFail("\(error)")
    }
  }

  func testRemovedIsTerminal() throws {
    let (bus, chip, _) = try make()
    chip.remove()
    switch bus.read(line: 0) {
    case .failure(.deviceRemoved): break
    case let other: XCTFail("read of removed chip: \(other)")
    }
    // Everything stays removed.
    switch bus.configure(line: 0, .input) {
    case .failure(.deviceRemoved): break
    case let other: XCTFail("configure of removed chip: \(other)")
    }
  }

  func testStoppedRefuses() throws {
    let (bus, _, _) = try make()
    guard case .success = bus.move(to: .stopped, from: [.running]) else {
      return XCTFail("stop refused")
    }
    switch bus.write(line: 0, high: true) {
    case .failure(.deviceRemoved): break
    case let other: XCTFail("write while stopped: \(other)")
    }
  }

  func testModerationUnsupported() throws {
    let (bus, _, _) = try make()
    guard case .success(let backend) = bus.interrupt(line: 2, trigger: .risingEdge) else {
      return XCTFail("claim refused")
    }
    switch backend.setModeration(.disabled) {
    case .success: break
    case .failure(let error): XCTFail("\(error)")
    }
    switch backend.setModeration(.coalesce(intervalNanoseconds: 1_000, maximumBurst: 2)) {
    case .failure(.unsupported): break
    case let other: XCTFail("moderation: \(other)")
    }
  }
}
