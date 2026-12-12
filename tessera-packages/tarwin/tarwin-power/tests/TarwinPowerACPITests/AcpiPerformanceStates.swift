import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import TarwinSched
import XCTest

private func validCollaborativeEntries() -> [CpcFixtureEntry] {
  func register(
    _ address: UInt64, width: UInt8 = 32, access: UInt8 = 4, space: UInt8 = 0x7f
  ) -> CpcFixtureEntry {
    .register(space: space, bitWidth: width, bitOffset: 0, address: address, accessSize: access)
  }
  return [
    .integer(23), .integer(3),
    .integer(300), .integer(200), .integer(100), .integer(50),
    register(0x1000), register(0x1004), register(0x1008), register(0x100c),
    register(0x1010), register(0x1014), .integer(90),
    register(0x1020, width: 64), register(0x1028, width: 64),
    register(0x1030, width: 8, access: 1), register(0x1031, width: 1, access: 1),
    .integer(1), register(0x1032, width: 10, access: 2),
    register(0x1034, width: 8, access: 1),
    .integer(150), .integer(800), .integer(2_400),
  ]
}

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

  func testDepthLimitsFormPassiveControlRangeAndPresentCapabilitiesWinConflicts() throws {
    func range(_ depth: UInt32?, _ body: (AcpiPerformanceControlRange?) throws -> Void) throws {
      let tables = depth.map {
        [perfTable, processorIntegerScopeBlock(device: "PR01", name: "_PDL", value: $0)]
      } ?? [perfTable]
      var acpi = tables.count > 1 ? loaded(tables[0], tables[1]) : loaded(tables[0])
      let decoded = try performance(&acpi, uids: [0, 1]).get()
      try decoded.states.withUnsafeBufferPointer { states in
        try body(acpiPerformanceControlRange(&acpi, cpu: decoded.cpus[1], states: states))
      }
    }

    // No depth object: passive control may use the whole `_PSS`, while the
    // method `_PPC` of PR01 still excludes its fastest state.
    try range(nil) { range in
      let range = try XCTUnwrap(range)
      XCTAssertEqual(range.minimumFrequencyHz, 1_000_000_000)
      XCTAssertEqual(range.maximumFrequencyHz, 2_000_000_000)
    }
    // `_PDL` positions count in firmware order: 2 is the slowest state and
    // therefore no extra restriction below the existing ceiling.
    try range(2) { range in
      let range = try XCTUnwrap(range)
      XCTAssertEqual(range.minimumFrequencyHz, 1_000_000_000)
      XCTAssertEqual(range.maximumFrequencyHz, 2_000_000_000)
    }
    // Position 1 forbids the slowest state, producing a genuine floor.
    try range(1) { range in
      let range = try XCTUnwrap(range)
      XCTAssertEqual(range.minimumFrequencyHz, 2_000_000_000)
      XCTAssertEqual(range.maximumFrequencyHz, 2_000_000_000)
    }
    // A contradictory shallow floor cannot make passive control choose the
    // fastest state forbidden by the present-capability ceiling.
    try range(0) { range in
      let range = try XCTUnwrap(range)
      XCTAssertEqual(range.minimumFrequencyHz, 2_000_000_000)
      XCTAssertEqual(range.maximumFrequencyHz, 2_000_000_000)
    }
    try range(3) { range in XCTAssertNil(range) }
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

  func testCollaborativeControlCarriesEveryRevisionThreeControlField() throws {
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: validCollaborativeEntries()))
    let decoded = try performance(&acpi, uids: [0]).get()
    let control = try XCTUnwrap(decoded.cpus[0].collaborative)

    XCTAssertEqual(control.revision, 3)
    guard case .register(let guaranteed) = control.guaranteedPerformance,
      case .register(let desired) = control.desiredPerformance,
      case .register(let minimum) = control.minimumPerformance,
      case .register(let maximum) = control.maximumPerformance,
      case .register(let reduction) = control.performanceReductionTolerance,
      case .register(let timeWindow) = control.timeWindow,
      case .register(let limited) = control.performanceLimited,
      case .register(let enable) = control.enable,
      case .register(let activity) = control.autonomousActivityWindow,
      case .register(let preference) = control.energyPerformancePreference
    else { return XCTFail("register evidence was not preserved") }
    XCTAssertEqual(guaranteed.address, 0x1000)
    XCTAssertEqual(desired.address, 0x1004)
    XCTAssertEqual(minimum.address, 0x1008)
    XCTAssertEqual(maximum.address, 0x100c)
    XCTAssertEqual(reduction.address, 0x1010)
    XCTAssertEqual(timeWindow.address, 0x1014)
    XCTAssertEqual(control.counterWraparoundTime, .value(90))
    XCTAssertEqual(control.referenceCounter.address, 0x1020)
    XCTAssertEqual(control.referenceCounter.bitWidth, 64)
    XCTAssertEqual(control.deliveredCounter.address, 0x1028)
    XCTAssertEqual(limited.address, 0x1030)
    XCTAssertEqual(enable.address, 0x1031)
    XCTAssertEqual(control.autonomousSelectionEnable, .value(1))
    XCTAssertEqual(activity.address, 0x1032)
    XCTAssertEqual(activity.bitWidth, 10)
    XCTAssertEqual(preference.address, 0x1034)
    XCTAssertEqual(control.referencePerformance, .value(150))
    XCTAssertEqual(control.lowestFrequencyMHz, .value(800))
    XCTAssertEqual(control.nominalFrequencyMHz, .value(2_400))

    let request = try XCTUnwrap(acpiCollaborativeRequest(control))
    XCTAssertEqual(request.desired?.address, 0x1004)
    XCTAssertEqual(request.minimum?.address, 0x1008)
    XCTAssertEqual(request.maximum?.address, 0x100c)
    XCTAssertEqual(request.performanceReductionTolerance?.address, 0x1010)
    XCTAssertEqual(request.timeWindow?.address, 0x1014)
    XCTAssertEqual(request.performanceLimited?.address, 0x1030)
    XCTAssertEqual(request.enable?.address, 0x1031)
    XCTAssertNil(request.autonomousSelection)
    XCTAssertEqual(request.autonomousActivityWindow?.address, 0x1032)
    XCTAssertEqual(request.energyPerformancePreference?.address, 0x1034)
  }

  func testRegisterOnlyCollaborativeEntriesRejectScalarControlValues() {
    for position in [6, 7, 8, 9, 10, 11, 15, 16, 18, 19] {
      var entries = validCollaborativeEntries()
      entries[position] = .integer(7)
      var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
      XCTAssertEqual(
        performance(&acpi, uids: [0]).failure, .malformedTable, "entry \(position)")
    }
  }

  func testFeedbackCountersRequireTheirArchitecturalWidths() {
    for position in [13, 14] {
      var entries = validCollaborativeEntries()
      entries[position] = .register(
        space: 0x7f, bitWidth: 16, bitOffset: 0, address: 0x2000, accessSize: 2)
      var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
      XCTAssertEqual(performance(&acpi, uids: [0]).failure, .malformedTable)
    }

    var entries = validCollaborativeEntries()
    entries[12] = .register(
      space: 0x7f, bitWidth: 8, bitOffset: 0, address: 0x2008, accessSize: 1)
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    XCTAssertEqual(performance(&acpi, uids: [0]).failure, .malformedTable)
  }

  func testCollaborativeRegisterWidthsAndBoundPairingAreValidated() throws {
    for (position, width) in [(2, 64), (6, 64), (15, 1), (18, 9), (19, 9)] {
      var entries = validCollaborativeEntries()
      entries[position] = .register(
        space: 0x7f, bitWidth: UInt8(width), bitOffset: 0, address: 0x3000, accessSize: 4)
      var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
      XCTAssertEqual(
        performance(&acpi, uids: [0]).failure, .malformedTable, "entry \(position)")
    }

    // Minimum and maximum are implemented together or not at all.
    var entries = validCollaborativeEntries()
    entries[8] = .nullRegister
    var half = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    XCTAssertEqual(performance(&half, uids: [0]).failure, .malformedTable)
    entries[9] = .nullRegister
    var neither = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    _ = try performance(&neither, uids: [0]).get()

    entries[17] = .integer(2)
    var selection = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    XCTAssertEqual(performance(&selection, uids: [0]).failure, .malformedTable)
  }

  func testAbsentDesiredPerformanceRequiresIntegerAutonomousSelection() throws {
    var entries = validCollaborativeEntries()
    entries[7] = .nullRegister
    var autonomous = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let decoded = try performance(&autonomous, uids: [0]).get()
    let autonomousControl = try XCTUnwrap(decoded.cpus[0].collaborative)
    XCTAssertEqual(autonomousControl.desiredPerformance, .absent)
    XCTAssertEqual(autonomousControl.autonomousSelectionEnable, .value(1))
    XCTAssertTrue(
      autonomousControl.desiredPerformanceMayBeAbsent(collaborativePerformance2Acknowledged: true))
    XCTAssertFalse(
      autonomousControl.desiredPerformanceMayBeAbsent(collaborativePerformance2Acknowledged: false))

    entries[17] = .integer(0)
    var manual = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    XCTAssertEqual(performance(&manual, uids: [0]).failure, .malformedTable)
  }

  func testPerformanceCounterArithmeticFollowsTheCPCContract() {
    XCTAssertEqual(
      acpiPerformanceCounterDelta(from: 0xffff_fff0, to: 7, bitWidth: 32), 23)
    XCTAssertEqual(
      acpiPerformanceCounterDelta(from: UInt64.max - 3, to: 3, bitWidth: 64), 7)
    XCTAssertNil(acpiPerformanceCounterDelta(from: 0x1_0000_0000, to: 0, bitWidth: 32))
    XCTAssertNil(acpiPerformanceCounterDelta(from: 0, to: 0, bitWidth: 16))

    XCTAssertEqual(
      acpiCollaborativeDeliveredPerformance(
        referenceDelta: 1_000, deliveredDelta: 500, referencePerformance: 200), 100)
    XCTAssertEqual(
      acpiCollaborativeDeliveredPerformance(
        referenceDelta: 3, deliveredDelta: 2, referencePerformance: 300), 200)
    XCTAssertNil(
      acpiCollaborativeDeliveredPerformance(
        referenceDelta: 0, deliveredDelta: 2, referencePerformance: 300))
    XCTAssertNil(
      acpiCollaborativeDeliveredPerformance(
        referenceDelta: 1, deliveredDelta: UInt64.max, referencePerformance: UInt32.max))
    XCTAssertFalse(acpiPerformanceCountersMayHaveWrapped(elapsedSeconds: 90, counterWraparoundTime: 90))
    XCTAssertTrue(acpiPerformanceCountersMayHaveWrapped(elapsedSeconds: 91, counterWraparoundTime: 90))
    XCTAssertFalse(acpiPerformanceCountersMayHaveWrapped(elapsedSeconds: UInt64.max, counterWraparoundTime: 0))
  }

  func testAutonomousActivityWindowEncodingIsExactAndRejectsRounding() throws {
    XCTAssertEqual(acpiAutonomousActivityWindowNanoseconds(0), 0)
    XCTAssertEqual(acpiAutonomousActivityWindowNanoseconds(1), 1_000)
    XCTAssertEqual(acpiAutonomousActivityWindowNanoseconds(0x3ff), 1_270_000_000_000)
    XCTAssertNil(acpiAutonomousActivityWindowNanoseconds(0x400))
    XCTAssertNil(acpiAutonomousActivityWindowNanoseconds(0x80))

    for nanoseconds: UInt64 in [1_000, 1_000_000, 1_270_000_000_000] {
      let encoded = try XCTUnwrap(acpiAutonomousActivityWindowEncoding(nanoseconds: nanoseconds))
      XCTAssertEqual(acpiAutonomousActivityWindowNanoseconds(UInt64(encoded)), nanoseconds)
    }
    XCTAssertEqual(acpiAutonomousActivityWindowEncoding(nanoseconds: 0), 0)
    XCTAssertNil(acpiAutonomousActivityWindowEncoding(nanoseconds: 1_500))
    XCTAssertNil(acpiAutonomousActivityWindowEncoding(nanoseconds: 1_271_000_000_000))
  }

  func testPerformanceLimitedBitsAreDecodedWithoutMaskingReservedInput() {
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 0), AcpiPerformanceLimitation(rawValue: 0))
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 1)?.desiredExcursion, true)
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 1)?.minimumExcursion, false)
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 2)?.desiredExcursion, false)
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 2)?.minimumExcursion, true)
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 3)?.desiredExcursion, true)
    XCTAssertEqual(AcpiPerformanceLimitation(rawValue: 3)?.minimumExcursion, true)
    XCTAssertNil(AcpiPerformanceLimitation(rawValue: 4))
    XCTAssertNil(AcpiPerformanceLimitation(rawValue: UInt64.max))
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

  /// Runtime CPPC resolution reads register-backed levels as one coherent
  /// numeric snapshot, including capacity evidence the static integer-only
  /// convenience property cannot manufacture.
  func testCollaborativeResolutionReadsRegisterLevelsAsOneSnapshot() throws {
    func register(_ address: UInt64, offset: UInt8 = 0, width: UInt8 = 32) -> CpcFixtureEntry {
      .register(space: 0x7f, bitWidth: width, bitOffset: offset, address: address, accessSize: 4)
    }
    var entries = validCollaborativeEntries()
    for (index, address) in [(2, 0x4000), (3, 0x4004), (4, 0x4008), (5, 0x400c), (6, 0x4010)] {
      entries[index] = register(UInt64(address))
    }
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let decoded = try performance(&acpi, uids: [0]).get()
    let control = try XCTUnwrap(decoded.cpus[0].collaborative)
    XCTAssertNil(control.firmwareCapacity)
    let values: [UInt64: UInt64] = [
      0x4000: 300, 0x4004: 200, 0x4008: 100, 0x400c: 50, 0x4010: 250,
    ]
    let resolved = try acpiResolveCollaborativePerformanceLevels(control) { register in
      values[register.address]
    }.get()
    XCTAssertEqual(resolved.highestPerformance, 300)
    XCTAssertEqual(resolved.nominalPerformance, 200)
    XCTAssertEqual(resolved.lowestNonlinearPerformance, 100)
    XCTAssertEqual(resolved.lowestPerformance, 50)
    XCTAssertEqual(resolved.guaranteedPerformance, 250)
    XCTAssertEqual(resolved.referencePerformance, 150)
    XCTAssertEqual(resolved.lowestFrequencyHz, 800_000_000)
    XCTAssertEqual(resolved.nominalFrequencyHz, 2_400_000_000)
    XCTAssertEqual(
      resolved.firmwareCapacity,
      .acpiCPPC(highestPerformance: 300, nominalPerformance: 200))
  }

  /// Register bit offsets select exactly the descriptor's field, while a
  /// field that cannot live in the port word or cannot currently be read is
  /// invalid input rather than a stale or zero performance level.
  func testCollaborativeResolutionExtractsBitfieldsAndFailsClosed() throws {
    var entries = validCollaborativeEntries()
    entries[6] = .register(
      space: 0x7f, bitWidth: 8, bitOffset: 4, address: 0x4100, accessSize: 4)
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let decoded = try performance(&acpi, uids: [0]).get()
    let control = try XCTUnwrap(decoded.cpus[0].collaborative)
    let resolved = try acpiResolveCollaborativePerformanceLevels(control) { register in
      register.address == 0x4100 ? 0xabcd : 0
    }.get()
    XCTAssertEqual(resolved.guaranteedPerformance, 0xbc)

    var unavailable = acpiResolveCollaborativePerformanceLevels(control) { _ in nil }
    XCTAssertEqual(
      unavailable.failure,
      .registerUnavailable(.guaranteedPerformance))

    entries[6] = .register(
      space: 0x7f, bitWidth: 8, bitOffset: 60, address: 0x4100, accessSize: 4)
    var malformedACPI = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let malformedControl = try XCTUnwrap(
      performance(&malformedACPI, uids: [0]).get().cpus[0].collaborative)
    unavailable = acpiResolveCollaborativePerformanceLevels(malformedControl) { _ in 0 }
    XCTAssertEqual(
      unavailable.failure,
      .malformedRegister(.guaranteedPerformance))
  }

  /// Numeric input that violates ACPI's performance ordering is not a
  /// capacity or frequency input the power composer may consume.
  func testCollaborativeResolutionRejectsInconsistentLevelOrdering() throws {
    var entries = validCollaborativeEntries()
    entries[2] = .register(space: 0x7f, bitWidth: 32, bitOffset: 0, address: 0x4200, accessSize: 4)
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let control = try XCTUnwrap(performance(&acpi, uids: [0]).get().cpus[0].collaborative)
    let resolved = acpiResolveCollaborativePerformanceLevels(control) { register in
      register.address == 0x4200 ? 199 : 0
    }
    XCTAssertEqual(resolved.failure, .inconsistentOrdering)
  }

  /// Notify-driven CPPC replacement uses the same object contract as boot
  /// rather than a partial or separate runtime decoder.
  func testRuntimeCollaborativeEvaluationUsesBootContract() throws {
    var acpi = loaded(collaborativeControlMethodBlock(uid: 0, entries: validCollaborativeEntries()))
    let node = try XCTUnwrap(acpi.lookup(Array("\\_SB.C000".utf8)))
    let evaluated = try acpiEvaluateCollaborativeControl(&acpi, node: node).get()
    let control = try XCTUnwrap(evaluated)
    XCTAssertEqual(control.revision, 3)
    XCTAssertEqual(control.highestPerformance, .value(300))
    guard case .register(let desired) = control.desiredPerformance else {
      return XCTFail("no desired register")
    }
    XCTAssertEqual(desired.address, 0x1004)
    XCTAssertEqual(control.referenceCounter.address, 0x1020)

    switch acpiEvaluateCollaborativeControl(&acpi, node: acpi.root) {
    case .success(nil): break
    default: XCTFail("root unexpectedly has collaborative control")
    }

    var malformedEntries = validCollaborativeEntries()
    malformedEntries[7] = .integer(9)
    var malformed = loaded(collaborativeControlBlock(uid: 0, entries: malformedEntries))
    let malformedNode = try XCTUnwrap(malformed.lookup(Array("\\_SB.C000".utf8)))
    XCTAssertEqual(
      acpiEvaluateCollaborativeControl(&malformed, node: malformedNode).failure,
      .malformedTable)
  }
}
