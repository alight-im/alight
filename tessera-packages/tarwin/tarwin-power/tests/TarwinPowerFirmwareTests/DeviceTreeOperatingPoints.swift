import KCore
import TarwinPower
import TarwinPowerFirmware
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// What a decode produced, copied out of the pinned storage.
private struct Decoded {
  var counts: DeviceTreeOperatingTables
  var tables: [DeviceTreeOperatingTable]
  var points: [DeviceTreeOperatingPoint]
  var cpus: [DeviceTreeCPUOperatingPoints]
  var energy: [CPUEnergyPoint]
  var ranges: [CPUEnergyRange]
  var namedElectricals: [DeviceTreeOperatingPointNamedElectrical]

  func points(cpu: Int) -> [DeviceTreeOperatingPoint] {
    Array(points[cpus[cpu].pointStart..<cpus[cpu].pointStart + cpus[cpu].pointCount])
  }

  func energy(cpu: Int) -> [CPUEnergyPoint] {
    Array(energy[ranges[cpu].start..<ranges[cpu].start + ranges[cpu].count])
  }

  /// The power the kernel's energy model answers for a CPU at a frequency.
  func power(cpu: Int, hz: UInt64) -> UInt32? {
    energy.withUnsafeBufferPointer { points in
      ranges.withUnsafeBufferPointer { ranges in
        guard let set = CPUEnergyModelSet(points: points, ranges: ranges) else {
          XCTFail("decoded energy tables refused")
          return nil
        }
        return set.powerMicrowatts(cpu: cpu, frequencyHz: hz)
      }
    }
  }
}

private func decode(
  _ blob: TreeBlob, hardwareIDs: [UInt64], tableCapacity: Int = 8, pointCapacity: Int = 64,
  energyCapacity: Int = 64, namedElectricalCapacity: Int = 64
) -> Result<Decoded, DeviceTreeOperatingPointFailure> {
  let tables = UnsafeMutableBufferPointer<DeviceTreeOperatingTable>.allocate(
    capacity: tableCapacity)
  let points = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(
    capacity: pointCapacity)
  let cpus = UnsafeMutableBufferPointer<DeviceTreeCPUOperatingPoints>.allocate(
    capacity: hardwareIDs.count)
  let energy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: energyCapacity)
  let ranges = UnsafeMutableBufferPointer<CPUEnergyRange>.allocate(capacity: hardwareIDs.count)
  let namedElectricals = UnsafeMutableBufferPointer<DeviceTreeOperatingPointNamedElectrical>.allocate(
    capacity: namedElectricalCapacity)
  defer {
    tables.deallocate()
    points.deallocate()
    cpus.deallocate()
    energy.deallocate()
    ranges.deallocate()
    namedElectricals.deallocate()
  }
  return hardwareIDs.withUnsafeBufferPointer { ids in
    deviceTreeOperatingPoints(
      blob, hardwareIDs: ids, tables: tables, points: points, cpus: cpus, energyPoints: energy,
      energyRanges: ranges, namedElectricals: namedElectricals
    ).map {
      Decoded(
        counts: $0, tables: Array(tables[0..<$0.tableCount]),
        points: Array(points[0..<$0.pointCount]), cpus: Array(cpus[0..<$0.cpuCount]),
        energy: Array(energy[0..<$0.energyPointCount]), ranges: Array(ranges[0..<$0.cpuCount]),
        namedElectricals: Array(namedElectricals[0..<$0.namedElectricalCount]))
    }
  }
}

private func decode(_ root: TreeNode, hardwareIDs: [UInt64])
  -> Result<Decoded, DeviceTreeOperatingPointFailure>
{
  decode(flatten(root), hardwareIDs: hardwareIDs)
}

private func hz(_ value: UInt64) -> TreeNode.Value {
  .cells([UInt32(value >> 32), UInt32(value & 0xffff_ffff)])
}

private func point(
  _ frequency: UInt64, microvolts: [UInt32]? = nil, microamps: [UInt32]? = nil,
  microwatts: [UInt32]? = nil, latency: UInt32? = nil, level: UInt32? = nil,
  supportedHardware: [UInt32]? = nil, turbo: Bool = false, suspend: Bool = false,
  status: String? = nil, extra: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("opp-hz", hz(frequency))]
  if let microvolts { properties.append(("opp-microvolt", .cells(microvolts))) }
  if let microamps { properties.append(("opp-microamp", .cells(microamps))) }
  if let microwatts { properties.append(("opp-microwatt", .cells(microwatts))) }
  if let latency { properties.append(("clock-latency-ns", .cells([latency]))) }
  if let level { properties.append(("opp-level", .cells([level]))) }
  if let supportedHardware {
    properties.append(("opp-supported-hw", .cells(supportedHardware)))
  }
  if turbo { properties.append(("turbo-mode", .empty)) }
  if suspend { properties.append(("opp-suspend", .empty)) }
  if let status { properties.append(("status", .text(status))) }
  properties.append(contentsOf: extra)
  return TreeNode("opp-\(frequency)", properties)
}

private func table(
  _ name: String, handle: UInt32?, shared: Bool = true, _ points: [TreeNode]
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("compatible", .text("operating-points-v2"))]
  if shared { properties.append(("opp-shared", .empty)) }
  if let handle { properties.append(("phandle", .cells([handle]))) }
  return TreeNode(name, properties, points)
}

private func cpu(
  _ id: UInt64, table: [UInt32]? = nil, coefficient: UInt32? = nil, capacity: UInt32? = nil,
  status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("device_type", .text("cpu")),
    ("reg", .cells([UInt32(id >> 32), UInt32(id & 0xffff_ffff)])),
  ]
  if let table { properties.append(("operating-points-v2", .cells(table))) }
  if let coefficient { properties.append(("dynamic-power-coefficient", .cells([coefficient]))) }
  if let capacity { properties.append(("capacity-dmips-mhz", .cells([capacity]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode("cpu@\(String(id, radix: 16))", properties)
}

/// A machine whose tables sit where `place` puts them: before `/cpus`,
/// after it, or under another node.
private func machine(cpus: [TreeNode], before: [TreeNode] = [], after: [TreeNode] = [])
  -> TreeNode
{
  TreeNode(
    "",
    [("#address-cells", .cells([2])), ("#size-cells", .cells([2]))],
    before + [
      TreeNode(
        "cpus", [("#address-cells", .cells([2])), ("#size-cells", .cells([0]))],
        cpus + [TreeNode("cpu-map", [], [TreeNode("cluster0", [], [TreeNode("core0")])])])
    ] + after)
}

final class DeviceTreeOperatingPointTests: XCTestCase {
  private let littleCoefficient: UInt32 = 100
  private let littleHz: [UInt64] = [600_000_000, 1_200_000_000, 1_800_000_000]
  private let littleVolts: [UInt32] = [600_000, 750_000, 900_000]
  private let bigHz: [UInt64] = [800_000_000, 1_600_000_000, 2_400_000_000, 3_000_000_000]
  private let bigWatts: [UInt32] = [150_000, 420_000, 900_000, 1_500_000]
  private let phoneIDs: [UInt64] = [0, 1, 2, 3, 0x100, 0x101, 0x102, 0x103]

  // A phone: four efficiency cores whose table states voltages (power comes
  // from the coefficient), four performance cores whose table states power.
  // The firmware lists the little table out of frequency order, and puts one
  // table before `/cpus` and one after it under `/soc`.
  private func phone() -> TreeNode {
    let littleCPUs: [TreeNode] = (0..<4).map {
      cpu(UInt64($0), table: [10], coefficient: littleCoefficient, capacity: 400)
    }
    let bigCPUs: [TreeNode] = (0..<4).map {
      cpu(0x100 + UInt64($0), table: [11], coefficient: 450, capacity: 1_024)
    }
    let littlePoints: [TreeNode] = [2, 0, 1].map {
      point(
        littleHz[$0], microvolts: [littleVolts[$0]], latency: 50_000,
        level: UInt32($0 + 1))
    }
    var bigPoints: [TreeNode] = []
    for index in 0..<4 {
      let microvolts: [UInt32] = [900_000, 850_000, 950_000]
      bigPoints.append(
        point(
          bigHz[index], microvolts: microvolts, microwatts: [bigWatts[index]],
          level: UInt32(0x20 + index), turbo: index == 3, suspend: index == 0))
    }
    return machine(
      cpus: littleCPUs + bigCPUs,
      before: [table("opp-table-little", handle: 10, littlePoints)],
      after: [
        TreeNode("soc", [("compatible", .text("simple-bus"))], [
          table("opp-table-big", handle: 11, bigPoints)
        ])
      ])
  }

  func testEveryCPUGetsItsTableAscendingInFrequency() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    XCTAssertEqual(decoded.counts.cpuCount, 8)
    XCTAssertEqual(decoded.counts.tableCount, 2)
    for cpu in 0..<4 {
      XCTAssertEqual(decoded.points(cpu: cpu).map(\.frequencyHz), littleHz)
      XCTAssertEqual(decoded.points(cpu: cpu).map(\.voltageMicrovolts), littleVolts)
      XCTAssertEqual(decoded.cpus[cpu].maximumFrequencyHz, littleHz[2])
    }
    for cpu in 4..<8 {
      XCTAssertEqual(decoded.points(cpu: cpu).map(\.frequencyHz), bigHz)
      XCTAssertEqual(decoded.cpus[cpu].maximumFrequencyHz, bigHz[3])
    }
    // CPUs of one cluster name one table; the clusters name different ones.
    XCTAssertEqual(Set(decoded.cpus[0..<4].map(\.table)).count, 1)
    XCTAssertNotEqual(decoded.cpus[0].table, decoded.cpus[4].table)
    XCTAssertTrue(decoded.tables[decoded.cpus[0].table].sharedClock)
  }

  func testAPointCarriesWhatItsNodeSays() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    let big = decoded.points(cpu: 4)
    XCTAssertEqual(big.map(\.turbo), [false, false, false, true])
    XCTAssertEqual(big.map(\.suspend), [true, false, false, false])
    // A supply stated as target, minimum and maximum is its target.
    XCTAssertEqual(big.map(\.voltageMicrovolts), [900_000, 900_000, 900_000, 900_000])
    XCTAssertEqual(big.map(\.statedMicrowatts), bigWatts)
    let little = decoded.points(cpu: 0)
    XCTAssertEqual(little.map(\.transitionLatencyNS), [50_000, 50_000, 50_000])
    XCTAssertEqual(little.map(\.statedMicrowatts), [0, 0, 0])
    XCTAssertEqual(little.map(\.performanceLevel), [1, 2, 3])
    XCTAssertEqual(big.map(\.performanceLevel), [0x20, 0x21, 0x22, 0x23])
  }

  func testNamedElectricalEvidenceSelectsPerPointVariantAndBaseFallback() throws {
    let root = machine(
      cpus: [cpu(0, table: [1])],
      before: [
        table("opp-table", handle: 1, [
          point(
            500_000_000, microvolts: [600_000], microamps: [8_000], microwatts: [20_000],
            extra: [
              ("opp-microvolt-performance", .cells([700_000, 650_000, 750_000])),
              ("opp-microamp-performance", .cells([12_000])),
              ("opp-microwatt-performance", .cells([35_000])),
            ]),
          point(
            1_000_000_000, microvolts: [800_000], microamps: [15_000], microwatts: [60_000]),
          point(
            1_500_000_000, microamps: [18_000],
            extra: [("opp-microvolt-performance", .cells([1_000_000]))]),
        ])
      ])
    let blob = flatten(root)
    let decoded = try decode(blob, hardwareIDs: [0]).get()
    let points = decoded.points(cpu: 0)
    XCTAssertEqual(points.count, 3)
    XCTAssertEqual(decoded.counts.namedElectricalCount, 4)
    XCTAssertEqual(points[0].namedElectricalStart, 0)
    XCTAssertEqual(points[0].namedElectricalCount, 3)
    XCTAssertEqual(points[1].namedElectricalCount, 0)
    XCTAssertEqual(points[2].namedElectricalCount, 1)
    XCTAssertTrue(decoded.namedElectricals[0].variantIsNamed("performance", in: blob))
    XCTAssertFalse(decoded.namedElectricals[0].variantIsNamed("efficiency", in: blob))
    let variantRange = try XCTUnwrap(decoded.namedElectricals[0].variantNameRange())
    XCTAssertEqual(variantRange.length, 11)
    XCTAssertEqual(blob.byteAt(variantRange.offset), 112)
    XCTAssertEqual(blob.byteAt(variantRange.offset + 10), 101)

    decoded.namedElectricals.withUnsafeBufferPointer { named in
      let performanceVoltage = points[0].electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "performance")
      XCTAssertEqual(performanceVoltage?.namedVariant, true)
      XCTAssertEqual(performanceVoltage?.cell(blob, at: 0), 700_000)
      XCTAssertEqual(performanceVoltage?.cell(blob, at: 1), 650_000)
      XCTAssertNil(performanceVoltage?.cell(blob, at: 3))

      let performanceCurrent = points[0].electricalEvidence(
        blob, namedElectricals: named, kind: .current, variantName: "performance")
      XCTAssertEqual(performanceCurrent?.cell(blob, at: 0), 12_000)
      let performancePower = points[0].electricalEvidence(
        blob, namedElectricals: named, kind: .power, variantName: "performance")
      XCTAssertEqual(performancePower?.cell(blob, at: 0), 35_000)

      // A matching property on another point never suppresses this point's
      // unnamed fallback; the fallback rule is per operating point.
      let fallbackVoltage = points[1].electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "performance")
      XCTAssertEqual(fallbackVoltage?.namedVariant, false)
      XCTAssertEqual(fallbackVoltage?.cell(blob, at: 0), 800_000)
      let unmatchedVoltage = points[0].electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "efficiency")
      XCTAssertEqual(unmatchedVoltage?.namedVariant, false)
      XCTAssertEqual(unmatchedVoltage?.cell(blob, at: 0), 600_000)

      let namedOnly = points[2].electricalEvidence(
        blob, namedElectricals: named, kind: .voltage, variantName: "performance")
      XCTAssertEqual(namedOnly?.namedVariant, true)
      XCTAssertEqual(namedOnly?.cell(blob, at: 0), 1_000_000)
      XCTAssertNil(
        points[2].electricalEvidence(
          blob, namedElectricals: named, kind: .voltage, variantName: "efficiency"))
      // Voltage and current fall back independently: the same point may use
      // its named voltage together with its unnamed current.
      let fallbackCurrent = points[2].electricalEvidence(
        blob, namedElectricals: named, kind: .current, variantName: "performance")
      XCTAssertEqual(fallbackCurrent?.namedVariant, false)
      XCTAssertEqual(fallbackCurrent?.cell(blob, at: 0), 18_000)
      XCTAssertNil(
        points[2].electricalEvidence(blob, namedElectricals: named, kind: .power))
    }

    let selected = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 3)
    defer { selected.deallocate() }
    let selectedCount = try XCTUnwrap(
      decoded.namedElectricals.withUnsafeBufferPointer { named in
        points.withUnsafeBufferPointer { operating in
          deviceTreeCopyOperatingPointsWithElectricalVariant(
            blob, operating: operating, namedElectricals: named,
            variantName: "performance", into: selected)
        }
      })
    XCTAssertEqual(selectedCount, 3)
    XCTAssertEqual(selected[0].voltageMicrovolts, 700_000)
    XCTAssertEqual(selected[0].voltageCount, 3)
    XCTAssertEqual(selected[0].currentCount, 1)
    XCTAssertEqual(selected[0].statedMicrowatts, 35_000)
    XCTAssertEqual(selected[1].voltageMicrovolts, 800_000)
    XCTAssertEqual(selected[1].statedMicrowatts, 60_000)
    XCTAssertEqual(selected[2].voltageMicrovolts, 1_000_000)
    XCTAssertEqual(selected[2].currentCount, 1)
    XCTAssertEqual(selected[2].statedMicrowatts, 0)

    // The projected slice feeds the existing energy conversion, so a machine
    // that selects the variant does not charge the fallback voltage.
    let energy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: 3)
    defer { energy.deallocate() }
    let energyCount = try XCTUnwrap(
      deviceTreeOperatingPointEnergy(
        UnsafeBufferPointer(rebasing: selected[0..<3]),
        dynamicPowerCoefficient: 100, into: energy))
    XCTAssertEqual(energyCount, 3)
    XCTAssertEqual(energy[2].frequencyHz, 1_500_000_000)
    XCTAssertEqual(energy[2].powerMicrowatts, 150_000)

    let inPlace = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 3)
    defer { inPlace.deallocate() }
    for index in points.indices { inPlace.initializeElement(at: index, to: points[index]) }
    let inPlaceCount = try XCTUnwrap(
      decoded.namedElectricals.withUnsafeBufferPointer { named in
        deviceTreeCopyOperatingPointsWithElectricalVariant(
          blob,
          operating: UnsafeBufferPointer(start: inPlace.baseAddress, count: 3),
          namedElectricals: named, variantName: "performance", into: inPlace)
      })
    XCTAssertEqual(inPlaceCount, 3)
    XCTAssertEqual(inPlace[0].voltageMicrovolts, 700_000)
    XCTAssertEqual(inPlace[1].voltageMicrovolts, 800_000)
    XCTAssertEqual(inPlace[2].voltageMicrovolts, 1_000_000)

    let overlapping = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 4)
    defer { overlapping.deallocate() }
    for index in points.indices { overlapping.initializeElement(at: index, to: points[index]) }
    let overlappingBase = try XCTUnwrap(overlapping.baseAddress)
    let shiftedOutput = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>(
      start: overlappingBase.advanced(by: 1), count: 3)
    XCTAssertNil(
      decoded.namedElectricals.withUnsafeBufferPointer { named in
        deviceTreeCopyOperatingPointsWithElectricalVariant(
          blob,
          operating: UnsafeBufferPointer(start: overlapping.baseAddress, count: 3),
          namedElectricals: named, variantName: "performance", into: shiftedOutput)
      })

    let tooSmall = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 2)
    defer { tooSmall.deallocate() }
    XCTAssertNil(
      decoded.namedElectricals.withUnsafeBufferPointer { named in
        points.withUnsafeBufferPointer { operating in
          deviceTreeCopyOperatingPointsWithElectricalVariant(
            blob, operating: operating, namedElectricals: named,
            variantName: "performance", into: tooSmall)
        }
      })
    var invalidPoints = points
    invalidPoints[0].namedElectricalStart = decoded.namedElectricals.count + 1
    XCTAssertNil(
      decoded.namedElectricals.withUnsafeBufferPointer { named in
        invalidPoints.withUnsafeBufferPointer { operating in
          deviceTreeCopyOperatingPointsWithElectricalVariant(
            blob, operating: operating, namedElectricals: named,
            variantName: "performance", into: selected)
        }
      })
  }

  func testMalformedNamedElectricalEvidenceIsRejected() throws {
    func refusal(_ properties: [(String, TreeNode.Value)]) -> DeviceTreeOperatingPointFailure? {
      let root = machine(
        cpus: [cpu(0, table: [1])],
        before: [
          table("opp-table", handle: 1, [point(1_000_000_000, extra: properties)])
        ])
      return decode(flatten(root), hardwareIDs: [0]).failure
    }

    XCTAssertEqual(refusal([("opp-microvolt-", .cells([700_000]))]), .malformedTable)
    XCTAssertEqual(refusal([("opp-microvolt-performance", .cells([]))]), .malformedTable)
    XCTAssertEqual(refusal([("opp-microvolt-performance", .bytes([1, 2]))]), .malformedTable)
    XCTAssertEqual(
      refusal([("opp-microvolt-performance", .cells(Array(repeating: 1_000_000, count: 10)))]),
      .malformedTable)
    XCTAssertEqual(
      refusal([("opp-microamp-performance", .cells(Array(repeating: 1_000, count: 9)))]),
      .malformedTable)
    XCTAssertEqual(
      refusal([("opp-microwatt-performance", .cells(Array(repeating: 1_000, count: 9)))]),
      .malformedTable)
    XCTAssertEqual(
      refusal([
        ("opp-microvolt-performance", .cells([700_000])),
        ("opp-microvolt-performance", .cells([700_000])),
      ]),
      .malformedTable)

    let root = machine(
      cpus: [cpu(0, table: [1])],
      before: [
        table("opp-table", handle: 1, [
          point(
            1_000_000_000,
            extra: [("opp-microvolt-performance", .cells([700_000]))])
        ])
      ])
    XCTAssertEqual(
      decode(flatten(root), hardwareIDs: [0], namedElectricalCapacity: 0).failure, .capacity)
  }

  func testSuspendOperatingPointIsTheHighestMarkedFrequency() throws {
    let root = machine(
      cpus: [cpu(0, table: [1])],
      before: [
        table("opp-table", handle: 1, [
          point(1_000_000_000, microwatts: [50_000], suspend: true),
          point(2_000_000_000, microwatts: [90_000]),
          point(3_000_000_000, microwatts: [140_000], suspend: true),
        ])
      ])
    let decoded = try decode(root, hardwareIDs: [0]).get()
    let points = decoded.points(cpu: 0)
    XCTAssertEqual(points.map(\.suspend), [true, false, true])
    points.withUnsafeBufferPointer {
      XCTAssertEqual(deviceTreeSuspendOperatingPoint($0), 2)
    }

    var unordered = points
    unordered.swapAt(0, 2)
    unordered.withUnsafeBufferPointer {
      XCTAssertEqual(deviceTreeSuspendOperatingPoint($0), 0)
    }
    Array(points[0..<2]).withUnsafeBufferPointer {
      XCTAssertEqual(deviceTreeSuspendOperatingPoint($0), 0)
    }
    Array(points[1..<3]).withUnsafeBufferPointer {
      XCTAssertEqual(deviceTreeSuspendOperatingPoint($0), 1)
    }
    [DeviceTreeOperatingPoint]().withUnsafeBufferPointer {
      XCTAssertNil(deviceTreeSuspendOperatingPoint($0))
    }
  }

  func testSupportedHardwareEvidenceFiltersAVariantWithoutLosingOrder() throws {
    let root = machine(
      cpus: [cpu(0, table: [1], coefficient: 100)],
      before: [
        table("opp-table", handle: 1, [
          point(500_000_000, microvolts: [600_000], level: 1, supportedHardware: [1, 1]),
          point(1_000_000_000, microwatts: [70_000], level: 2, supportedHardware: [2, 1]),
          point(1_500_000_000, microwatts: [130_000], level: 3),
          point(2_000_000_000, level: 4),
        ])
      ])
    let blob = flatten(root)
    let decoded = try decode(blob, hardwareIDs: [0]).get()
    let operating = decoded.points(cpu: 0)
    XCTAssertEqual(operating.count, 4)
    XCTAssertEqual(operating[0].supportedHardwareCount, 2)
    XCTAssertEqual(operating[0].supportedHardwareCell(blob, at: 0), 1)
    XCTAssertEqual(operating[0].supportedHardwareCell(blob, at: 1), 1)
    XCTAssertNil(operating[0].supportedHardwareCell(blob, at: 2))
    XCTAssertEqual(operating[2].supportedHardwareCount, 0)

    var maskStorage = [UInt32(1), 1]
    let copied = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 4)
    defer { copied.deallocate() }
    let count = try XCTUnwrap(
      operating.withUnsafeBufferPointer { points in
        maskStorage.withUnsafeBufferPointer { masks in
          deviceTreeCopySupportedOperatingPoints(
            blob, operating: points, hardwareMasks: masks, hardwareLevels: 2, into: copied)
        }
      })
    XCTAssertEqual(count, 3)
    let supported = Array(copied[0..<count])
    XCTAssertEqual(supported.map(\.frequencyHz), [500_000_000, 1_500_000_000, 2_000_000_000])

    let controls = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(capacity: count)
    defer { controls.deallocate() }
    XCTAssertEqual(
      supported.withUnsafeBufferPointer { deviceTreeFrequencyControlPoints($0, into: controls) },
      count)
    XCTAssertEqual(Array(controls[0..<count]).map(\.control), [1, 3, 4])

    let energy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: count)
    defer { energy.deallocate() }
    let energyCount = try XCTUnwrap(
      supported.withUnsafeBufferPointer {
        deviceTreeOperatingPointEnergy($0, dynamicPowerCoefficient: 100, into: energy)
      })
    XCTAssertEqual(energyCount, 2)
    XCTAssertEqual(
      energy[0], try XCTUnwrap(CPUEnergyPoint(frequencyHz: 500_000_000, powerMicrowatts: 18_000)))
    XCTAssertEqual(
      energy[1], try XCTUnwrap(CPUEnergyPoint(frequencyHz: 1_500_000_000, powerMicrowatts: 130_000)))

    let directEnergy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: operating.count)
    defer { directEnergy.deallocate() }
    let directCount = try XCTUnwrap(
      operating.withUnsafeBufferPointer { points in
        maskStorage.withUnsafeBufferPointer { masks in
          deviceTreeSupportedOperatingPointEnergy(
            blob, operating: points, hardwareMasks: masks, hardwareLevels: 2,
            dynamicPowerCoefficient: 100, into: directEnergy)
        }
      })
    XCTAssertEqual(directCount, energyCount)
    XCTAssertEqual(Array(directEnergy[0..<directCount]), Array(energy[0..<energyCount]))

    let inPlace = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: operating.count)
    defer { inPlace.deallocate() }
    for index in 0..<operating.count {
      inPlace.initializeElement(at: index, to: operating[index])
    }
    let inPlaceInput = UnsafeBufferPointer(start: inPlace.baseAddress, count: operating.count)
    let inPlaceCount = try XCTUnwrap(
      maskStorage.withUnsafeBufferPointer { masks in
        deviceTreeCopySupportedOperatingPoints(
          blob, operating: inPlaceInput, hardwareMasks: masks, hardwareLevels: 2, into: inPlace)
      })
    XCTAssertEqual(inPlaceCount, count)
    XCTAssertEqual(
      Array(inPlace[0..<inPlaceCount]).map(\.frequencyHz),
      [500_000_000, 1_500_000_000, 2_000_000_000])

    let shortCopy = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 2)
    let shortEnergy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: 1)
    defer {
      shortCopy.deallocate()
      shortEnergy.deallocate()
    }
    var untouched = DeviceTreeOperatingPoint()
    untouched.frequencyHz = 12345
    shortCopy.initializeElement(at: 0, to: untouched)
    shortCopy.initializeElement(at: 1, to: untouched)
    maskStorage.withUnsafeBufferPointer { masks in
      XCTAssertNil(
        operating.withUnsafeBufferPointer { points in
          deviceTreeCopySupportedOperatingPoints(
            blob, operating: points, hardwareMasks: masks, hardwareLevels: 2, into: shortCopy)
        })
    }
    XCTAssertEqual(shortCopy[0].frequencyHz, 12345)
    XCTAssertEqual(shortCopy[1].frequencyHz, 12345)
    XCTAssertNil(
      supported.withUnsafeBufferPointer {
        deviceTreeOperatingPointEnergy($0, dynamicPowerCoefficient: 100, into: shortEnergy)
      })

    maskStorage = [4, 1]
    maskStorage.withUnsafeBufferPointer { masks in
      XCTAssertEqual(operating[0].supportsHardware(blob, masks: masks, levels: 2), false)
    }
    XCTAssertNil(
      operating[0].supportsHardware(
        blob, masks: UnsafeBufferPointer(start: nil, count: 0), levels: 0))
  }

  func testSupportedHardwareAcceptsTheBindingsFlattenedSubgroupCapacity() throws {
    let wide = machine(
      cpus: [cpu(0, table: [1])],
      before: [
        table("opp-table", handle: 1, [
          point(500_000_000, supportedHardware: Array(repeating: 1, count: 33)),
          point(1_000_000_000, supportedHardware: Array(repeating: 1, count: 128)),
          point(1_500_000_000, supportedHardware: Array(repeating: 1, count: 5)),
        ])
      ])
    let blob = flatten(wide)
    let decoded = try decode(blob, hardwareIDs: [0]).get()
    let points = decoded.points(cpu: 0)
    XCTAssertEqual(points.map(\.supportedHardwareCount), [33, 128, 5])
    XCTAssertEqual(points[0].supportedHardwareCell(blob, at: 32), 1)
    XCTAssertEqual(points[1].supportedHardwareCell(blob, at: 127), 1)
    [UInt32(1), 1, 1].withUnsafeBufferPointer { masks in
      XCTAssertEqual(points[0].supportsHardware(blob, masks: masks, levels: 3), true)
    }
    [UInt32(1), 1, 1, 1].withUnsafeBufferPointer { masks in
      XCTAssertEqual(points[1].supportsHardware(blob, masks: masks, levels: 4), true)
    }
    [UInt32(1)].withUnsafeBufferPointer { masks in
      // At one level those same 128 cells would be 128 subgroups, beyond the
      // binding's 32-subgroup limit.
      XCTAssertNil(points[1].supportsHardware(blob, masks: masks, levels: 1))
    }
    [UInt32(1), 1, 1, 1, 1].withUnsafeBufferPointer { masks in
      // Five hierarchy levels are outside the binding's four-level subgroup
      // shape even though the flattened cell count is divisible by five.
      XCTAssertNil(points[2].supportsHardware(blob, masks: masks, levels: 5))
    }
  }

  func testSupportedHardwareEnergyModelSharesOneFilteredSlice() throws {
    let root = machine(
      cpus: [
        cpu(0, table: [1], coefficient: 100),
        cpu(1, table: [1], coefficient: 100),
        cpu(2),
      ],
      before: [
        table("opp-table", handle: 1, [
          point(500_000_000, microvolts: [600_000], level: 1, supportedHardware: [1, 1]),
          point(1_000_000_000, microwatts: [70_000], level: 2, supportedHardware: [2, 1]),
          point(1_500_000_000, microwatts: [130_000], level: 3),
          point(2_000_000_000, level: 4),
        ])
      ])
    let blob = flatten(root)
    let decoded = try decode(blob, hardwareIDs: [0, 1, 2]).get()
    let maskStorage = [UInt32(1), 1]

    func build(
      energyCapacity: Int, cpuRows: [DeviceTreeCPUOperatingPoints]? = nil
    ) -> (count: Int?, energy: [CPUEnergyPoint], ranges: [CPUEnergyRange]) {
      let rows = cpuRows ?? decoded.cpus
      let memos = UnsafeMutableBufferPointer<DeviceTreeOperatingPointEnergyMemo>.allocate(
        capacity: decoded.tables.count)
      for index in 0..<decoded.tables.count {
        memos.initializeElement(at: index, to: DeviceTreeOperatingPointEnergyMemo())
      }
      let energy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: energyCapacity)
      let ranges = UnsafeMutableBufferPointer<CPUEnergyRange>.allocate(capacity: rows.count)
      defer {
        memos.deallocate()
        energy.deallocate()
        ranges.deallocate()
      }
      let count = maskStorage.withUnsafeBufferPointer { masks in
        decoded.tables.withUnsafeBufferPointer { tables in
          decoded.points.withUnsafeBufferPointer { points in
            rows.withUnsafeBufferPointer { cpus in
              deviceTreeSupportedOperatingPointEnergyModel(
                blob, tables: tables, points: points, cpus: cpus,
                hardwareMasks: masks, hardwareLevels: 2, memos: memos,
                energyPoints: energy, energyRanges: ranges)
            }
          }
        }
      }
      guard let count else { return (nil, [], []) }
      return (count, Array(energy[0..<count]), Array(ranges[0..<rows.count]))
    }

    let built = build(energyCapacity: 4)
    let model = try XCTUnwrap(built.count.map { ($0, built.energy, built.ranges) })
    XCTAssertEqual(model.0, 2)
    XCTAssertEqual(
      model.1,
      [
        try XCTUnwrap(CPUEnergyPoint(frequencyHz: 500_000_000, powerMicrowatts: 18_000)),
        try XCTUnwrap(CPUEnergyPoint(frequencyHz: 1_500_000_000, powerMicrowatts: 130_000)),
      ])
    XCTAssertEqual(model.2.map(\.start), [0, 0, 2])
    XCTAssertEqual(model.2.map(\.count), [2, 2, 0])
    model.1.withUnsafeBufferPointer { points in
      model.2.withUnsafeBufferPointer { ranges in
        XCTAssertTrue(CPUEnergyModelSet(points: points, ranges: ranges) != nil)
      }
    }

    var alternating = decoded.cpus
    alternating[1].dynamicPowerCoefficient = 200
    alternating.append(alternating[0])
    let coefficients = build(energyCapacity: 6, cpuRows: alternating)
    XCTAssertEqual(coefficients.count, 6)
    XCTAssertEqual(coefficients.ranges.map(\.start), [0, 2, 4, 4])
    XCTAssertEqual(coefficients.ranges.map(\.count), [2, 2, 0, 2])
    XCTAssertEqual(
      coefficients.energy.map(\.powerMicrowatts),
      [18_000, 130_000, 36_000, 130_000, 18_000, 130_000])

    XCTAssertNil(build(energyCapacity: 1).count)

    var reversed = decoded.points
    if reversed.count >= 2 { reversed.swapAt(0, 1) }
    let reversedEnergy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: reversed.count)
    defer { reversedEnergy.deallocate() }
    reversed.withUnsafeBufferPointer { points in
      maskStorage.withUnsafeBufferPointer { masks in
        XCTAssertNil(
          deviceTreeSupportedOperatingPointEnergy(
            blob, operating: points, hardwareMasks: masks, hardwareLevels: 2,
            dynamicPowerCoefficient: 100, into: reversedEnergy))
      }
    }
  }

  func testSupportedHardwareCPUProjectionCorrectsCapacityMaximum() throws {
    let root = machine(
      cpus: [
        cpu(0, table: [1], coefficient: 100, capacity: 2),
        cpu(1),
      ],
      before: [
        table("opp-table", handle: 1, [
          point(500_000_000, microvolts: [600_000], supportedHardware: [1, 1]),
          point(1_000_000_000),
          point(1_500_000_000, microwatts: [130_000], supportedHardware: [2, 1]),
        ])
      ])
    let blob = flatten(root)
    let decoded = try decode(blob, hardwareIDs: [0, 1]).get()
    let rows = UnsafeMutableBufferPointer<DeviceTreeCPUOperatingPoints>.allocate(
      capacity: decoded.cpus.count)
    let maximums = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: decoded.tables.count)
    maximums.initialize(repeating: 0)
    defer {
      rows.deallocate()
      maximums.deallocate()
    }
    let count = try XCTUnwrap(
      [UInt32(1), 1].withUnsafeBufferPointer { masks in
        decoded.tables.withUnsafeBufferPointer { tables in
          decoded.points.withUnsafeBufferPointer { points in
            decoded.cpus.withUnsafeBufferPointer { cpus in
              deviceTreeSupportedCPUOperatingPoints(
                blob, tables: tables, points: points, cpus: cpus,
                hardwareMasks: masks, hardwareLevels: 2,
                into: rows, scratchMaximums: maximums)
            }
          }
        }
      })
    XCTAssertEqual(count, 1)
    XCTAssertEqual(rows[0].maximumFrequencyHz, 1_000_000_000)
    XCTAssertEqual(rows[0].pointStart, decoded.cpus[0].pointStart)
    XCTAssertEqual(rows[0].dynamicPowerCoefficient, 100)
    XCTAssertEqual(
      rows[0].firmwareCapacity,
      CPUFirmwareCapacity.deviceTreeCapacity(
        capacityDmipsMHz: 2, maximumFrequencyHz: 1_000_000_000))
    XCTAssertEqual(rows[1].maximumFrequencyHz, 0)
    XCTAssertNil(rows[1].firmwareCapacity)

    XCTAssertNil(
      [UInt32(1)].withUnsafeBufferPointer { masks in
        decoded.tables.withUnsafeBufferPointer { tables in
          decoded.points.withUnsafeBufferPointer { points in
            decoded.cpus.withUnsafeBufferPointer { cpus in
              deviceTreeSupportedCPUOperatingPoints(
                blob, tables: tables, points: points, cpus: cpus,
                hardwareMasks: masks, hardwareLevels: 2,
                into: rows, scratchMaximums: maximums)
            }
          }
        }
      })
  }

  func testOperatingPointFrequencyCardinalityBoundary() throws {
    let widestClocks = TreeNode(
      "opp-wide",
      [
        ("opp-hz", .cells(Array(repeating: 1, count: 64))),
        ("opp-microwatt", .cells([5])),
      ])
    let root = machine(
      cpus: [cpu(0, table: [1])],
      before: [table("opp-table", handle: 1, [widestClocks])])
    let decoded = try decode(root, hardwareIDs: [0]).get()
    XCTAssertEqual(decoded.points(cpu: 0).map(\.frequencyHz), [0x1_0000_0001])
    XCTAssertEqual(decoded.power(cpu: 0, hz: 0x1_0000_0001), 5)

    let tooManyClocks = TreeNode(
      "opp-too-wide", [("opp-hz", .cells(Array(repeating: 1, count: 66)))])
    let malformed = machine(
      cpus: [cpu(0, table: [1])],
      before: [table("opp-table", handle: 1, [tooManyClocks])])
    XCTAssertEqual(decode(malformed, hardwareIDs: [0]).failure, .malformedTable)
  }

  func testMalformedSupportedHardwareEvidenceFailsClosed() throws {
    func refusal(_ properties: [(String, TreeNode.Value)]) -> DeviceTreeOperatingPointFailure? {
      let malformed = TreeNode("opp-bad", [("opp-hz", hz(1_000_000))] + properties)
      let root = machine(
        cpus: [cpu(0, table: [1])], before: [table("opp-table", handle: 1, [malformed])])
      guard case .failure(let failure) = decode(root, hardwareIDs: [0]) else { return nil }
      return failure
    }
    XCTAssertEqual(refusal([("opp-supported-hw", .cells([]))]), .malformedTable)
    XCTAssertEqual(refusal([("opp-supported-hw", .cells(Array(repeating: 1, count: 129)))]), .malformedTable)
    XCTAssertEqual(
      refusal([
        ("opp-supported-hw", .cells([1])), ("opp-supported-hw", .cells([1])),
      ]), .malformedTable)
  }

  /// Parity with the scheduler's exact form of the binding's dynamic power:
  /// a point without stated power costs coefficient × V² × f.
  func testPowerIsTheStatedOneOtherwiseTheDynamicModel() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    for index in 0..<3 {
      let expected = try XCTUnwrap(
        deviceTreeDynamicPowerMicrowatts(
          dynamicPowerCoefficient: littleCoefficient, voltageMicrovolts: littleVolts[index],
          frequencyHz: littleHz[index]))
      XCTAssertEqual(decoded.power(cpu: 2, hz: littleHz[index]), expected)
    }
    // 100 µW/MHz/V² at 0.9 V and 1,800 MHz.
    XCTAssertEqual(decoded.power(cpu: 0, hz: littleHz[2]), 145_800)
    // Stated power is used as stated, whatever the coefficient would give.
    for index in 0..<4 {
      XCTAssertEqual(decoded.power(cpu: 5, hz: bigHz[index]), bigWatts[index])
    }
    // A frequency no point states has no power.
    XCTAssertNil(decoded.power(cpu: 0, hz: bigHz[0]))
    XCTAssertNil(decoded.power(cpu: 4, hz: 1_000_000_000))
  }

  func testCPUsOfOneTableShareOneEnergySlice() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    XCTAssertEqual(decoded.counts.energyPointCount, 3 + 4)
    XCTAssertEqual(Set(decoded.ranges[0..<4].map(\.start)).count, 1)
    XCTAssertEqual(Set(decoded.ranges[4..<8].map(\.start)).count, 1)
    XCTAssertNotEqual(decoded.ranges[0].start, decoded.ranges[4].start)
  }

  func testCPUsOfOneTableWithDifferentCoefficientsHaveTheirOwnPower() throws {
    let root = machine(
      cpus: [
        cpu(0, table: [1], coefficient: 100), cpu(1, table: [1], coefficient: 300),
        cpu(2, table: [2], coefficient: 100), cpu(3, table: [2], coefficient: 300),
      ],
      before: [
        table("opp-table-0", handle: 1, [point(1_000_000_000, microvolts: [1_000_000])]),
        table("opp-table-1", handle: 2, [point(1_000_000_000, microwatts: [77])]),
      ])
    let decoded = try decode(root, hardwareIDs: [0, 1, 2, 3]).get()
    XCTAssertEqual(decoded.power(cpu: 0, hz: 1_000_000_000), 100_000)
    XCTAssertEqual(decoded.power(cpu: 1, hz: 1_000_000_000), 300_000)
    // Where every point states its power the coefficient plays no part.
    XCTAssertEqual(decoded.power(cpu: 2, hz: 1_000_000_000), 77)
    XCTAssertEqual(decoded.ranges[2], decoded.ranges[3])
  }

  func testAPointWithoutPowerIsUnmodelled() throws {
    let root = machine(
      cpus: [cpu(0, table: [1], coefficient: 200), cpu(1, table: [1])],
      before: [
        table("opp-table", handle: 1, [
          point(500_000_000, microwatts: [40_000]),
          // Two supplies: no single voltage to square.
          point(1_000_000_000, microvolts: [800_000, 900_000]),
          point(1_500_000_000, microvolts: [1_000_000]),
          // Power on two supplies is their sum.
          point(2_000_000_000, microwatts: [300_000, 50_000]),
        ])
      ])
    let decoded = try decode(root, hardwareIDs: [0, 1]).get()
    XCTAssertEqual(decoded.power(cpu: 0, hz: 500_000_000), 40_000)
    XCTAssertNil(decoded.power(cpu: 0, hz: 1_000_000_000))
    XCTAssertEqual(decoded.power(cpu: 0, hz: 1_500_000_000), 300_000)
    XCTAssertEqual(decoded.power(cpu: 0, hz: 2_000_000_000), 350_000)
    // Without a coefficient only stated power is known.
    XCTAssertEqual(decoded.power(cpu: 1, hz: 500_000_000), 40_000)
    XCTAssertNil(decoded.power(cpu: 1, hz: 1_500_000_000))
    XCTAssertEqual(decoded.power(cpu: 1, hz: 2_000_000_000), 350_000)
    // The points themselves are all there for the frequency choice.
    XCTAssertEqual(decoded.points(cpu: 1).count, 4)
  }

  func testOperatingPointElectricalEvidencePreservesSupplyCellsAndRanges() throws {
    let root = machine(
      cpus: [cpu(0, table: [1], coefficient: 200)],
      before: [
        table("opp-table", handle: 1, [
          point(500_000_000, microvolts: [600_000], microamps: [8_000]),
          point(
            1_000_000_000, microvolts: [800_000, 900_000], microamps: [12_000, 0],
            microwatts: [30_000, 0]),
          point(1_500_000_000, microvolts: [1_000_000, 900_000, 1_100_000]),
          point(2_000_000_000, microvolts: [1_000_000, 1_100_000, 900_000]),
          point(2_500_000_000, microwatts: [0, 0]),
        ])
      ])
    let blob = flatten(root)
    let decoded = try decode(blob, hardwareIDs: [0]).get()
    let points = decoded.points(cpu: 0)
    XCTAssertEqual(points.count, 5)

    XCTAssertEqual(points[0].voltageCount, 1)
    XCTAssertEqual(points[0].voltageMicrovolts, 600_000)
    XCTAssertEqual(points[0].voltageCell(blob, at: 0), 600_000)
    XCTAssertNil(points[0].voltageCell(blob, at: 1))
    let single = points[0].voltage(blob, supply: 0, supplyCount: 1)
    XCTAssertEqual(single?.target, 600_000)
    XCTAssertEqual(single?.minimum, 600_000)
    XCTAssertEqual(single?.maximum, 600_000)

    XCTAssertEqual(points[1].voltageCount, 2)
    XCTAssertEqual(points[1].voltageMicrovolts, 0)
    XCTAssertEqual(points[1].voltageCell(blob, at: 0), 800_000)
    XCTAssertEqual(points[1].voltageCell(blob, at: 1), 900_000)
    XCTAssertNil(points[1].voltage(blob, supply: 0, supplyCount: 1))
    let firstSupply = points[1].voltage(blob, supply: 0, supplyCount: 2)
    let secondSupply = points[1].voltage(blob, supply: 1, supplyCount: 2)
    XCTAssertEqual(firstSupply?.target, 800_000)
    XCTAssertEqual(secondSupply?.target, 900_000)
    XCTAssertEqual(secondSupply?.minimum, 900_000)

    XCTAssertEqual(points[0].currentCount, 1)
    XCTAssertEqual(points[0].currentCell(blob, at: 0), 8_000)
    XCTAssertEqual(points[0].currentMicroamps(blob, supply: 0, supplyCount: 1), 8_000)
    XCTAssertNil(points[0].currentMicroamps(blob, supply: 0, supplyCount: 2))
    XCTAssertEqual(points[1].currentCount, 2)
    XCTAssertEqual(points[1].currentMicroamps(blob, supply: 0, supplyCount: 2), 12_000)
    // Zero is the binding's explicit regulator-current-not-required marker.
    XCTAssertEqual(points[1].currentMicroamps(blob, supply: 1, supplyCount: 2), 0)
    XCTAssertNil(points[2].currentMicroamps(blob, supply: 0, supplyCount: 1))
    XCTAssertEqual(points[1].powerCount, 2)
    XCTAssertEqual(points[1].statedMicrowatts, 30_000)
    XCTAssertEqual(points[1].powerCell(blob, at: 0), 30_000)
    XCTAssertEqual(points[1].powerMicrowatts(blob, supply: 0, supplyCount: 2), 30_000)
    XCTAssertEqual(points[1].powerMicrowatts(blob, supply: 1, supplyCount: 2), 0)
    XCTAssertNil(points[1].powerMicrowatts(blob, supply: 0, supplyCount: 1))
    XCTAssertNil(points[2].powerMicrowatts(blob, supply: 0, supplyCount: 1))

    XCTAssertEqual(points[2].voltageCount, 3)
    XCTAssertEqual(points[2].voltageMicrovolts, 1_000_000)
    let triplet = points[2].voltage(blob, supply: 0, supplyCount: 1)
    XCTAssertEqual(triplet?.target, 1_000_000)
    XCTAssertEqual(triplet?.minimum, 900_000)
    XCTAssertEqual(triplet?.maximum, 1_100_000)

    // Range consistency depends on whether the flattened cells are targets or
    // triplets, so it is enforced when composition supplies that cardinality.
    XCTAssertNil(points[3].voltage(blob, supply: 0, supplyCount: 1))
    XCTAssertEqual(points[3].voltageCell(blob, at: 0), 1_000_000)
    XCTAssertEqual(points[3].voltageCell(blob, at: 2), 900_000)

    // All-zero power is valid exact evidence that none of the supplies needs
    // a power value; it simply supplies no stated total to the energy model.
    XCTAssertEqual(points[4].powerCount, 2)
    XCTAssertEqual(points[4].statedMicrowatts, 0)
    XCTAssertEqual(points[4].powerMicrowatts(blob, supply: 0, supplyCount: 2), 0)
    XCTAssertEqual(points[4].powerMicrowatts(blob, supply: 1, supplyCount: 2), 0)
  }

  func testACPUWithoutATableHasNoPointsAndNoModel() throws {
    let root = machine(
      cpus: [cpu(0, table: [1], coefficient: 1), cpu(1, capacity: 512)],
      before: [table("opp-table", handle: 1, [point(1_000_000, microwatts: [5])])])
    let decoded = try decode(root, hardwareIDs: [0, 1]).get()
    XCTAssertEqual(decoded.cpus[1].table, -1)
    XCTAssertEqual(decoded.points(cpu: 1).count, 0)
    XCTAssertEqual(decoded.energy(cpu: 1).count, 0)
    XCTAssertNil(decoded.power(cpu: 1, hz: 1_000_000))
    XCTAssertNil(decoded.cpus[1].firmwareCapacity)
    XCTAssertEqual(decoded.power(cpu: 0, hz: 1_000_000), 5)

    // A tree with no tables at all is a machine without frequency scaling.
    let plain = try decode(machine(cpus: [cpu(0), cpu(1)]), hardwareIDs: [0, 1]).get()
    XCTAssertEqual(plain.counts.tableCount, 0)
    XCTAssertEqual(plain.counts.energyPointCount, 0)
    XCTAssertNil(plain.power(cpu: 0, hz: 1_000_000))
  }

  func testADisabledPointIsNoPointAndATableNothingNamesIsNoTable() throws {
    let root = machine(
      cpus: [cpu(0, table: [1])],
      before: [
        table("opp-table", handle: 1, [
          point(1_000_000, microwatts: [5]),
          point(2_000_000, microwatts: [9], status: "disabled"),
          point(3_000_000, microwatts: [14], status: "okay"),
        ]),
        table("opp-table-anonymous", handle: nil, [point(7_000_000, microwatts: [1])]),
        table("opp-table-empty", handle: 2, []),
      ])
    let decoded = try decode(root, hardwareIDs: [0]).get()
    XCTAssertEqual(decoded.points(cpu: 0).map(\.frequencyHz), [1_000_000, 3_000_000])
    XCTAssertNil(decoded.power(cpu: 0, hz: 2_000_000))
    XCTAssertEqual(decoded.counts.tableCount, 2)
    XCTAssertEqual(decoded.counts.pointCount, 2)
  }

  func testCPUsTheKernelDoesNotRunArePassedOver() throws {
    let root = machine(
      cpus: [
        cpu(0, table: [1]), cpu(1, table: [99]), cpu(2, table: [1], status: "disabled"),
        cpu(3, table: [1]),
      ],
      before: [table("opp-table", handle: 1, [point(1_000_000, microwatts: [5])])])
    let decoded = try decode(root, hardwareIDs: [0, 3]).get()
    XCTAssertEqual(decoded.counts.cpuCount, 2)
    XCTAssertEqual(decoded.power(cpu: 1, hz: 1_000_000), 5)
  }

  func testAKernelCPUWithoutANodeOrOutOfOrderIsRefused() {
    let root = machine(
      cpus: [cpu(0), cpu(1)],
      before: [table("opp-table", handle: 1, [point(1_000_000, microwatts: [5])])])
    XCTAssertEqual(decode(root, hardwareIDs: [0, 1, 2]).failure, .processors)
    XCTAssertEqual(decode(root, hardwareIDs: [1, 0]).failure, .processors)
  }

  func testMalformedFirmwareIsRefusedNotGuessed() {
    func refused(
      _ points: [TreeNode], cpus: [TreeNode] = [cpu(0, table: [1])],
      more: [TreeNode] = [], _ expected: DeviceTreeOperatingPointFailure,
      line: UInt = #line
    ) {
      let root = machine(cpus: cpus, before: [table("opp-table", handle: 1, points)] + more)
      XCTAssertEqual(decode(root, hardwareIDs: [0]).failure, expected, line: line)
    }
    let good = point(1_000_000, microwatts: [5])
    // One frequency twice.
    refused([good, point(1_000_000, microwatts: [6])], .malformedTable)
    // A rate that is not 64 bits, or is zero.
    refused([TreeNode("opp-1", [("opp-hz", .cells([1_000_000]))])], .malformedTable)
    refused([point(0, microwatts: [5])], .malformedTable)
    // A node with no rate (a performance-level table).
    refused([TreeNode("opp-1", [("opp-level", .cells([3]))])], .malformedTable)
    // A performance level is exactly one cell, stated once.
    refused(
      [TreeNode("opp-1", [("opp-hz", hz(1_000_000)), ("opp-level", .cells([1, 2]))])],
      .malformedTable)
    refused(
      [TreeNode("opp-1", [
        ("opp-hz", hz(1_000_000)), ("opp-level", .cells([1])), ("opp-level", .cells([1])),
      ])], .malformedTable)
    // Zero or ragged voltage values.
    refused([point(1_000_000, microvolts: [0])], .malformedTable)
    refused(
      [TreeNode("opp-1", [("opp-hz", hz(1_000_000)), ("opp-microvolt", .bytes([1, 2]))])],
      .malformedTable)
    refused([point(1_000_000, microvolts: Array(repeating: 1_000_000, count: 10))], .malformedTable)
    refused([point(1_000_000, microvolts: Array(repeating: 1_000_000, count: 25))], .malformedTable)
    refused([point(1_000_000, microamps: [])], .malformedTable)
    refused([point(1_000_000, microamps: Array(repeating: 1_000, count: 9))], .malformedTable)
    refused([point(1_000_000, microwatts: Array(repeating: 1_000, count: 9))], .malformedTable)
    refused(
      [TreeNode("opp-1", [
        ("opp-hz", hz(1_000_000)), ("opp-microamp", .cells([1])), ("opp-microamp", .cells([1])),
      ])], .malformedTable)
    // Power that overflows what the model holds.
    refused([point(1_000_000, microwatts: [.max, 1])], .malformedTable)
    // The table-sharing boolean is presence-only and stated once.
    let malformedShared: [[(String, TreeNode.Value)]] = [
      [("opp-shared", .cells([1]))],
      [("opp-shared", .empty), ("opp-shared", .empty)],
    ]
    for properties in malformedShared {
      var badTableProperties: [(String, TreeNode.Value)] = [
        ("compatible", .text("operating-points-v2")), ("phandle", .cells([1])),
      ]
      badTableProperties.append(contentsOf: properties)
      let badTable = TreeNode("opp-table", badTableProperties, [good])
      let root = machine(cpus: [cpu(0, table: [1])], before: [badTable])
      XCTAssertEqual(decode(root, hardwareIDs: [0]).failure, .malformedTable)
    }
    // Two tables under one handle.
    refused([good], more: [table("opp-table-twin", handle: 1, [good])], .malformedTable)
    // A CPU naming no table of the tree, or more than one.
    refused([good], cpus: [cpu(0, table: [2])], .unknownTable)
    refused(
      [good], cpus: [cpu(0, table: [1, 2])], more: [table("opp-table-b", handle: 2, [good])],
      .unknownTable)
    // A coefficient or capacity of zero.
    refused([good], cpus: [cpu(0, table: [1], coefficient: 0)], .malformedTree)
    refused([good], cpus: [cpu(0, table: [1], capacity: 0)], .malformedTree)
  }

  func testATruncatedOrForeignBlobIsRefused() throws {
    let blob = flatten(phone())
    XCTAssertEqual(
      decode(TreeBlob(bytes: Array(blob.bytes.prefix(blob.bytes.count / 2))),
        hardwareIDs: phoneIDs).failure, .malformedTree)
    XCTAssertEqual(
      decode(TreeBlob(bytes: [UInt8](repeating: 0x5a, count: 256)), hardwareIDs: phoneIDs)
        .failure, .malformedTree)
    let noCPUs = TreeNode("", [], [table("opp-table", handle: 1, [])])
    XCTAssertEqual(decode(noCPUs, hardwareIDs: [0]).failure, .malformedTree)
  }

  func testStorageTooSmallIsRefused() {
    let blob = flatten(phone())
    XCTAssertEqual(decode(blob, hardwareIDs: phoneIDs, tableCapacity: 1).failure, .capacity)
    XCTAssertEqual(decode(blob, hardwareIDs: phoneIDs, pointCapacity: 6).failure, .capacity)
    XCTAssertEqual(decode(blob, hardwareIDs: phoneIDs, energyCapacity: 6).failure, .capacity)
    XCTAssertNil(
      decode(blob, hardwareIDs: phoneIDs, tableCapacity: 2, pointCapacity: 7, energyCapacity: 7)
        .failure)
  }

  func testOperatingLevelsBecomeActuatorControlPoints() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    let operating = decoded.points(cpu: 0)
    let built = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(
      capacity: operating.count)
    defer { built.deallocate() }
    let written = operating.withUnsafeBufferPointer {
      deviceTreeFrequencyControlPoints($0, into: built)
    }
    XCTAssertEqual(
      (0..<(written ?? 0)).map { built[$0] },
      operating.enumerated().map { index, point in
        FrequencyControlPoint(
          hz: point.frequencyHz, control: UInt64(index + 1),
          transitionNanoseconds: UInt64(point.transitionLatencyNS))
      })
  }

  func testFrequencyControlPointsRefuseAMissingLevelBeforeWriting() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    var operating = decoded.points(cpu: 0)
    operating[1].performanceLevel = nil
    let built = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(
      capacity: operating.count)
    built.initialize(
      repeating: FrequencyControlPoint(hz: .max, control: .max, transitionNanoseconds: .max))
    defer {
      built.deinitialize()
      built.deallocate()
    }
    let written = operating.withUnsafeBufferPointer {
      deviceTreeFrequencyControlPoints($0, into: built)
    }
    XCTAssertEqual(
      [written == nil, built[0].hz == .max, built[operating.count - 1].hz == .max],
      [true, true, true])
  }

  func testFrequencyControlPointConversionCostIsLinear() throws {
    func nanosecondsPerPoint(_ count: Int) -> Double {
      var operating = [DeviceTreeOperatingPoint](repeating: DeviceTreeOperatingPoint(), count: count)
      for index in operating.indices {
        operating[index].frequencyHz = UInt64(index + 1) * 1_000_000
        operating[index].performanceLevel = UInt32(index + 1)
      }
      let built = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(capacity: count)
      defer { built.deallocate() }
      var best = Double.infinity
      for _ in 0..<8 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let written = operating.withUnsafeBufferPointer {
          deviceTreeFrequencyControlPoints($0, into: built)
        }
        clock_gettime(CLOCK_MONOTONIC, &end)
        guard written == count else { return .infinity }
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = nanosecondsPerPoint(256)
    let large = nanosecondsPerPoint(4_096)
    print("devicetree frequency control conversion: \(small) ns/point at 256, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 1) * 4)
  }

  /// The decoded tables are what the scheduler's firmware model takes: the
  /// performance cores are the machine's reference capacity, the efficiency
  /// cores a fraction of it, and every CPU's points become frequency points
  /// whose capacity rises with frequency.
  func testTheDecodedTablesDriveTheSchedulersCapacityAndFrequencyModels() throws {
    let decoded = try decode(phone(), hardwareIDs: phoneIDs).get()
    let evidence = try decoded.cpus.map { try XCTUnwrap($0.firmwareCapacity) }
    var models = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 8)
    XCTAssertTrue(
      evidence.withUnsafeBufferPointer { evidence in
        models.withUnsafeMutableBufferPointer { buildCPUCapacityModels(evidence, into: $0) }
      })
    XCTAssertEqual(models[4].capacityPpb, 1_000_000_000)
    // 400 DMIPS/MHz at 1.8 GHz against 1,024 at 3 GHz.
    XCTAssertEqual(
      models[0].capacityPpb, UInt32(400 * 1_800 * 1_000_000_000 / (1_024 * 3_000)))

    for cpu in [0, 4] {
      let energy = decoded.energy(cpu: cpu)
      let built = UnsafeMutableBufferPointer<CPUFirmwarePowerState>.allocate(
        capacity: energy.count)
      defer { built.deallocate() }
      XCTAssertEqual(
        energy.withUnsafeBufferPointer { deviceTreeSchedulerPowerStates($0, into: built) },
        energy.count)
      var frequency = [FrequencyPoint](
        repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0), count: energy.count)
      XCTAssertTrue(
        frequency.withUnsafeMutableBufferPointer {
          buildCPUFrequencyModel(
            cpuCapacityPpb: models[cpu].capacityPpb, states: UnsafeBufferPointer(built), into: $0)
        })
      XCTAssertEqual(frequency.map(\.hz), energy.map(\.frequencyHz))
      XCTAssertEqual(frequency.last?.capacity, 1_000_000_000)
      XCTAssertEqual(frequency.map(\.capacity), frequency.map(\.capacity).sorted())
      XCTAssertNotNil(
        buildCPUStaticEnergyModel(
          cpuCapacityPpb: models[cpu].capacityPpb, states: UnsafeBufferPointer(built)))
    }

    // Storage too small for the states writes nothing.
    let short = UnsafeMutableBufferPointer<CPUFirmwarePowerState>.allocate(capacity: 1)
    defer { short.deallocate() }
    XCTAssertNil(
      decoded.energy(cpu: 4).withUnsafeBufferPointer {
        deviceTreeSchedulerPowerStates($0, into: short)
      })
  }

  /// Decoding reads the tree twice whatever the number of CPUs, and a CPU
  /// costs its own node: 4,096 CPUs take about 256 times as long as 16.
  func testDecodeScalesWithTheTreeNotWithCPUsSquared() throws {
    func nanosecondsPerCPU(_ count: Int) throws -> Double {
      let ids = (0..<count).map(UInt64.init)
      let root = machine(
        cpus: ids.map { cpu($0, table: [$0 % 2 == 0 ? 1 : 2], coefficient: 100, capacity: 500) },
        before: [
          table("opp-table-0", handle: 1, (1...16).map {
            point(UInt64($0) * 100_000_000, microvolts: [600_000 + UInt32($0) * 10_000])
          })
        ],
        after: [
          table("opp-table-1", handle: 2, (1...16).map {
            point(UInt64($0) * 150_000_000, microwatts: [UInt32($0) * 10_000])
          })
        ])
      let blob = flatten(root)
      let tables = UnsafeMutableBufferPointer<DeviceTreeOperatingTable>.allocate(capacity: 2)
      let points = UnsafeMutableBufferPointer<DeviceTreeOperatingPoint>.allocate(capacity: 32)
      let cpus = UnsafeMutableBufferPointer<DeviceTreeCPUOperatingPoints>.allocate(
        capacity: count)
      let energy = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: 32)
      let ranges = UnsafeMutableBufferPointer<CPUEnergyRange>.allocate(capacity: count)
      defer {
        tables.deallocate()
        points.deallocate()
        cpus.deallocate()
        energy.deallocate()
        ranges.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = ids.withUnsafeBufferPointer {
          deviceTreeOperatingPoints(
            blob, hardwareIDs: $0, tables: tables, points: points, cpus: cpus,
            energyPoints: energy, energyRanges: ranges)
        }
        clock_gettime(CLOCK_MONOTONIC, &end)
        let read = try result.get()
        XCTAssertEqual(read.cpuCount, count)
        // Two energy slices however many CPUs share them.
        XCTAssertEqual(read.energyPointCount, 32)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerCPU(16)
    let large = try nanosecondsPerCPU(4_096)
    print("devicetree operating points: \(small) ns/CPU at 16, \(large) ns/CPU at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }

  /// A machine whose every CPU has its own table, listed in the tree in the
  /// opposite order to the CPUs.
  private func ownTables(_ count: Int) -> (TreeBlob, [UInt64]) {
    let ids = (0..<count).map(UInt64.init)
    let root = machine(
      cpus: ids.map { cpu($0, table: [UInt32($0) + 1]) },
      before: ids.reversed().map {
        table("opp-table-\($0)", handle: UInt32($0) + 1, [
          point(($0 + 1) * 2_000_000, microwatts: [UInt32($0) + 7]),
          point(($0 + 1) * 1_000_000, microwatts: [UInt32($0) + 3]),
        ])
      })
    return (flatten(root), ids)
  }

  func testEveryCPUFindsItsOwnTableWhateverOrderTheTablesComeIn() throws {
    let (blob, ids) = ownTables(48)
    let decoded = try decode(
      blob, hardwareIDs: ids, tableCapacity: 48, pointCapacity: 96, energyCapacity: 96
    ).get()
    for index in ids.indices {
      let id = ids[index]
      XCTAssertEqual(decoded.tables[decoded.cpus[index].table].handle, UInt32(id) + 1)
      XCTAssertEqual(
        decoded.points(cpu: index).map(\.frequencyHz), [(id + 1) * 1_000_000, (id + 1) * 2_000_000])
      XCTAssertEqual(decoded.power(cpu: index, hz: (id + 1) * 2_000_000), UInt32(id) + 7)
    }
    for index in decoded.tables.indices.dropFirst() {
      XCTAssertLessThan(decoded.tables[index - 1].handle, decoded.tables[index].handle)
    }
  }

  func testATableForEveryCPUScalesWithTheTreeToo() throws {
    func nanosecondsPerCPU(_ count: Int) throws -> Double {
      let (blob, ids) = ownTables(count)
      var best = Double.infinity
      for _ in 0..<3 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = decode(
          blob, hardwareIDs: ids, tableCapacity: count, pointCapacity: count * 2,
          energyCapacity: count * 2)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try result.get().counts.tableCount, count)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try nanosecondsPerCPU(64)
    let large = try nanosecondsPerCPU(8_192)
    print("devicetree operating points, own tables: \(small) ns/CPU at 64, \(large) ns/CPU at 8,192")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
