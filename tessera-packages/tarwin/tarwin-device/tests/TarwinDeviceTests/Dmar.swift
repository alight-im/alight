import KCore
import TarwinDevice
import XCTest

private struct Bytes: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ p: UInt64) -> UInt8 { bytes[Int(p)] }
  mutating func seal() {
    bytes[9] = 0
    bytes[9] = 0 &- bytes.reduce(0, &+)
  }
}
final class DmarTests: XCTestCase {
  private let direct: [UInt8] = [1, 8, 0, 0, 0, 0, 4, 1]
  private func table(_ scopes: [UInt8], all: Bool = false) -> Bytes {
    var b = Bytes(bytes: [UInt8](repeating: 0, count: 64) + scopes)
    b.bytes.replaceSubrange(0..<4, with: "DMAR".utf8)
    b.bytes[4] = UInt8(b.bytes.count & 0xff)
    b.bytes[5] = UInt8(b.bytes.count >> 8)
    b.bytes[8] = 1
    b.bytes[36] = 38
    b.bytes[50] = UInt8((b.bytes.count - 48) & 0xff)
    b.bytes[51] = UInt8((b.bytes.count - 48) >> 8)
    b.bytes[52] = all ? 1 : 0
    b.bytes[54] = 7
    b.bytes[58] = 0xd9
    b.bytes[59] = 0xfe
    b.seal()
    return b
  }
  func testPrefersNoUnitToIncompleteOrAmbiguousTranslationRules() {
    let good = table(direct)
    let r = firmwareVtd(good, segment: 7, requester: 33) {
      $0 == DeviceRange(base: 0xfed9_0000, length: 4096)
    }
    XCTAssertEqual(r?.addressBits, 39)
    XCTAssertNil(firmwareVtd(good, segment: 7, requester: 32) { _ in true })
    XCTAssertNil(firmwareVtd(good, segment: 6, requester: 33) { _ in true })
    XCTAssertNil(firmwareVtd(good, segment: 7, requester: 33) { _ in false })
    var bad: [Bytes] = [table(direct + direct), table(direct, all: true), table(direct + [1])]
    for (at, v): (Int, UInt8) in [
      (48, 1), (36, 63), (38, 1), (50, 16), (52, 2), (53, 0x10), (56, 1), (62, 1), (64, 2), (65, 10),
      (70, 32), (71, 8),
    ] {
      var t = good
      t.bytes[at] = v
      t.seal()
      bad.append(t)
    }
    var torn = good
    torn.bytes[12] ^= 1
    bad.append(torn)
    for t in bad {
      var granted = false
      XCTAssertNil(
        firmwareVtd(t, segment: 7, requester: 33) { _ in
          granted = true
          return true
        })
      XCTAssertFalse(granted)
    }
  }
  /// DRHD's size byte is architected evidence, not a reserved zero: size N
  /// means a 2^(N+12)-byte register set aligned to its own size.
  func testRegisterSetSizeSelectsTheWholeAlignedUnitWindow() {
    var wide = table(direct)
    wide.bytes[53] = 1
    wide.seal()
    let unit = firmwareVtd(wide, segment: 7, requester: 33) { _ in true }
    XCTAssertEqual(unit?.registers, DeviceRange(base: 0xfed9_0000, length: 8192))

    var misaligned = wide
    // 0xfed9_1000 is 4 KiB-aligned but not 8 KiB-aligned.
    misaligned.bytes[56] = 0x00
    misaligned.bytes[57] = 0x10
    misaligned.seal()
    XCTAssertNil(firmwareVtd(misaligned, segment: 7, requester: 33) { _ in true })
  }

  /// Interrupt-remapping, x2APIC opt-out and platform DMA-control opt-in are
  /// exact table facts. Firmware's DMA-remapping opt-out is not permission to
  /// run devices without isolation, so it remains malformed evidence.
  func testPlatformFlagsAreValidatedAndPublished() {
    var interrupt = table(direct)
    interrupt.bytes[37] = 1
    interrupt.seal()
    XCTAssertEqual(
      firmwareVtdPlatformFacts(interrupt),
      FirmwareVtdPlatformFacts(
        interruptRemapping: true, x2apicOptOut: false, dmaControlPlatformOptIn: false))
    XCTAssertNotNil(firmwareVtd(interrupt, segment: 7, requester: 33) { _ in true })

    var allSupported = table(direct)
    allSupported.bytes[37] = 7
    allSupported.seal()
    XCTAssertEqual(
      firmwareVtdPlatformFacts(allSupported),
      FirmwareVtdPlatformFacts(
        interruptRemapping: true, x2apicOptOut: true, dmaControlPlatformOptIn: true))

    for flags: UInt8 in [2, 8, 16, 128] {
      var invalid = table(direct)
      invalid.bytes[37] = flags
      invalid.seal()
      XCTAssertNil(firmwareVtdPlatformFacts(invalid))
      XCTAssertNil(firmwareVtd(invalid, segment: 7, requester: 33) { _ in true })
    }
  }

  func testNeverReturnsAnInterruptScopeAsADmaRequester() {
    let t = table([3, 8, 0, 0, 1, 0, 4, 1], all: true)
    XCTAssertNil(firmwareVtd(t, segment: 7, requester: 33) { _ in true })
    XCTAssertNotNil(firmwareVtd(t, segment: 7, requester: 32) { _ in true })
  }
  private func source(_ t: Bytes, _ source: FirmwareInterruptSource, segment: UInt16 = 7)
    -> FirmwareVtdInterruptSource?
  {
    firmwareVtdInterruptSource(t, segment: segment, source: source) { _ in true }
  }
  func testAnInterruptControllerIsFoundUnderTheIdentifierTheFirmwareNames() {
    // I/O APIC 2 at f0:1f.7, HPET block 0 at 00:1f.0, one endpoint.
    let t = table([3, 8, 0, 0, 2, 0xf0, 31, 7] + [4, 8, 0, 0, 0, 0, 31, 0] + direct)
    let controller = source(t, .ioApic(2))
    XCTAssertEqual(controller?.requester, 0xf0ff)
    XCTAssertEqual(controller?.unit.registers, DeviceRange(base: 0xfed9_0000, length: 4096))
    XCTAssertEqual(controller?.unit, firmwareVtd(t, segment: 7, requester: 33) { _ in true })
    XCTAssertEqual(source(t, .timer(0))?.requester, 0x00f8)
    XCTAssertNil(source(t, .ioApic(0)), "a timer's number is not a controller's")
    XCTAssertNil(source(t, .ioApic(3)), "no scope names it")
    XCTAssertNil(source(t, .ioApic(2), segment: 6), "another segment")
    XCTAssertNil(
      firmwareVtdInterruptSource(t, segment: 7, source: .ioApic(2)) { _ in false },
      "registers the memory map does not reserve")
    // Its identifier is no device a driver can lease.
    XCTAssertNil(firmwareVtd(t, segment: 7, requester: 0xf0ff) { _ in true })
  }
  func testAnAmbiguousOrUncoveredInterruptControllerIsRefused() {
    let twice = table([3, 8, 0, 0, 2, 0xf0, 31, 7] + [3, 8, 0, 0, 2, 0xf0, 31, 6])
    XCTAssertNil(source(twice, .ioApic(2)), "named twice")
    // A unit that covers every function does not thereby cover a controller.
    XCTAssertNil(source(table([], all: true), .ioApic(0)))
    XCTAssertNotNil(source(table([3, 8, 0, 0, 2, 0xf0, 31, 7], all: true), .ioApic(2)))
    var torn = table([3, 8, 0, 0, 2, 0xf0, 31, 7])
    torn.bytes[12] ^= 1
    XCTAssertNil(source(torn, .ioApic(2)), "checksum")
    XCTAssertNil(source(table([3, 8, 0, 0, 2, 0xf0, 31, 7] + [1]), .ioApic(2)), "truncated scope")
  }
  /// Both lookups read the table once.
  func testLookupsStayLinearInTheTable() {
    func build(_ count: Int) -> Bytes {
      var scopes: [UInt8] = [3, 8, 0, 0, 2, 0xf0, 31, 7]
      for i in 0..<count { scopes += [1, 8, 0, 0, 0, UInt8(i >> 8), UInt8(i >> 3 & 31), UInt8(i & 7)] }
      return table(scopes)
    }
    func time(_ t: Bytes) -> Double {
      let clock = ContinuousClock()
      var best = Double.infinity
      for _ in 0..<5 {
        let took = clock.measure {
          XCTAssertNotNil(firmwareVtd(t, segment: 7, requester: 9) { _ in true })
          XCTAssertNotNil(source(t, .ioApic(2)))
        }
        best = min(
          best, Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1e3)
      }
      return best
    }
    let small = time(build(1_900)), large = time(build(7_600))
    print("DMAR lookups: 1,900 scopes \(small) ms, 7,600 scopes \(large) ms")
    XCTAssertLessThan(large, small * 10)
  }
}
