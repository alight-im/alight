import KCore
import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import XCTest

struct Table: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A machine with no hardware behind its firmware: regions read zero.
struct Host: AcpiHost {
  mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64? { 0 }
  mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool { true }
  mutating func stall(microseconds: UInt64) {}
  mutating func sleep(milliseconds: UInt64) {}
  mutating func timer() -> UInt64 { 0 }
  mutating func notify(_ node: AcpiNodeID, _ value: UInt64) {}
  mutating func supportsInterface(_ name: [UInt8]) -> Bool { false }
  mutating func globalLock(acquire: Bool) -> Bool { true }
  mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool { true }
}

typealias Firmware = AcpiInterpreter<Host>

func loaded(_ tables: [UInt8]..., file: StaticString = #filePath, line: UInt = #line) -> Firmware {
  var acpi = Firmware(host: Host())
  for table in tables {
    XCTAssertNil(acpi.load(Table(bytes: table)), file: file, line: line)
  }
  return acpi
}

/// The tables a read gave, copied out of the pinned storage.
struct Decoded: Equatable {
  var tables: AcpiIdleTables
  var states: [CPUIdleState]
  var ranges: [CPUIdleRange]

  func states(cpu: Int) -> [CPUIdleState] {
    Array(states[ranges[cpu].start..<ranges[cpu].start + ranges[cpu].count])
  }
}

func idle(
  _ acpi: inout Firmware, _ platform: AcpiIdlePlatform, uids: [UInt64], stateCapacity: Int = 32,
  rangeCapacity: Int? = nil
) -> Result<Decoded, AcpiIdleFailure> {
  let states = UnsafeMutableBufferPointer<CPUIdleState>.allocate(capacity: stateCapacity)
  let ranges = UnsafeMutableBufferPointer<CPUIdleRange>.allocate(
    capacity: rangeCapacity ?? max(uids.count, 1))
  defer {
    states.deallocate()
    ranges.deallocate()
  }
  return acpiIdleStates(
    &acpi, platform: platform, processorUIDs: uids, states: states, ranges: ranges
  ).map {
    Decoded(
      tables: $0, states: Array(states[0..<$0.stateCount]), ranges: Array(ranges[0..<$0.cpuCount]))
  }
}

extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}

/// An AML package length before `body`: it counts its own bytes (ACPI 6.5
/// §20.2.4).
private func package(_ body: [UInt8]) -> [UInt8] {
  if body.count + 1 < 64 { return [UInt8(body.count + 1)] + body }
  for extra in 1...3 {
    let length = body.count + 1 + extra
    guard length < 1 << (4 + 8 * extra) else { continue }
    var lead = [UInt8(extra << 6 | length & 0xf)]
    for byte in 0..<extra { lead.append(UInt8(length >> (4 + 8 * byte) & 0xff)) }
    return lead + body
  }
  fatalError("package too large")
}

/// A definition block whose one scope `scope` (a four-character name under
/// the root) holds `objects`.
private func definitionBlock(scope: String, _ objects: [UInt8]) -> [UInt8] {
  let scope = [0x10] + package([0x5c] + Array(scope.utf8) + objects)
  var table = Array("SSDT".utf8)
  let length = UInt32(36 + scope.count)
  table += (0..<4).map { UInt8(length >> (8 * $0) & 0xff) }
  table += [2, 0] + Array("TARWIN".utf8) + Array("PWRBENCH".utf8) + [1, 0, 0, 0]
  table += Array("TWIN".utf8) + [1, 0, 0, 0]
  table += scope
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

private func numberedName(_ lead: UInt8, _ position: Int) -> [UInt8] {
  let digits = Array("0123456789ABCDEF".utf8)
  return [lead, digits[position >> 8 & 0xf], digits[position >> 4 & 0xf], digits[position & 0xf]]
}

private func dword(_ name: String, _ value: UInt32) -> [UInt8] {
  [0x08] + Array(name.utf8) + [0x0c] + (0..<4).map { UInt8(value >> (8 * $0) & 0xff) }
}

/// A definition block of `count` processor devices under `\_SB`, each with
/// `_UID` `firstUID` plus its position and an `_LPI` method returning the
/// object at `paths[position % paths.count]` (absolute, four-character
/// segments). The benchmark's machines are too large to keep as fixtures.
func processorBlock(count: Int, firstUID: UInt32, returning paths: [[String]]) -> [UInt8] {
  var devices: [UInt8] = []
  for position in 0..<count {
    var body = numberedName(0x43, position)
    body += [0x08] + Array("_HID".utf8) + [0x0d] + Array("ACPI0007".utf8) + [0]
    body += dword("_UID", firstUID + UInt32(position))
    let path = paths[position % paths.count]
    var method = Array("_LPI".utf8) + [0x00, 0xa4, 0x5c, 0x2f, UInt8(path.count)]
    for segment in path { method += Array(segment.utf8) }
    body += [0x14] + package(method)
    devices += [0x5b, 0x82] + package(body)
  }
  return definitionBlock(scope: "_SB_", devices)
}

/// A definition block of `count` thermal zones under `\_TZ`, each with a
/// temperature, a critical, a hot and a passive trip and a polling period.
func thermalZoneBlock(count: Int) -> [UInt8] {
  var zones: [UInt8] = []
  for position in 0..<count {
    var body = numberedName(0x54, position)
    body += dword("_TMP", 3_032) + dword("_CRT", 3_782) + dword("_HOT", 3_682)
    body += dword("_PSV", 3_532) + dword("_TZP", 50)
    zones += [0x5b, 0x85] + package(body)
  }
  return definitionBlock(scope: "_TZ_", zones)
}

/// The performance tables a read gave, copied out of the pinned storage.
struct DecodedPerformance: Equatable {
  var tables: AcpiPerformanceTables
  var states: [AcpiPerformanceState]
  var cpus: [AcpiCPUPerformance]
  var energyPoints: [CPUEnergyPoint]
  var energyRanges: [CPUEnergyRange]

  func states(cpu: Int) -> [AcpiPerformanceState] {
    Array(states[cpus[cpu].stateStart..<cpus[cpu].stateStart + cpus[cpu].stateCount])
  }
  func energy(cpu: Int) -> [CPUEnergyPoint] {
    Array(energyPoints[energyRanges[cpu].start..<energyRanges[cpu].start + energyRanges[cpu].count])
  }
}

func performance(
  _ acpi: inout Firmware, uids: [UInt64], stateCapacity: Int = 32, energyCapacity: Int = 32,
  cpuCapacity: Int? = nil
) -> Result<DecodedPerformance, AcpiPerformanceFailure> {
  let states = UnsafeMutableBufferPointer<AcpiPerformanceState>.allocate(capacity: stateCapacity)
  let cpus = UnsafeMutableBufferPointer<AcpiCPUPerformance>.allocate(
    capacity: cpuCapacity ?? max(uids.count, 1))
  let points = UnsafeMutableBufferPointer<CPUEnergyPoint>.allocate(capacity: energyCapacity)
  let ranges = UnsafeMutableBufferPointer<CPUEnergyRange>.allocate(
    capacity: cpuCapacity ?? max(uids.count, 1))
  defer {
    states.deallocate()
    cpus.deallocate()
    points.deallocate()
    ranges.deallocate()
  }
  return acpiPerformanceStates(
    &acpi, processorUIDs: uids, states: states, cpus: cpus, energyPoints: points,
    energyRanges: ranges
  ).map {
    DecodedPerformance(
      tables: $0, states: Array(states[0..<$0.stateCount]), cpus: Array(cpus[0..<$0.cpuCount]),
      energyPoints: Array(points[0..<$0.energyPointCount]),
      energyRanges: Array(ranges[0..<$0.cpuCount]))
  }
}

/// A definition block of `count` processor devices under `\_SB`, each with
/// `_UID` `firstUID` plus its position and `_PSS` and `_PCT` methods
/// returning the objects of the fixture processor
/// `sources[position % sources.count]` (a four-character device name under
/// `\_SB`).
func performanceBlock(count: Int, firstUID: UInt32, like sources: [String]) -> [UInt8] {
  var devices: [UInt8] = []
  for position in 0..<count {
    var body = numberedName(0x43, position)
    body += [0x08] + Array("_HID".utf8) + [0x0d] + Array("ACPI0007".utf8) + [0]
    body += dword("_UID", firstUID + UInt32(position))
    for object in ["_PSS", "_PCT"] {
      var method = Array(object.utf8) + [0x00, 0xa4, 0x5c, 0x2f, 3]
      method += Array("_SB_".utf8) + Array(sources[position % sources.count].utf8)
      method += Array(object.utf8)
      body += [0x14] + package(method)
    }
    devices += [0x5b, 0x82] + package(body)
  }
  return definitionBlock(scope: "_SB_", devices)
}
