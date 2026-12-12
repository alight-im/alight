import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func withPerformanceEventTable<Result>(
  _ capacity: Int, _ body: (inout AcpiPerformanceEventTable) throws -> Result
) throws -> Result {
  var slots = [AcpiPerformanceEventSlot](repeating: AcpiPerformanceEventSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var nodeBuckets = [Int](repeating: -1, count: bucketCount)
  var cpuBuckets = [Int](repeating: -1, count: bucketCount)
  var clusterBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
      try cpuBuckets.withUnsafeMutableBufferPointer { cpuBuffer in
        try clusterBuckets.withUnsafeMutableBufferPointer { clusterBuffer in
          var table = AcpiPerformanceEventTable(
            slots: slotBuffer, nodeBuckets: nodeBuffer,
            cpuBuckets: cpuBuffer, clusterBuckets: clusterBuffer)!
          return try body(&table)
        }
      }
    }
  }
}

final class AcpiPerformanceEventTests: XCTestCase {
  /// Notify 0x80 re-reads only the notifying processor, but the enforced
  /// input is the lowest valid limit of its coordinated cluster.
  func testPerformanceLimitNotifyAggregatesTheCoordinatedCluster() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 1]).get()
    try decoded.cpus.withUnsafeBufferPointer { cpus in
      try decoded.states.withUnsafeBufferPointer { states in
        try withPerformanceEventTable(2) { table in
          // CPU0's stored 1GHz is deliberately stale boot input. Re-reading
          // its `_PPC` finds 3GHz, but CPU1's valid 2GHz remains the domain
          // ceiling because the `_PSD` machines change frequency together.
          XCTAssertTrue(
            table.bind(
              node: cpus[0].node, cpu: 0, cluster: 0,
              ceilingHz: 1_000_000_000, ceilingValid: true))
          XCTAssertTrue(
            table.bind(
              node: cpus[1].node, cpu: 1, cluster: 0,
              ceilingHz: 2_000_000_000, ceilingValid: true))
          XCTAssertEqual(
            table.clusterCeiling(0), AcpiPerformanceClusterCeiling(valid: true, hertz: 1_000_000_000))

          let changed = table.notify(
            &acpi, node: cpus[0].node, value: 0x80, cpus: cpus, states: states)
          XCTAssertEqual(changed, .ceilingChanged(cpu: 0, cluster: 0, hertz: 2_000_000_000))
          XCTAssertEqual(
            table.clusterCeiling(0), AcpiPerformanceClusterCeiling(valid: true, hertz: 2_000_000_000))

          let unchanged = table.notify(
            &acpi, node: cpus[0].node, value: 0x80, cpus: cpus, states: states)
          XCTAssertEqual(unchanged, .ceilingUnchanged(cpu: 0, cluster: 0, hertz: 2_000_000_000))
        }
      }
    }
  }

  /// A `_PPC` that cannot be evaluated after firmware says it changed is
  /// not a stale valid ceiling and not evidence that firmware has no limit.
  func testUnreadablePerformanceLimitInvalidatesItsWholeCluster() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [8]).get()
    try decoded.cpus.withUnsafeBufferPointer { cpus in
      try decoded.states.withUnsafeBufferPointer { states in
        try withPerformanceEventTable(1) { table in
          XCTAssertTrue(
            table.bind(
              node: cpus[0].node, cpu: 0, cluster: 3,
              ceilingHz: 3_000_000_000, ceilingValid: true))
          let outcome = table.notify(
            &acpi, node: cpus[0].node, value: 0x80, cpus: cpus, states: states)
          XCTAssertEqual(outcome, .ceilingInvalidated(cpu: 0, cluster: 3))
          XCTAssertEqual(table.clusterCeiling(3), AcpiPerformanceClusterCeiling(valid: false, hertz: 0))
        }
      }
    }
  }

  /// The processor notification space is routed by its ACPI meaning even
  /// when this table does not own the input whose object changed.
  func testProcessorNotifyValuesKeepTheirDistinctMeanings() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0]).get()
    try decoded.cpus.withUnsafeBufferPointer { cpus in
      try decoded.states.withUnsafeBufferPointer { states in
        try withPerformanceEventTable(1) { table in
          XCTAssertTrue(
            table.bind(
              node: cpus[0].node, cpu: 0, cluster: 0,
              ceilingHz: 3_000_000_000, ceilingValid: true))
          XCTAssertEqual(
            table.notify(&acpi, node: cpus[0].node, value: 0x81, cpus: cpus, states: states),
            .idleStatesChanged(cpu: 0))
          XCTAssertEqual(
            table.notify(&acpi, node: cpus[0].node, value: 0x82, cpus: cpus, states: states),
            .throttlingChanged(cpu: 0))
          XCTAssertEqual(
            table.notify(&acpi, node: cpus[0].node, value: 0x83, cpus: cpus, states: states),
            .collaborativeGuaranteedPerformanceChanged(cpu: 0))
          XCTAssertEqual(
            table.notify(&acpi, node: cpus[0].node, value: 0x84, cpus: cpus, states: states),
            .collaborativeMinimumExcursionChanged(cpu: 0))
          XCTAssertEqual(
            table.notify(&acpi, node: cpus[0].node, value: 0x85, cpus: cpus, states: states),
            .collaborativeHighestPerformanceChanged(cpu: 0))
          XCTAssertEqual(
            table.notify(&acpi, node: cpus[0].node, value: 0x86, cpus: cpus, states: states),
            .unsupportedNotify(0x86))
          XCTAssertEqual(
            table.notify(&acpi, node: acpi.root, value: 0x80, cpus: cpus, states: states),
            .unboundNode)
        }
      }
    }
  }

  /// Binding validation rejects duplicate node/CPU routes without
  /// disturbing the live route, and unbinding removes exactly that CPU.
  func testPerformanceEventBindingValidationAndUnbind() throws {
    var acpi = loaded(perfTable)
    let decoded = try performance(&acpi, uids: [0, 1]).get()
    try withPerformanceEventTable(2) { table in
      XCTAssertTrue(
        table.bind(
          node: decoded.cpus[0].node, cpu: 0, cluster: 0,
          ceilingHz: 3_000_000_000, ceilingValid: true))
      XCTAssertFalse(
        table.bind(
          node: decoded.cpus[0].node, cpu: 1, cluster: 0,
          ceilingHz: 3_000_000_000, ceilingValid: true))
      XCTAssertFalse(
        table.bind(
          node: decoded.cpus[1].node, cpu: 0, cluster: 0,
          ceilingHz: 2_000_000_000, ceilingValid: true))
      XCTAssertTrue(
        table.bind(
          node: decoded.cpus[1].node, cpu: 1, cluster: 0,
          ceilingHz: 2_000_000_000, ceilingValid: true))
      XCTAssertFalse(
        table.bind(
          node: acpi.root, cpu: 2, cluster: 0,
          ceilingHz: 0, ceilingValid: true))
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(table.binding(node: decoded.cpus[0].node)?.cpu, 0)
      XCTAssertEqual(table.binding(cpu: 1)?.node, decoded.cpus[1].node)
      XCTAssertTrue(table.unbind(cpu: 0))
      XCTAssertNil(table.binding(node: decoded.cpus[0].node))
      XCTAssertEqual(table.clusterCeiling(0), AcpiPerformanceClusterCeiling(valid: true, hertz: 2_000_000_000))
      XCTAssertEqual(table.count, 1)
      XCTAssertFalse(table.unbind(cpu: 0))
    }
  }

  /// Event dispatch is interrupt/policy-path lookup work. The fixed node
  /// hash keeps lookup level as processor count grows; scanning bindings or
  /// empty capacity diverges.
  func testPerformanceEventLookupCostDoesNotGrowWithProcessorCapacity() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      var acpi = loaded(processorBlock(count: count, firstUID: 0, returning: [["PLPI"]]))
      let uids = (0..<count).map { UInt64($0) }
      let decoded = try performance(&acpi, uids: uids, stateCapacity: 1, energyCapacity: 1).get()
      XCTAssertEqual(decoded.cpus.count, count)
      return try withPerformanceEventTable(count) { table in
        for index in 0..<count {
          XCTAssertTrue(
            table.bind(
              node: decoded.cpus[index].node, cpu: UInt32(index), cluster: UInt32(index),
              ceilingHz: 0, ceilingValid: true))
        }
        let strideBy = max(1, count / 64)
        var targets: [AcpiNodeID] = []
        for index in Swift.stride(from: 0, to: count, by: strideBy) {
          targets.append(decoded.cpus[index].node)
        }
        var best = UInt64.max
        for _ in 0..<5 {
          let start = nanoseconds()
          var found = 0
          for _ in 0..<20 {
            for target in targets where table.binding(node: target) != nil { found += 1 }
          }
          let elapsed = nanoseconds() - start
          XCTAssertEqual(found, targets.count * 20)
          best = min(best, elapsed)
        }
        return Double(best) / Double(targets.count * 20)
      }
    }
    let small = try measure(64)
    let large = try measure(1_024)
    print("ACPI performance event lookup: \(small) ns at 64 processors, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }

  /// CPPC Notify re-evaluation resolves integer and register-backed input as
  /// one snapshot, reports real highest/guaranteed changes and drops input
  /// whose replacement cannot be read instead of retaining stale levels.
  func testCollaborativeRefreshResolvesChangesAndInvalidatesFailClosed() throws {
    func register(_ address: UInt64) -> CpcFixtureEntry {
      .register(space: 0x7f, bitWidth: 32, bitOffset: 0, address: address, accessSize: 4)
    }
    var entries: [CpcFixtureEntry] = [
      .integer(23), .integer(3),
      register(0x5000), .integer(200), .integer(100), .integer(50), register(0x5004),
      .nullRegister, .nullRegister, .nullRegister, .nullRegister, .nullRegister, .integer(90),
      register(0x5020), register(0x5028), .nullRegister, .nullRegister, .integer(1),
      .nullRegister, .nullRegister, .integer(150), .integer(800), .integer(2_400),
    ]
    // Desired may be absent only in this autonomous-selection form.
    entries[7] = .nullRegister
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let decoded = try performance(&acpi, uids: [0]).get()
    let control = try XCTUnwrap(decoded.cpus[0].collaborative)
    try withPerformanceEventTable(1) { table in
      XCTAssertTrue(
        table.bind(
          node: decoded.cpus[0].node, cpu: 0, cluster: 0,
          ceilingHz: 0, ceilingValid: true))
      var highest: UInt64 = 300
      var guaranteed: UInt64 = 250
      var readable = true
      let read: (AcpiPerformanceRegister) -> UInt64? = { register in
        guard readable else { return nil }
        switch register.address {
        case 0x5000: return highest
        case 0x5004: return guaranteed
        default: return 0
        }
      }
      let initial = try table.bindCollaborative(
        cpu: 0, control: control, readRegister: read).get()
      XCTAssertEqual(initial.highestPerformance, 300)
      XCTAssertEqual(initial.guaranteedPerformance, 250)
      XCTAssertEqual(initial.nominalFrequencyHz, 2_400_000_000)
      XCTAssertEqual(table.collaborativeLevels(cpu: 0), initial)

      highest = 275
      guard case .changed(0, let changed, true, false) = table.refreshCollaborative(
        cpu: 0, control: control, readRegister: read)
      else { return XCTFail("the highest-performance change was not atomic evidence") }
      XCTAssertEqual(changed.highestPerformance, 275)
      XCTAssertEqual(changed.guaranteedPerformance, 250)
      guard case .unchanged(0, let same) = table.refreshCollaborative(
        cpu: 0, control: control, readRegister: read)
      else { return XCTFail("an unchanged refresh was reported as a change") }
      XCTAssertEqual(same, changed)

      readable = false
      XCTAssertEqual(
        table.refreshCollaborative(cpu: 0, control: control, readRegister: read),
        .invalidated(cpu: 0, failure: .registerUnavailable(.highestPerformance)))
      XCTAssertNil(table.collaborativeLevels(cpu: 0))

      readable = true
      guard case .changed(0, let restored, true, true) = table.refreshCollaborative(
        cpu: 0, control: control, readRegister: read)
      else { return XCTFail("restored input was treated as continuously valid") }
      XCTAssertEqual(restored, changed)
      XCTAssertTrue(table.invalidateCollaborative(cpu: 0))
      XCTAssertNil(table.collaborativeLevels(cpu: 0))
      XCTAssertTrue(table.unbind(cpu: 0))
      XCTAssertEqual(table.refreshCollaborative(cpu: 0, control: control, readRegister: read), .unboundCPU)
    }
  }

  /// Refresh follows the CPU hash chain and never scans empty table capacity.
  func testCollaborativeRefreshCostDoesNotGrowWithEventTableCapacity() throws {
    var entries: [CpcFixtureEntry] = [
      .integer(23), .integer(3),
      .register(space: 0x7f, bitWidth: 32, bitOffset: 0, address: 0x6000, accessSize: 4),
      .integer(200), .integer(100), .integer(50),
      .register(space: 0x7f, bitWidth: 32, bitOffset: 0, address: 0x6004, accessSize: 4),
      .nullRegister, .nullRegister, .nullRegister, .nullRegister, .nullRegister, .integer(90),
      .register(space: 0x7f, bitWidth: 64, bitOffset: 0, address: 0x6020, accessSize: 4),
      .register(space: 0x7f, bitWidth: 64, bitOffset: 0, address: 0x6028, accessSize: 4),
      .nullRegister, .nullRegister, .integer(1), .nullRegister, .nullRegister,
      .integer(150), .integer(800), .integer(2_400),
    ]
    entries[7] = .nullRegister
    var acpi = loaded(collaborativeControlBlock(uid: 0, entries: entries))
    let control = try XCTUnwrap(performance(&acpi, uids: [0]).get().cpus[0].collaborative)
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      try withPerformanceEventTable(count) { table in
        let cpu = UInt32(count - 1)
        XCTAssertTrue(
          table.bind(node: AcpiNodeID(index: 1, generation: 1), cpu: cpu, cluster: 0,
            ceilingHz: 0, ceilingValid: true))
        _ = try table.bindCollaborative(cpu: cpu, control: control) { _ in 300 }.get()
        var best = UInt64.max
        for _ in 0..<5 {
          let start = nanoseconds()
          for _ in 0..<200 {
            let outcome = table.refreshCollaborative(cpu: cpu, control: control, readRegister: { _ in 300 })
            guard case .unchanged = outcome else {
              XCTFail("a constant register snapshot changed")
              break
            }
          }
          best = min(best, nanoseconds() - start)
        }
        return Double(best) / 200
      }
    }
    let small = try measure(64)
    let large = try measure(4_096)
    print("ACPI CPPC refresh: \(small) ns at 64 slots, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }

}
