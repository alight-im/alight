import TarwinFirmware
import TarwinPowerACPI
import XCTest

// `_PPE` fixtures use real ACPI0007 devices and real method evaluation. The
// tests distinguish the three meanings ACPI gives the namespace: no object,
// integer zero and a nonzero upper bound are not interchangeable.

private struct DecodedProcessorErrorPolling {
  var count: Int
  var rows: [AcpiProcessorErrorPolling]
}

private func decodeProcessorErrorPolling(
  _ acpi: inout Firmware, uids: [UInt64], capacity: Int = 32
) -> Result<DecodedProcessorErrorPolling, AcpiProcessorErrorPollingFailure> {
  let rows = UnsafeMutableBufferPointer<AcpiProcessorErrorPolling>.allocate(capacity: capacity)
  defer { rows.deallocate() }
  return acpiProcessorErrorPolling(&acpi, processorUIDs: uids, cpus: rows).map {
    DecodedProcessorErrorPolling(count: $0, rows: Array(rows[0..<$0]))
  }
}

private func ppeProcessor(_ name: String, uid: UInt32, body: [UInt8]) -> [UInt8] {
  wakeDevice(
    name,
    wakeName("_HID", wakeString("ACPI0007")) + wakeName("_UID", wakeInteger(uid)) + body)
}

private func ppeProcessorName(_ cpu: Int) -> String {
  precondition((0..<256).contains(cpu))
  let digits = Array("0123456789ABCDEF".utf8)
  let bytes: [UInt8] = [0x43, 0x50, digits[cpu >> 4], digits[cpu & 0xf]]
  return String(decoding: bytes, as: UTF8.self)
}

private func ppeQword(_ value: UInt64) -> [UInt8] {
  [0x0e] + (0..<8).map { UInt8(value >> (8 * $0) & 0xff) }
}

private func ppeFixture(cpuCount: Int, interval: UInt32 = 20) -> [UInt8] {
  wakeDefinitionBlock(
    (0..<cpuCount).map { cpu in
      ppeProcessor(
        ppeProcessorName(cpu), uid: UInt32(cpu),
        body: wakeName("_PPE", wakeInteger(interval + UInt32(cpu))))
    }.flatMap { $0 })
}

final class AcpiProcessorErrorPollingTests: XCTestCase {
  func testScansKernelCpuOrderAndPreservesAbsentZeroAndExactIntervals() throws {
    let objects =
      ppeProcessor("CP00", uid: 0, body: wakeMethod0("_PPE", returning: wakeInteger(20)))
      + ppeProcessor("CP01", uid: 1, body: [])
      + ppeProcessor("CP02", uid: 2, body: wakeName("_PPE", wakeInteger(0)))
      + ppeProcessor("CP03", uid: 3, body: wakeName("_PPE", ppeQword(0x1_0000_0100)))
    var acpi = loaded(wakeDefinitionBlock(objects))
    let decoded = try decodeProcessorErrorPolling(&acpi, uids: [0, 1, 2, 3]).get()

    XCTAssertEqual(decoded.count, 4)
    let intervals: [UInt64?] = [20, nil, 0, 0x1_0000_0100]
    XCTAssertEqual(decoded.rows.map(\.pollingIntervalMilliseconds), intervals)
    XCTAssertEqual(
      decoded.rows.map { String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) },
      ["\\_SB_.CP00", "\\_SB_.CP01", "\\_SB_.CP02", "\\_SB_.CP03"])
  }

  func testMalformedAndFailedObjectsRefuseTheWholeScanWithoutPublication() throws {
    for object in [
      wakeName("_PPE", wakeString("bad")),
      wakeMethod0("_PPE", returning: wakeString("bad")),
    ] {
      var acpi = loaded(
        wakeDefinitionBlock(ppeProcessor("CP00", uid: 0, body: object)))
      XCTAssertEqual(
        decodeProcessorErrorPolling(&acpi, uids: [0]).failure,
        .malformedPolling)
    }

    let failing = wakeMethod0(
      "_PPE", returning: wakeRootReference(["_SB_", "MISS"]))
    var acpi = loaded(
      wakeDefinitionBlock(ppeProcessor("CP00", uid: 0, body: failing)))
    let rows = UnsafeMutableBufferPointer<AcpiProcessorErrorPolling>.allocate(capacity: 1)
    defer { rows.deallocate() }
    let sentinel = AcpiProcessorErrorPolling(node: acpi.root, pollingIntervalMilliseconds: 77)
    rows.initializeElement(at: 0, to: sentinel)
    XCTAssertEqual(
      acpiProcessorErrorPolling(&acpi, processorUIDs: [0], cpus: rows).failure,
      .evaluation)
    XCTAssertEqual(rows[0], sentinel)
  }

  func testProcessorIdentityAndCapacityFailures() throws {
    var acpi = loaded(wakeDefinitionBlock(ppeProcessor("CP00", uid: 0, body: [])))
    XCTAssertEqual(decodeProcessorErrorPolling(&acpi, uids: [99]).failure, .processors)
    XCTAssertEqual(decodeProcessorErrorPolling(&acpi, uids: []).failure, .capacity)
    XCTAssertEqual(
      decodeProcessorErrorPolling(&acpi, uids: [0], capacity: 0).failure,
      .capacity)

    let duplicate = ppeProcessor("CP00", uid: 0, body: [])
      + ppeProcessor("CP01", uid: 0, body: [])
    var duplicated = loaded(wakeDefinitionBlock(duplicate))
    XCTAssertEqual(decodeProcessorErrorPolling(&duplicated, uids: [0]).failure, .processors)
  }

  /// Processor discovery, object evaluation and publication are linear in
  /// kernel CPUs. Table loading is outside the measurement.
  func testScanScalesWithProcessorsNotWithCountSquared() throws {
    func nanosecondsPerProcessor(_ count: Int) throws -> Double {
      var acpi = loaded(ppeFixture(cpuCount: count))
      let rows = UnsafeMutableBufferPointer<AcpiProcessorErrorPolling>.allocate(capacity: count)
      defer { rows.deallocate() }
      let uids = (0..<count).map { UInt64($0) }
      var best = Double.infinity
      for _ in 0..<4 {
        let start = amlBenchNanoseconds()
        let decoded = try acpiProcessorErrorPolling(
          &acpi, processorUIDs: uids, cpus: rows
        ).get()
        let elapsed = Double(amlBenchNanoseconds() - start)
        XCTAssertEqual(decoded, count)
        best = min(best, elapsed / Double(count))
      }
      return best
    }

    let small = try nanosecondsPerProcessor(16)
    let large = try nanosecondsPerProcessor(128)
    print("ACPI processor error polling scan: \(small) ns/CPU at 16, \(large) at 128")
    XCTAssertLessThan(large, max(small, 200) * 4)
  }
}
