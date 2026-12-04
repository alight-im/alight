import Foundation
import TarwinFirmware
import TarwinDevice
import XCTest

/// Firmware byte code is untrusted input: it is bounded, a failure leaves
/// the namespace as it was, and nothing it does can take the kernel down.
final class AcpiLimitTests: XCTestCase {
  private func outcome(_ acpi: inout TestAcpi, _ path: String) -> Result<AcpiValue, AcpiError> {
    guard let node = acpi.lookup(acpiText(path)) else { return .failure(.notFound) }
    return acpi.evaluate(node)
  }

  private func failure(_ acpi: inout TestAcpi, _ path: String) -> AcpiError? {
    if case .failure(let error) = outcome(&acpi, path) { return error }
    return nil
  }

  func testRunawayMethodsAreStoppedAndTheInterpreterStaysUsable() {
    var acpi = acpiLoaded(acpiLimitsTable)
    let before = acpi.nodeCount
    XCTAssertEqual(failure(&acpi, "\\LOOP"), .budget)
    XCTAssertEqual(failure(&acpi, "\\RECU"), .depth)
    XCTAssertEqual(failure(&acpi, "\\HUGE"), .capacity)
    XCTAssertEqual(failure(&acpi, "\\GROW"), .capacity)
    XCTAssertEqual(failure(&acpi, "\\WAIF"), .wouldBlock)
    // Objects a failed method had created are gone, so it can run again
    // and fail the same way instead of colliding with its own leftovers.
    XCTAssertEqual(failure(&acpi, "\\LEAK"), .budget)
    XCTAssertEqual(failure(&acpi, "\\LEAK"), .budget)
    XCTAssertNil(acpi.lookup(acpiText("\\LEAK.TMPX")))
    XCTAssertEqual(acpi.nodeCount, before)
    // Each evaluation has its own budget.
    guard case .success(.integer(let count)) = outcome(&acpi, "\\FINE") else {
      return XCTFail("the interpreter did not recover")
    }
    XCTAssertGreaterThan(count, 0)
  }

  func testStaleNodeIdentityDoesNotNameALaterObject() throws {
    var acpi = acpiLoaded(acpiLimitsTable)
    var limited = TestAcpi(host: AcpiTestHost(), limits: AcpiLimits())
    XCTAssertNil(limited.load(AcpiTable(bytes: acpiLimitsTable)))
    // A failed load removes its nodes; an identity taken while they
    // existed must not resolve to whatever is created in the same slot.
    let keep = try XCTUnwrap(acpi.lookup(acpiText("\\KEEP")))
    XCTAssertEqual(acpi.kind(of: keep), .integer)
    XCTAssertEqual(acpi.load(AcpiTable(bytes: acpiLimitsTable)), .alreadyExists)
    XCTAssertEqual(acpi.kind(of: keep), .integer)
    XCTAssertEqual(acpi.nodeCount, limited.nodeCount)
  }

  func testHostDecidesRegionAccessAndFatal() {
    var acpi = acpiLoaded(acpiLimitsTable)
    XCTAssertEqual(acpiRender(&acpi, outcome(&acpi, "\\WRM0")), "i1")
    XCTAssertEqual(acpiRender(&acpi, outcome(&acpi, "\\RDM0")), "i1")
    acpi.host.refuseRegions = true
    XCTAssertEqual(failure(&acpi, "\\RDM0"), .region)
    XCTAssertEqual(failure(&acpi, "\\WRM0"), .region)
    acpi.host.refuseRegions = false
    // A serial-bus region has no handler here: refused, never guessed.
    XCTAssertEqual(failure(&acpi, "\\RDSM"), .unsupported)

    XCTAssertEqual(acpiRender(&acpi, outcome(&acpi, "\\DEAD")), "i7")
    acpi.host.abortOnFatal = true
    XCTAssertEqual(failure(&acpi, "\\DEAD"), .fatal)
    XCTAssertEqual(acpi.host.fatals, 2)
  }

  func testMemoryFenceAdmitsOnlyWholeAccessesInsideListedRanges() throws {
    let fence = try XCTUnwrap(
      AcpiMemoryFence([(base: 0x9000, length: 0x1000), (base: 0x1000, length: 0x100)]))
    XCTAssertTrue(fence.permits(address: 0x1000, width: 4))
    XCTAssertTrue(fence.permits(address: 0x10fc, width: 4))
    XCTAssertFalse(fence.permits(address: 0x10fd, width: 4))
    XCTAssertFalse(fence.permits(address: 0xfff, width: 1))
    XCTAssertTrue(fence.permits(address: 0x9ff8, width: 8))
    XCTAssertFalse(fence.permits(address: 0x2000, width: 1))
    XCTAssertFalse(fence.permits(address: .max, width: 8))
    // Overlapping ranges are an inconsistent platform description.
    XCTAssertNil(AcpiMemoryFence([(base: 0x1000, length: 0x100), (base: 0x10ff, length: 2)]))
    XCTAssertNil(AcpiMemoryFence([(base: .max, length: 2)]))
  }

  func testTableIsLoadedWholeOrNotAtAll() {
    func sealed(_ bytes: [UInt8]) -> [UInt8] {
      var bytes = bytes
      bytes[9] = 0
      bytes[9] = 0 &- bytes.reduce(0, &+)
      return bytes
    }
    var empty = TestAcpi(host: AcpiTestHost())
    let base = empty.nodeCount

    var corrupt = acpiMachineTable
    corrupt[100] ^= 0x01
    XCTAssertEqual(empty.load(AcpiTable(bytes: corrupt)), .badTable, "checksum")
    XCTAssertEqual(empty.load(AcpiTable(bytes: Array(acpiMachineTable.dropLast()))), .badTable)
    XCTAssertEqual(empty.load(AcpiTable(bytes: Array(acpiMachineTable.prefix(20)))), .badTable)
    var renamed = acpiMachineTable
    renamed[0] = UInt8(ascii: "F")
    XCTAssertEqual(empty.load(AcpiTable(bytes: sealed(renamed))), .badTable, "signature")
    XCTAssertEqual(empty.nodeCount, base)

    // Every single-byte change of the byte code either loads or is
    // refused with nothing left behind, and whatever loads can be
    // initialized and enumerated within the budgets.
    var generator = SystemRandomNumberGenerator()
    var refused = 0
    for _ in 0..<600 {
      var mutated = acpiMachineTable
      let at = Int.random(in: 36..<mutated.count, using: &generator)
      mutated[at] = UInt8.random(in: 0...255, using: &generator)
      var acpi = TestAcpi(
        host: AcpiTestHost(), limits: AcpiLimits(steps: 20_000, depth: 64))
      if acpi.load(AcpiTable(bytes: sealed(mutated))) != nil {
        refused += 1
        XCTAssertEqual(acpi.nodeCount, base, "byte \(at) = \(mutated[at])")
        XCTAssertNil(acpi.lookup(acpiText("\\_SB.PCI0")), "byte \(at) = \(mutated[at])")
      } else {
        _ = acpi.initialize()
        _ = acpi.devices()
      }
    }
    XCTAssertGreaterThan(refused, 0)
  }

  // MARK: Scale

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// A table with `count` devices under \_SB, each with an _ADR and a
  /// method returning it. With `deviceProperties` each device also has one
  /// Device Properties `_DSD` entry.
  private static func table(devices count: Int, deviceProperties: Bool = false) -> [UInt8] {
    func package(_ body: [UInt8]) -> [UInt8] {
      // A two-byte PkgLength covers itself and the body.
      let length = body.count + 2
      precondition(length < 4096)
      return [0x40 | UInt8(length & 0x0f), UInt8(length >> 4)] + body
    }
    func buffer(_ bytes: [UInt8]) -> [UInt8] {
      [0x11] + package([0x0a, UInt8(bytes.count)] + bytes)
    }
    func string(_ string: String) -> [UInt8] {
      [0x0d] + Array(string.utf8) + [0]
    }
    func name(_ index: Int) -> [UInt8] {
      let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
      return [
        UInt8(ascii: "D"), digits[index / 1296 % 36], digits[index / 36 % 36], digits[index % 36],
      ]
    }
    let uuid: [UInt8] = [
      0x14, 0xd8, 0xff, 0xda, 0xba, 0x6e, 0x8c, 0x4d,
      0x8a, 0x91, 0xbc, 0x9b, 0xbf, 0x4a, 0xa3, 0x01,
    ]
    let data = [0x12] + package(
      [0x04] + string("clock-frequency") + [0x0c, 0x40, 0x42, 0x0f, 0x00]
        + string("pin-count") + [0x0a, 0x04])
    let dsd = [0x12] + package([0x02] + buffer(uuid) + data)
    var devices: [UInt8] = []
    for index in 0..<count {
      var body = name(index)
      body += [0x08] + Array("_ADR".utf8) + [0x0c] + (0..<4).map { UInt8(index >> (8 * $0) & 0xff) }
      if deviceProperties {
        body += [0x08] + Array("_DSD".utf8) + dsd
      }
      body += [0x14] + package(Array("GET_".utf8) + [0x00, 0xa4] + Array("_ADR".utf8))
      devices += [0x5b, 0x82] + package(body)
    }
    // Scope (\_SB) with a four-byte PkgLength.
    let length = devices.count + 4 + 5
    var scope: [UInt8] = [
      0x10, 0xc0 | UInt8(length & 0x0f), UInt8(length >> 4 & 0xff), UInt8(length >> 12 & 0xff),
      UInt8(length >> 20 & 0xff), 0x5c,
    ]
    scope += Array("_SB_".utf8) + devices
    var bytes = [UInt8](repeating: 0, count: 36) + scope
    bytes.replaceSubrange(0..<4, with: "DSDT".utf8)
    for i in 0..<4 { bytes[4 + i] = UInt8(bytes.count >> (8 * i) & 0xff) }
    bytes[8] = 2
    bytes[9] = 0 &- bytes.reduce(0, &+)
    return bytes
  }

  /// Resolving a name and running a method must not cost more as the
  /// namespace grows: lookup is one indexed step per path segment.
  func testEvaluationBenchmarkAtNamespaceScale() throws {
    func measure(devices: Int, iterations: Int) throws -> UInt64 {
      var acpi = acpiLoaded(Self.table(devices: devices))
      let paths = (0..<64).map { index -> [UInt8] in
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        let device = (devices - 1) * index / 63
        return acpiText("\\_SB.D")
          + [digits[device / 1296 % 36], digits[device / 36 % 36], digits[device % 36]]
          + acpiText(".GET")
      }
      let start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let node = try XCTUnwrap(acpi.lookup(paths[iteration % paths.count]))
        guard case .success(.integer) = acpi.evaluate(node) else {
          XCTFail("evaluation failed")
          return 0
        }
      }
      return Self.nanoseconds() - start
    }
    let iterations = 20_000
    let small = try measure(devices: 64, iterations: iterations)
    let large = try measure(devices: 20_000, iterations: iterations)
    print("acpi evaluate benchmark: \(small) ns at 64 devices, \(large) ns at 20000 devices")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 5_000_000, "method evaluation grew with namespace population")
  }

  /// Loading and enumerating cost the size of the table, not its square.
  func testLoadAndEnumerationBenchmarkScaleLinearly() {
    func measure(devices: Int) -> UInt64 {
      let table = Self.table(devices: devices)
      let start = Self.nanoseconds()
      var acpi = acpiLoaded(table)
      XCTAssertEqual(acpi.initialize(), 0)
      XCTAssertEqual(acpi.devices().count, devices)
      return Self.nanoseconds() - start
    }
    let small = measure(devices: 1_000)
    let large = measure(devices: 20_000)
    print("acpi load benchmark: \(small) ns at 1000 devices, \(large) ns at 20000 devices")
    XCTAssertLessThanOrEqual(
      large, small * 20 * 3 + 50_000_000, "load and enumeration grew faster than the table")
  }

  /// `_DSD` conversion is part of enumeration and remains proportional to
  /// the number of property entries the firmware describes.
  func testDevicePropertyEnumerationBenchmarkScaleLinearly() {
    func measure(devices: Int) -> UInt64 {
      let table = Self.table(devices: devices, deviceProperties: true)
      let start = Self.nanoseconds()
      var acpi = acpiLoaded(table)
      XCTAssertEqual(acpi.initialize(), 0)
      let inventory = acpi.devices()
      XCTAssertEqual(inventory.count, devices)
      XCTAssertTrue(inventory.allSatisfy { $0.properties.count == 2 })
      return Self.nanoseconds() - start
    }
    let small = measure(devices: 1_000)
    let large = measure(devices: 10_000)
    print(
      "acpi device-property enumeration benchmark: \(small) ns at 1000 devices, \(large) ns at 10000 devices"
    )
    XCTAssertLessThanOrEqual(
      large, small * 10 * 3 + 50_000_000,
      "device-property enumeration grew faster than the property data")
  }
}
