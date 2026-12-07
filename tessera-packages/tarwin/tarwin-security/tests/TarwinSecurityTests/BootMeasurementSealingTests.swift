import XCTest

@testable import TarwinSecurity

// Behavior tests of boot-measurement-bound sealed storage (Tarwin.md
// sections 9.4 and 25.7, decision SE-125): keys sealed to boot measurements
// open only in the exact boot state they were sealed against, the context
// derivation is the one canonical byte spelling of the five measurements,
// and every refusal writes nothing.

private final class BoundSealingKeyring {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }
}

private func measurementWorded(_ seed: UInt8) -> Measurement256 {
  Measurement256(
    w0: UInt64(seed) &* 0x0101_0101_0101_0101,
    w1: UInt64(seed &+ 1) &* 0x0101_0101_0101_0101,
    w2: UInt64(seed &+ 2) &* 0x0101_0101_0101_0101,
    w3: UInt64(seed &+ 3) &* 0x0101_0101_0101_0101)
}

private func bootState(_ seed: UInt8) -> BootMeasurements {
  BootMeasurements(
    bootSet: measurementWorded(seed),
    bootConfiguration: measurementWorded(seed &+ 4),
    earlyProcesses: measurementWorded(seed &+ 8),
    systemSnapshot: measurementWorded(seed &+ 12),
    softRebootBootSet: measurementWorded(seed &+ 16))
}

private let boundTestNonce = [UInt8](21...36)

private func sealBound(
  _ keyring: borrowing KernelKeyring, _ key: UInt64, _ measurements: BootMeasurements,
  plaintext: [UInt8]
) -> [UInt8]? {
  guard let total = sealedStorageByteCount(
    payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)
  else { return nil }
  var output = [UInt8](repeating: 0, count: total)
  let done = plaintext.withUnsafeBytes { plaintext in
    boundTestNonce.withUnsafeBytes { nonce in
      output.withUnsafeMutableBytes {
        sealStorageBoundToBootMeasurements(
          keyring: keyring, key: key, measurements: measurements,
          plaintext: plaintext, nonce: nonce, into: $0)
      }
    }
  }
  return done ? output : nil
}

private func openBound(
  _ keyring: borrowing KernelKeyring, _ key: UInt64, _ measurements: BootMeasurements,
  sealed: [UInt8], payloadBytes: Int
) -> [UInt8]?? {
  var output = [UInt8](repeating: 0xaa, count: payloadBytes)
  let done = sealed.withUnsafeBytes { sealed in
    output.withUnsafeMutableBytes {
      openStorageBoundToBootMeasurements(
        keyring: keyring, key: key, measurements: measurements, sealed: sealed, into: $0)
    }
  }
  return done ? .some(output) : nil
}

final class BootMeasurementSealingTests: XCTestCase {
  private func installKey(_ fixture: BoundSealingKeyring, _ seed: UInt8) -> UInt64 {
    var bytes = [UInt8](repeating: seed, count: 32)
    return bytes.withUnsafeMutableBytes {
      fixture.keyring.install(material: $0, as: .sealing)
    }!
  }

  func testRoundTripInTheSameBootStateReturnsTheExactBytes() {
    let fixture = BoundSealingKeyring()
    let key = installKey(fixture, 31)
    let state = bootState(3)
    let plaintext = [UInt8]("volume escrow record".utf8)
    guard let sealed = sealBound(fixture.keyring, key, state, plaintext: plaintext) else {
      XCTFail("measurement-bound sealing refused")
      return
    }
    let opened = openBound(
      fixture.keyring, key, state, sealed: sealed, payloadBytes: plaintext.count)
    XCTAssertEqual(opened ?? nil, plaintext)
  }

  func testDifferentBootStateOpensNothingAndWritesNothing() {
    let fixture = BoundSealingKeyring()
    let key = installKey(fixture, 41)
    let plaintext = [UInt8](repeating: 0x42, count: 48)
    guard let sealed = sealBound(fixture.keyring, key, bootState(5), plaintext: plaintext)
    else {
      XCTFail("measurement-bound sealing refused")
      return
    }
    var other = bootState(5)
    other = BootMeasurements(
      bootSet: other.bootSet, bootConfiguration: other.bootConfiguration,
      earlyProcesses: other.earlyProcesses, systemSnapshot: other.systemSnapshot,
      softRebootBootSet: measurementWorded(0xfe))
    var output = [UInt8](repeating: 0xaa, count: plaintext.count)
    let done = sealed.withUnsafeBytes { sealed in
      output.withUnsafeMutableBytes {
        openStorageBoundToBootMeasurements(
          keyring: fixture.keyring, key: key, measurements: other, sealed: sealed, into: $0)
      }
    }
    XCTAssertTrue(!done && output == [UInt8](repeating: 0xaa, count: plaintext.count))
  }

  func testOneMeasurementDifferenceChangesTheContext() {
    var contextA = [UInt8](repeating: 0, count: bootMeasurementSealingContextBytes)
    var contextB = [UInt8](repeating: 0, count: bootMeasurementSealingContextBytes)
    let base = bootState(9)
    let changed = BootMeasurements(
      bootSet: measurementWorded(0x77), bootConfiguration: base.bootConfiguration,
      earlyProcesses: base.earlyProcesses, systemSnapshot: base.systemSnapshot,
      softRebootBootSet: base.softRebootBootSet)
    let first = contextA.withUnsafeMutableBytes {
      bootMeasurementSealingContext(base, into: $0)
    }
    let second = contextB.withUnsafeMutableBytes {
      bootMeasurementSealingContext(changed, into: $0)
    }
    XCTAssertTrue(first && second && contextA != contextB)
  }

  func testContextDerivationMatchesIndependentSHA256Restatement() {
    let state = bootState(17)
    var derived = [UInt8](repeating: 0, count: bootMeasurementSealingContextBytes)
    let done = derived.withUnsafeMutableBytes {
      bootMeasurementSealingContext(state, into: $0)
    }
    XCTAssertTrue(done)
    // Independent restatement: label bytes, then each measurement as four
    // little-endian u64 words in the canonical order, one SHA-256 pass.
    var message = [UInt8]("Tarwin boot measurement sealing 1".utf8)
    for measurement in [
      state.bootSet, state.bootConfiguration, state.earlyProcesses,
      state.systemSnapshot, state.softRebootBootSet,
    ] {
      for word in [measurement.w0, measurement.w1, measurement.w2, measurement.w3] {
        for byte in 0..<8 {
          message.append(UInt8(truncatingIfNeeded: word >> UInt64(byte * 8)))
        }
      }
    }
    var expected = [UInt8](repeating: 0, count: 32)
    message.withUnsafeBytes { message in
      expected.withUnsafeMutableBytes { sha256(message, into: $0) }
    }
    XCTAssertEqual(derived, expected)
  }

  func testContextDerivationRefusesAWrongLengthOutputAndWritesNothing() {
    var output = [UInt8](repeating: 0xcc, count: 31)
    let done = output.withUnsafeMutableBytes {
      bootMeasurementSealingContext(bootState(1), into: $0)
    }
    XCTAssertTrue(!done && output == [UInt8](repeating: 0xcc, count: 31))
  }

  func testSealingRefusesAnUnusableKeyAndWritesNothing() {
    let fixture = BoundSealingKeyring()
    var bytes = [UInt8](repeating: 55, count: 32)
    let wrongClass = bytes.withUnsafeMutableBytes {
      fixture.keyring.install(material: $0, as: .authentication)
    }!
    let plaintext = [UInt8]("payload".utf8)
    guard let total = sealedStorageByteCount(
      payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)
    else {
      XCTFail("byte count refused")
      return
    }
    var output = [UInt8](repeating: 0xdd, count: total)
    let done = plaintext.withUnsafeBytes { plaintext in
      boundTestNonce.withUnsafeBytes { nonce in
        output.withUnsafeMutableBytes {
          sealStorageBoundToBootMeasurements(
            keyring: fixture.keyring, key: wrongClass, measurements: bootState(2),
            plaintext: plaintext, nonce: nonce, into: $0)
        }
      }
    }
    XCTAssertTrue(!done && output == [UInt8](repeating: 0xdd, count: total))
  }
}
