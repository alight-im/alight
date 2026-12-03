import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import TarwinSched
import XCTest

final class AcpiPerformanceStateTests: XCTestCase {
  func testAProcessorsStatesAscendInFrequencyWithTheirPower() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0]).get()
    let states = decoded.states(cpu: 0)
    XCTAssertEqual(states.map(\.frequencyHz), [1_000_000_000, 2_000_000_000, 3_000_000_000])
    XCTAssertEqual(states.map(\.powerMicrowatts), [9_000_000, 20_000_000, 35_000_000])
    // The firmware lists the fastest first, and `_PPC` counts in its order.
    XCTAssertEqual(states.map(\.firmwareIndex), [2, 1, 0])
    XCTAssertEqual(states.map(\.control), [0x0a00, 0x1400, 0x1e00])
    XCTAssertEqual(states.map(\.status), states.map(\.control))
    XCTAssertEqual(states.map(\.transitionLatencyUS), [10, 10, 10])
    XCTAssertEqual(decoded.cpus[0].maximumFrequencyHz, 3_000_000_000)
    XCTAssertEqual(
      decoded.energy(cpu: 0).map(\.frequencyHz), states.map(\.frequencyHz))
    XCTAssertEqual(
      decoded.energy(cpu: 0).map(\.powerMicrowatts), states.map(\.powerMicrowatts))
  }

  func testTheControlRegistersAreThoseOfThePCT() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 2]).get()
    let fixed = try XCTUnwrap(decoded.cpus[0].control)
    XCTAssertEqual(fixed.space, 0x7f)
    XCTAssertEqual(fixed.address, 0x199)
    XCTAssertEqual(fixed.bitWidth, 0x40)
    XCTAssertEqual(fixed.accessSize, 4)
    XCTAssertEqual(decoded.cpus[0].status?.address, 0x198)
    let port = try XCTUnwrap(decoded.cpus[1].control)
    XCTAssertEqual(port.space, 1)
    XCTAssertEqual(port.address, 0x880)
    XCTAssertEqual(port.bitWidth, 16)
    XCTAssertEqual(decoded.cpus[1].status?.address, 0x882)
  }

  func testAStateWithoutPowerIsUnmodelled() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [2]).get()
    // Every state is one the port can choose, sorted whatever the order.
    XCTAssertEqual(
      decoded.states(cpu: 0).map(\.frequencyHz),
      [800_000_000, 1_600_000_000, 2_400_000_000, 3_200_000_000])
    XCTAssertEqual(decoded.states(cpu: 0).map(\.firmwareIndex), [2, 0, 1, 3])
    // No stated power, and power beyond 32 bits of microwatts: no evidence.
    XCTAssertEqual(
      decoded.states(cpu: 0).map(\.powerMicrowatts), [5_000_000, 12_000_000, 0, 0])
    XCTAssertEqual(decoded.energy(cpu: 0).map(\.frequencyHz), [800_000_000, 1_600_000_000])

    try decoded.energyPoints.withUnsafeBufferPointer { points in
      try decoded.energyRanges.withUnsafeBufferPointer { ranges in
        guard let set = CPUEnergyModelSet(points: points, ranges: ranges) else {
          return XCTFail("the energy tables are no model set")
        }
        XCTAssertEqual(set.powerMicrowatts(cpu: 0, frequencyHz: 1_600_000_000), 12_000_000)
        XCTAssertNil(set.powerMicrowatts(cpu: 0, frequencyHz: 2_400_000_000))
        XCTAssertNil(set.powerMicrowatts(cpu: 0, frequencyHz: 3_200_000_000))
        XCTAssertNil(set.powerMicrowatts(cpu: 0, frequencyHz: 1_200_000_000))
      }
    }
  }

  func testProcessorsWithTheSameStatesShareOneSlice() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 2, 1, 9]).get()
    XCTAssertEqual(decoded.tables.stateCount, 3 + 4)
    XCTAssertEqual(decoded.tables.energyPointCount, 3 + 2)
    XCTAssertEqual(decoded.cpus[0].stateStart, decoded.cpus[2].stateStart)
    XCTAssertEqual(decoded.cpus[0].stateStart, decoded.cpus[3].stateStart)
    XCTAssertEqual(decoded.energyRanges[0], decoded.energyRanges[2])
    XCTAssertNotEqual(decoded.energyRanges[0], decoded.energyRanges[1])
    XCTAssertEqual(decoded.states(cpu: 2), decoded.states(cpu: 0))
  }

  func testTheTablesFollowTheKernelsCPUOrder() throws {
    var acpi = loaded(perfTable)
    let forward = try performance(&acpi, uids: [0, 2]).get()
    let backward = try performance(&acpi, uids: [2, 0]).get()
    XCTAssertEqual(forward.states(cpu: 0), backward.states(cpu: 1))
    XCTAssertEqual(forward.states(cpu: 1), backward.states(cpu: 0))
    XCTAssertEqual(forward.energy(cpu: 1), backward.energy(cpu: 0))
    XCTAssertEqual(forward.cpus[1].control, backward.cpus[0].control)
  }

  func testAProcessorWithoutPerformanceObjectsHasNoStatesAndNoModel() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [5, 0]).get()
    XCTAssertEqual(decoded.cpus[0].stateCount, 0)
    XCTAssertEqual(decoded.cpus[0].maximumFrequencyHz, 0)
    XCTAssertNil(decoded.cpus[0].control)
    XCTAssertNil(decoded.cpus[0].domain)
    XCTAssertNil(decoded.cpus[0].collaborative)
    XCTAssertFalse(decoded.cpus[0].hasLimit)
    XCTAssertEqual(decoded.energy(cpu: 0), [])
    XCTAssertEqual(decoded.energy(cpu: 1).count, 3)
  }

  func testADomainSaysWhichProcessorsChangeTogether() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 1, 2, 4]).get()
    XCTAssertEqual(decoded.cpus[0].domain, decoded.cpus[1].domain)
    XCTAssertEqual(decoded.cpus[0].domain?.domain, 0)
    XCTAssertEqual(decoded.cpus[0].domain?.coordination, .softwareAny)
    XCTAssertEqual(decoded.cpus[0].domain?.processorCount, 2)
    XCTAssertNil(decoded.cpus[2].domain)
    XCTAssertEqual(decoded.cpus[3].domain?.coordination, .hardwareAll)
    // A domain may hold processors the kernel does not run.
    XCTAssertEqual(try performance(&acpi, uids: [1]).get().cpus[0].domain?.processorCount, 2)
  }

  func testTheFirmwaresLimitIsTheFastestStateItAllows() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 1, 9, 2, 7, 8, 5]).get()
    XCTAssertEqual(decoded.cpus.map(\.hasLimit), [true, true, true, false, true, true, false])
    decoded.states.withUnsafeBufferPointer { states in
      // Position 0 is the whole table, 1 leaves out the fastest, 2 the two fastest.
      XCTAssertEqual(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[0], states: states), 3_000_000_000)
      XCTAssertEqual(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[1], states: states), 2_000_000_000)
      XCTAssertEqual(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[2], states: states), 1_000_000_000)
      // No `_PPC`: the whole table.
      XCTAssertEqual(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[3], states: states), 3_200_000_000)
      // Outside the table, failing, or no states: no answer, not a guess.
      XCTAssertNil(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[4], states: states))
      XCTAssertNil(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[5], states: states))
      XCTAssertNil(acpiPerformanceLimit(&acpi, cpu: decoded.cpus[6], states: states))
      // Storage that does not hold the CPU's states.
      XCTAssertNil(
        acpiPerformanceLimit(
          &acpi, cpu: decoded.cpus[3], states: UnsafeBufferPointer(rebasing: states[0..<4])))
    }
  }

  func testCollaborativeControlStatesLevelsAndRegisters() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [3, 4, 6]).get()

    let third = try XCTUnwrap(decoded.cpus[0].collaborative)
    XCTAssertEqual(third.revision, 3)
    XCTAssertEqual(third.highestPerformance, .value(300))
    XCTAssertEqual(third.nominalPerformance, .value(200))
    XCTAssertEqual(third.lowestNonlinearPerformance, .value(100))
    XCTAssertEqual(third.lowestPerformance, .value(50))
    XCTAssertEqual(third.guaranteedPerformance, .absent)
    guard case .register(let desired) = third.desiredPerformance else {
      return XCTFail("no desired register")
    }
    XCTAssertEqual(desired.space, 0x7f)
    XCTAssertEqual(desired.address, 0x774)
    XCTAssertEqual(third.referenceCounter.address, 0xe7)
    XCTAssertEqual(third.deliveredCounter.address, 0xe8)
    XCTAssertEqual(third.lowestFrequencyMHz, .value(800))
    XCTAssertEqual(third.nominalFrequencyMHz, .value(2_400))
    XCTAssertEqual(third.referencePerformance, .absent)
    XCTAssertEqual(decoded.cpus[0].stateCount, 0)
    XCTAssertEqual(decoded.energy(cpu: 0), [])

    // Levels firmware keeps in a channel: the port reads them.
    let second = try XCTUnwrap(decoded.cpus[1].collaborative)
    XCTAssertEqual(second.revision, 2)
    guard case .register(let highest) = second.highestPerformance else {
      return XCTFail("no highest register")
    }
    XCTAssertEqual(highest.space, 0x0a)
    XCTAssertEqual(highest.accessSize, 2)
    XCTAssertNil(second.firmwareCapacity)
    XCTAssertEqual(second.desiredPerformance.stated, nil)
    XCTAssertEqual(second.referencePerformance, .value(150))
    XCTAssertEqual(second.lowestFrequencyMHz, .absent)
    XCTAssertEqual(second.nominalFrequencyMHz, .absent)

    // A processor may have both a table and collaborative control.
    let first = try XCTUnwrap(decoded.cpus[2].collaborative)
    XCTAssertEqual(first.revision, 1)
    XCTAssertEqual(first.enable, .absent)
    XCTAssertEqual(decoded.cpus[2].stateCount, 3)
  }

  func testOnlyAProcessorsOwnObjectsCount() throws {
    // UID 0 of the idle fixture has idle states and no performance objects.
    var acpi = loaded(armTable)
    let decoded = try performance(&acpi, uids: [0]).get()
    XCTAssertEqual(decoded.tables.stateCount, 0)
    XCTAssertEqual(decoded.tables.energyPointCount, 0)
    XCTAssertEqual(decoded.energyRanges[0].count, 0)
  }

  func testAKernelCPUWithoutOneProcessorObjectIsRefused() {
    var acpi = loaded(perfTable)
    XCTAssertEqual(performance(&acpi, uids: [0, 77]).failure, .processors)
    XCTAssertEqual(performance(&acpi, uids: [0, 1, 0]).failure, .processors)
    XCTAssertEqual(performance(&acpi, uids: []).failure, .capacity)
  }

  func testMalformedFirmwareIsRefusedNotGuessed() {
    var acpi = loaded(perfDefectsTable)
    let malformed: [UInt64] = [0, 1, 2, 3, 4, 6, 7, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21]
    for uid in malformed {
      XCTAssertEqual(performance(&acpi, uids: [uid]).failure, .malformedTable, "UID \(uid)")
    }
    XCTAssertEqual(performance(&acpi, uids: [5]).failure, .evaluation)
    // Each of these is well formed alone; together they contradict.
    for uid: UInt64 in [8, 9, 10, 11] {
      XCTAssertNotNil(try? performance(&acpi, uids: [uid]).get(), "UID \(uid)")
    }
    XCTAssertEqual(performance(&acpi, uids: [8, 9]).failure, .malformedTable)
    XCTAssertEqual(performance(&acpi, uids: [10, 11]).failure, .malformedTable)
  }

  func testStorageTooSmallIsRefused() {
    var acpi = loaded(perfTable)
    XCTAssertEqual(performance(&acpi, uids: [0, 2], stateCapacity: 6).failure, .capacity)
    XCTAssertEqual(performance(&acpi, uids: [0, 2], energyCapacity: 4).failure, .capacity)
    XCTAssertEqual(performance(&acpi, uids: [0, 2], cpuCapacity: 1).failure, .capacity)
    XCTAssertNotNil(
      try? performance(&acpi, uids: [0, 2], stateCapacity: 7, energyCapacity: 5).get())
  }

  func testTheDecodedTablesDriveTheSchedulersCapacityAndFrequencyModels() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [3, 6, 0]).get()

    // Capacity from collaborative control, where firmware states it.
    let evidence = try [0, 1].map { try XCTUnwrap(decoded.cpus[$0].collaborative?.firmwareCapacity) }
    XCTAssertEqual(evidence.map(\.source), [.acpiCPPC, .acpiCPPC])
    var models = [CPUCapacityModel](repeating: CPUCapacityModel(), count: 2)
    XCTAssertTrue(
      evidence.withUnsafeBufferPointer { evidence in
        models.withUnsafeMutableBufferPointer { buildCPUCapacityModels(evidence, into: $0) }
      })
    // Highest performance 300 against 255.
    XCTAssertEqual(models[0].capacityPpb, 1_000_000_000)
    XCTAssertEqual(models[1].capacityPpb, 850_000_000)
    XCTAssertEqual(models[0].nominalCapacityPpb, UInt32(200 * 1_000_000_000 / 300))

    let energy = decoded.energy(cpu: 2)
    let built = UnsafeMutableBufferPointer<CPUFirmwarePowerState>.allocate(capacity: energy.count)
    defer { built.deallocate() }
    XCTAssertEqual(
      energy.withUnsafeBufferPointer { acpiSchedulerPowerStates($0, into: built) }, energy.count)
    var frequency = [FrequencyPoint](
      repeating: FrequencyPoint(hz: 0, capacity: 0, energy: 0), count: energy.count)
    XCTAssertTrue(
      frequency.withUnsafeMutableBufferPointer {
        buildCPUFrequencyModel(
          cpuCapacityPpb: 1_000_000_000, states: UnsafeBufferPointer(built), into: $0)
      })
    XCTAssertEqual(frequency.map(\.hz), energy.map(\.frequencyHz))
    XCTAssertEqual(frequency.last?.capacity, 1_000_000_000)
    XCTAssertEqual(frequency.map(\.capacity), frequency.map(\.capacity).sorted())
    XCTAssertNotNil(
      buildCPUStaticEnergyModel(cpuCapacityPpb: 1_000_000_000, states: UnsafeBufferPointer(built)))

    // Storage too small for the states writes nothing.
    let short = UnsafeMutableBufferPointer<CPUFirmwarePowerState>.allocate(capacity: 1)
    defer { short.deallocate() }
    XCTAssertNil(energy.withUnsafeBufferPointer { acpiSchedulerPowerStates($0, into: short) })
  }

  /// The namespace is walked once and a processor costs its own objects:
  /// 4,096 processors take about 16 times as long as 256.
  func testDecodeScalesWithTheNamespaceNotWithCPUsSquared() throws {
    func nanosecondsPerCPU(_ cpus: Int) throws -> Double {
      let block = performanceBlock(count: cpus, firstUID: 1_000, like: ["PR00", "PR02"])
      let uids = (0..<cpus).map { UInt64(1_000 + $0) }
      var best = Double.infinity
      for _ in 0..<3 {
        var acpi = loaded(perfTable, block)
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = performance(&acpi, uids: uids)
        clock_gettime(CLOCK_MONOTONIC, &end)
        let decoded = try result.get()
        XCTAssertEqual(decoded.tables.cpuCount, cpus)
        // Two distinct tables however many processors share them.
        XCTAssertEqual(decoded.tables.stateCount, 3 + 4)
        XCTAssertEqual(decoded.states(cpu: cpus - 1).count, 4)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(cpus))
      }
      return best
    }
    let small = try nanosecondsPerCPU(256)
    let large = try nanosecondsPerCPU(4_096)
    print("ACPI performance states: \(small) ns/CPU at 256, \(large) ns/CPU at 4,096")
    // Per-CPU cost does not grow with the number of CPUs (a wide margin for
    // a shared machine; a quadratic decode would be 16 times slower).
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
