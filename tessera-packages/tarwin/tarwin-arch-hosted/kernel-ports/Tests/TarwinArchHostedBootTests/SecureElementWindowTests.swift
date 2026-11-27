import TarwinArchHostedMachine
import TarwinBoot
import XCTest

@testable import TarwinArchHostedBoot

/// Tarwin-boot's secure-element driver running against the hosted DICE part:
/// commands travel the real mailbox registers, wait out the part's command
/// time and change its measurement chain, counters and sealed slots.
final class HostedSecureElementWindowTests: XCTestCase {
  private func platform(
    counterCount: Int = 2, slotCount: Int = 2
  ) throws -> (HostedResetDomain, HostedSecureElement, HostedMachine) {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let configuration = HostedSecureElementConfiguration(
      firmwareMeasurement: [UInt8](repeating: 0x5a, count: 32),
      counterCount: counterCount, slotCount: slotCount,
      operationMicroseconds: 1, writeMicroseconds: 2)
    let element = try XCTUnwrap(domain.installSecureElement(configuration))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 1_000), resetDomain: domain))
    return (domain, element, machine)
  }

  func testTarwinBootsDriverDerivesMeasuresAndUsesCountersOnTheHostedPart() throws {
    let (_, _, machine) = try platform()
    var scratch = [UInt8](repeating: 0, count: 1024)
    try scratch.withUnsafeMutableBytes { bytes in
      let window = try XCTUnwrap(HostedSecureElementMailbox(machine: machine))
      var driver = try XCTUnwrap(
        SecureElementMailbox(registers: window, scratch: bytes, pollLimit: 16))

      let description = try XCTUnwrap(driver.describe())
      XCTAssertEqual(description.counters, 2)
      XCTAssertEqual(description.slots, 2)
      XCTAssertEqual(Int(description.bufferBytes), window.bufferBytes)

      let initial = try XCTUnwrap(driver.state())
      var measurement = [UInt8](repeating: 0, count: 24)
      for index in measurement.indices { measurement[index] = UInt8(index + 1) }
      XCTAssertTrue(measurement.withUnsafeBytes { driver.derive($0) })
      let measured = try XCTUnwrap(driver.state())
      XCTAssertEqual(measured.derivations, initial.derivations + 1)
      var chainChanged = false
      for index in 0..<32 where initial.chain[index] != measured.chain[index] {
        chainChanged = true
      }
      XCTAssertTrue(chainChanged, "the measurement joined the DICE chain")

      XCTAssertTrue(driver.lockDerivation())
      XCTAssertFalse(measurement.withUnsafeBytes { driver.derive($0) })
      XCTAssertTrue(try XCTUnwrap(driver.state()).derivationLocked)

      XCTAssertEqual(driver.incrementCounter(0), 1)
      XCTAssertTrue(driver.advanceCounter(0, to: 7))
      XCTAssertFalse(driver.advanceCounter(0, to: 6), "a monotonic counter never goes back")
      XCTAssertEqual(driver.counter(0), 7)
      XCTAssertFalse(driver.stopped)
      _ = window.unmap()
    }
  }

  func testTarwinBootsDriverSealsAndUnsealsToTheHostedMeasurementChain() throws {
    let (_, _, machine) = try platform()
    var scratch = [UInt8](repeating: 0, count: 1024)
    try scratch.withUnsafeMutableBytes { bytes in
      let window = try XCTUnwrap(HostedSecureElementMailbox(machine: machine))
      var driver = try XCTUnwrap(
        SecureElementMailbox(registers: window, scratch: bytes, pollLimit: 16))

      let state = try XCTUnwrap(driver.state())
      var chain: [UInt8] = []
      for index in 0..<32 { chain.append(state.chain[index]) }
      let secret = [UInt8](repeating: 0xC3, count: 19)
      let sealed = chain.withUnsafeBytes { policies in
        secret.withUnsafeBytes { bytes in
          driver.seal(slot: 0, policies: policies, secret: bytes)
        }
      }
      XCTAssertEqual(sealed, .done)

      var opened = [UInt8](repeating: 0, count: secret.count)
      let result = opened.withUnsafeMutableBytes { driver.unseal(slot: 0, into: $0) }
      guard case .success(let count)? = result else {
        XCTFail("the current measurement chain opens the slot")
        return
      }
      XCTAssertEqual(count, secret.count)
      XCTAssertEqual(opened, secret)

      XCTAssertTrue(driver.lockSlot(0))
      let locked = opened.withUnsafeMutableBytes { driver.unseal(slot: 0, into: $0) }
      guard case .failure(let refusal)? = locked else {
        XCTFail("a locked slot does not open again this boot")
        return
      }
      XCTAssertEqual(refusal.status, .locked)
      _ = window.unmap()
    }
  }

  func testAHungPartIsATransportFailureByTarwinBootsOwnRules() throws {
    let (_, element, machine) = try platform()
    element.setHung(true)
    var scratch = [UInt8](repeating: 0, count: 1024)
    try scratch.withUnsafeMutableBytes { bytes in
      let window = try XCTUnwrap(HostedSecureElementMailbox(machine: machine))
      var driver = try XCTUnwrap(
        SecureElementMailbox(registers: window, scratch: bytes, pollLimit: 4))
      XCTAssertNil(driver.state())
      XCTAssertTrue(driver.stopped, "the command may or may not have run, so nothing more is sent")
    }
  }
}
