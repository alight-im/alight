import TarwinTime
import TarwinTimeDeep
import XCTest

private struct EpochOnlyHardware: CalibrationHardware {
  var counter: UInt64?
  private(set) var counterReads = 0

  mutating func readCounter() -> UInt64? {
    counterReads += 1
    return counter
  }

  mutating func readReference() -> UInt64? { nil }
  mutating func wait(nanoseconds: UInt64) {}
}

private func startBE32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(truncatingIfNeeded: value >> 24),
    UInt8(truncatingIfNeeded: value >> 16),
    UInt8(truncatingIfNeeded: value >> 8),
    UInt8(truncatingIfNeeded: value),
  ]
}

private func startAlign4(_ bytes: inout [UInt8]) {
  while bytes.count & 3 != 0 { bytes.append(0) }
}

private func startBeginNode(_ name: String) -> [UInt8] {
  var bytes = startBE32(1) + Array(name.utf8) + [0]
  startAlign4(&bytes)
  return bytes
}

private func startProperty(_ value: UInt32) -> [UInt8] {
  var bytes = startBE32(3) + startBE32(4) + startBE32(0) + startBE32(value)
  startAlign4(&bytes)
  return bytes
}

private func startRv64Tree(frequency: UInt32) -> [UInt8] {
  var structure = startBeginNode("") + startBeginNode("cpus")
  structure += startProperty(frequency)
  structure += startBE32(2) + startBE32(2) + startBE32(9)
  let strings = Array("timebase-frequency\0".utf8)
  let reserveOffset = 40
  let structureOffset = reserveOffset + 16
  let stringsOffset = structureOffset + structure.count
  let total = stringsOffset + strings.count
  var image =
    startBE32(0xd00d_feed) + startBE32(UInt32(total)) + startBE32(UInt32(structureOffset))
    + startBE32(UInt32(stringsOffset)) + startBE32(UInt32(reserveOffset))
    + startBE32(17) + startBE32(16) + startBE32(0)
    + startBE32(UInt32(strings.count)) + startBE32(UInt32(structure.count))
  image += Array(repeating: UInt8(0), count: 16) + structure + strings
  return image
}

private struct StartTreeMemory: FirmwareTableMemory {
  var bytes: [UInt64: UInt8]
  private(set) var reads = 0

  init(image: [UInt8], base: UInt64 = 0x8000) {
    var bytes: [UInt64: UInt8] = [:]
    for (index, byte) in image.enumerated() { bytes[base + UInt64(index)] = byte }
    self.bytes = bytes
  }

  mutating func byte(at physical: UInt64) -> UInt8? {
    reads += 1
    return bytes[physical]
  }
}

final class ArchitectureClockStartTests: XCTestCase {
  func testAarch64ClockStartProvesVirtualEpochBeforeTakingTheOrigin() throws {
    var hardware = EpochOnlyHardware(counter: 42)
    var offset = UInt64(9)
    var events: [String] = []
    let result = deepAarch64ClockStart(
      cpu: 2, currentCPU: { 2 },
      readFrequency: {
        events.append("frequency")
        return 1_000_000_000
      },
      readOffset: {
        events.append("readOffset")
        return offset
      },
      writeZeroOffset: {
        events.append("writeOffset")
        offset = 0
        return true
      },
      reference: nil,
      hardware: &hardware)

    switch result {
    case .success(let start):
      XCTAssertEqual(start.frequency, 1_000_000_000)
      XCTAssertEqual(start.evidence, .reported)
      XCTAssertEqual(start.originCounter, 42)
      XCTAssertEqual(start.virtualCounter.cpu, 2)
      let time = try XCTUnwrap(start.clocks.read(counter: 42))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(time.boot, 0)
    case .failure(let failure): XCTFail("aarch64 clock start refused: \(failure)")
    }
    XCTAssertEqual(hardware.counterReads, 1, "the only counter read is the post-calibration epoch")
    let write = try XCTUnwrap(events.firstIndex(of: "writeOffset"))
    let frequency = try XCTUnwrap(events.firstIndex(of: "frequency"))
    XCTAssertLessThan(frequency, write)
  }

  func testAarch64ClockStartFailuresNeverTakeAnEpoch() {
    var hardware = EpochOnlyHardware(counter: 42)
    switch deepAarch64ClockStart(
      cpu: 0, currentCPU: { 0 },
      readFrequency: { nil }, readOffset: { 0 }, writeZeroOffset: { true },
      reference: nil, hardware: &hardware)
    {
    case .failure(.frequencyUnavailable): break
    case .failure(let failure): XCTFail("wrong frequency failure: \(failure)")
    case .success: XCTFail("missing frequency started a clock")
    }
    XCTAssertEqual(hardware.counterReads, 0)

    hardware = EpochOnlyHardware(counter: 42)
    switch deepAarch64ClockStart(
      cpu: 0, currentCPU: { 1 },
      readFrequency: { 1_000_000_000 }, readOffset: { 0 }, writeZeroOffset: { true },
      reference: nil, hardware: &hardware)
    {
    case .failure(.virtualCounter(.wrongCPU(let expected, let actual))):
      XCTAssertEqual(expected, 0)
      XCTAssertEqual(actual, 1)
    case .failure(let failure): XCTFail("wrong placement failure: \(failure)")
    case .success: XCTFail("wrong-CPU proof started a clock")
    }
    XCTAssertEqual(hardware.counterReads, 0)

    hardware = EpochOnlyHardware(counter: nil)
    switch deepAarch64ClockStart(
      cpu: 0, currentCPU: { 0 },
      readFrequency: { 1_000_000_000 }, readOffset: { 0 }, writeZeroOffset: { true },
      reference: nil, hardware: &hardware)
    {
    case .failure(.counterUnreadable): break
    case .failure(let failure): XCTFail("wrong unreadable-counter failure: \(failure)")
    case .success: XCTFail("unreadable epoch started a clock")
    }
    XCTAssertEqual(hardware.counterReads, 1)
  }

  func testAarch64ClockStartMigrationAfterCalibrationLeavesTheEpochUnsampled() {
    var hardware = EpochOnlyHardware(counter: 42)
    var placementCalls = 0
    let result = deepAarch64ClockStart(
      cpu: 0,
      currentCPU: {
        placementCalls += 1
        return placementCalls == 1 ? 0 : 1
      },
      readFrequency: { 1_000_000_000 }, readOffset: { 0 }, writeZeroOffset: { true },
      reference: nil, hardware: &hardware)

    switch result {
    case .failure(.wrongCPU): break
    case .failure(let failure): XCTFail("wrong post-calibration placement failure: \(failure)")
    case .success: XCTFail("a migrated aarch64 start sampled the clock epoch")
    }
    XCTAssertEqual(hardware.counterReads, 0)
  }

  func testAarch64ClockStartUnavailablePostCalibrationCPULeavesTheEpochUnsampled() {
    var hardware = EpochOnlyHardware(counter: 42)
    var placementCalls = 0
    let result = deepAarch64ClockStart(
      cpu: 0,
      currentCPU: {
        placementCalls += 1
        return placementCalls == 1 ? 0 : nil
      },
      readFrequency: { 1_000_000_000 }, readOffset: { 0 }, writeZeroOffset: { true },
      reference: nil, hardware: &hardware)

    switch result {
    case .failure(.cpuUnavailable): break
    case .failure(let failure): XCTFail("wrong unavailable-placement failure: \(failure)")
    case .success: XCTFail("an unplaced aarch64 start sampled the clock epoch")
    }
    XCTAssertEqual(hardware.counterReads, 0)
  }

  func testRv64ClockStartParsesFrequencyBeforeTakingTheOrigin() throws {
    let image = startRv64Tree(frequency: 10_000_000)
    var memory = StartTreeMemory(image: image)
    var hardware = EpochOnlyHardware(counter: 42)
    let result = deepRv64ClockStart(
      cpu: 3, currentCPU: { 3 },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)
    switch result {
    case .success(let start):
      XCTAssertEqual(start.frequency, 10_000_000)
      XCTAssertEqual(start.evidence, .reported)
      XCTAssertEqual(start.originCounter, 42)
      XCTAssertEqual(start.cpu, 3)
      XCTAssertNil(start.reference)
      let time = try XCTUnwrap(start.clocks.read(counter: 42))
      XCTAssertEqual(time.monotonic, 0)
      XCTAssertEqual(time.boot, 0)
    case .failure(let failure): XCTFail("rv64 clock start refused: \(failure)")
    }
    XCTAssertEqual(hardware.counterReads, 1, "the only counter read is the post-calibration epoch")
  }

  func testRv64ClockStartFailureNeverTakesAClockEpoch() {
    var memory = StartTreeMemory(image: [])
    var hardware = EpochOnlyHardware(counter: 42)
    switch deepRv64ClockStart(
      cpu: 0, currentCPU: { 0 },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)
    {
    case .failure(.deviceTree(.unreadable)): break
    case .failure(let failure): XCTFail("wrong unreadable-tree failure: \(failure)")
    case .success: XCTFail("unreadable firmware started a clock")
    }
    XCTAssertEqual(hardware.counterReads, 0)

    memory = StartTreeMemory(image: [])
    hardware = EpochOnlyHardware(counter: 42)
    switch deepRv64ClockStart(
      cpu: 0, currentCPU: { 0 },
      deviceTree: 0, memory: &memory, reference: nil, hardware: &hardware)
    {
    case .failure(.calibration(.noFrequency)): break
    case .failure(let failure): XCTFail("wrong absent-tree failure: \(failure)")
    case .success: XCTFail("absent frequency evidence started a clock")
    }
    XCTAssertEqual(hardware.counterReads, 0)

    memory = StartTreeMemory(image: startRv64Tree(frequency: 10_000_000))
    hardware = EpochOnlyHardware(counter: nil)
    switch deepRv64ClockStart(
      cpu: 0, currentCPU: { 0 },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)
    {
    case .failure(.counterUnreadable): break
    case .failure(let failure): XCTFail("wrong unreadable-counter failure: \(failure)")
    case .success: XCTFail("unreadable epoch started a clock")
    }
    XCTAssertEqual(hardware.counterReads, 1)
  }

  func testRv64ClockStartForeignOrUnknownInitialCPUNeverReadsFirmwareOrCounter() {
    var memory = StartTreeMemory(image: startRv64Tree(frequency: 10_000_000))
    var hardware = EpochOnlyHardware(counter: 42)
    switch deepRv64ClockStart(
      cpu: 0, currentCPU: { 1 },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)
    {
    case .failure(.wrongCPU): break
    case .failure(let failure): XCTFail("wrong initial-placement failure: \(failure)")
    case .success: XCTFail("foreign-CPU evidence started an rv64 clock")
    }
    XCTAssertEqual(memory.reads, 0)
    XCTAssertEqual(hardware.counterReads, 0)

    memory = StartTreeMemory(image: startRv64Tree(frequency: 10_000_000))
    hardware = EpochOnlyHardware(counter: 42)
    switch deepRv64ClockStart(
      cpu: 0, currentCPU: { nil },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)
    {
    case .failure(.cpuUnavailable): break
    case .failure(let failure): XCTFail("wrong unavailable-CPU failure: \(failure)")
    case .success: XCTFail("unknown-CPU evidence started an rv64 clock")
    }
    XCTAssertEqual(memory.reads, 0)
    XCTAssertEqual(hardware.counterReads, 0)
  }

  func testRv64ClockStartMigrationAfterCalibrationLeavesTheEpochUnsampled() {
    var memory = StartTreeMemory(image: startRv64Tree(frequency: 10_000_000))
    var hardware = EpochOnlyHardware(counter: 42)
    var placementCalls = 0
    let result = deepRv64ClockStart(
      cpu: 0,
      currentCPU: {
        placementCalls += 1
        return placementCalls == 1 ? 0 : 1
      },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)

    switch result {
    case .failure(.wrongCPU): break
    case .failure(let failure): XCTFail("wrong post-calibration placement failure: \(failure)")
    case .success: XCTFail("a migrated rv64 start sampled the clock epoch")
    }
    XCTAssertGreaterThan(memory.reads, 0)
    XCTAssertEqual(hardware.counterReads, 0)
  }

  /// An unavailable post-calibration placement answer on rv64 likewise makes
  /// the epoch unrepresentable. The parser and calibration evidence may exist
  /// for the original CPU, but no clock start exists because the package
  /// cannot prove which CPU would supply its origin counter.
  func testRv64ClockStartUnavailablePostCalibrationCPULeavesTheEpochUnsampled() {
    var memory = StartTreeMemory(image: startRv64Tree(frequency: 10_000_000))
    var hardware = EpochOnlyHardware(counter: 42)
    var placementCalls = 0
    let result = deepRv64ClockStart(
      cpu: 0,
      currentCPU: {
        placementCalls += 1
        return placementCalls == 1 ? 0 : nil
      },
      deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &hardware)

    switch result {
    case .failure(.cpuUnavailable): break
    case .failure(let failure): XCTFail("wrong post-calibration placement failure: \(failure)")
    case .success: XCTFail("an unplaced rv64 start sampled the clock epoch")
    }
    XCTAssertGreaterThan(memory.reads, 0)
    XCTAssertEqual(hardware.counterReads, 0)
  }

  /// Independent whole-machine starts at the architectural CPU limit keep
  /// parsing, proof and clock-construction cost visible as boot-once work.
  func testArchitectureClockStartBenchmarkAtMachineScale() {
    let image = startRv64Tree(frequency: 10_000_000)
    measure {
      var started = 0
      for ordinal in 0..<4_096 {
        var memory = StartTreeMemory(image: image)
        var rvHardware = EpochOnlyHardware(counter: UInt64(ordinal))
        if case .success = deepRv64ClockStart(
          cpu: 0, currentCPU: { 0 },
          deviceTree: 0x8000, memory: &memory, reference: nil, hardware: &rvHardware)
        {
          started += 1
        }

        var armHardware = EpochOnlyHardware(counter: UInt64(ordinal))
        if case .success = deepAarch64ClockStart(
          cpu: 0, currentCPU: { 0 },
          readFrequency: { 1_000_000_000 }, readOffset: { 0 },
          writeZeroOffset: { true }, reference: nil, hardware: &armHardware)
        {
          started += 1
        }
      }
      XCTAssertEqual(started, 8_192)
    }
  }
}
