import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func throttlePkgBytes(_ body: [UInt8]) -> [UInt8] {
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

private func throttleNumberedName(_ position: Int) -> String {
  String(format: "C%03X", position)
}

private func throttleInteger(_ value: UInt32) -> [UInt8] {
  if value == 0 { return [0x00] }
  if value == 1 { return [0x01] }
  if value < 256 { return [0x0a, UInt8(value)] }
  if value < 65_536 { return [0x0b, UInt8(value & 0xff), UInt8(value >> 8 & 0xff)] }
  return [0x0c] + (0..<4).map { UInt8(value >> (8 * $0) & 0xff) }
}

private func throttleName(_ name: String, _ object: [UInt8]) -> [UInt8] {
  [0x08] + Array(name.utf8) + object
}

private func throttlePackage(_ elements: [[UInt8]]) -> [UInt8] {
  [0x12] + throttlePkgBytes([UInt8(elements.count)] + elements.flatMap { $0 })
}

private func throttleNamedPackage(_ objectName: String, _ elements: [[UInt8]]) -> [UInt8] {
  throttleName(objectName, throttlePackage(elements))
}

private func throttleDevice(_ name: String, _ body: [UInt8] = []) -> [UInt8] {
  [0x5b, 0x82] + throttlePkgBytes(Array(name.utf8) + body)
}

private func throttleTable(scopeObjects: [UInt8]) -> [UInt8] {
  let scope = [0x10] + throttlePkgBytes([0x5c] + Array("_SB_".utf8) + scopeObjects)
  var result = Array("SSDT".utf8)
  let length = UInt32(36 + scope.count)
  result += (0..<4).map { UInt8(length >> (8 * $0) & 0xff) }
  result += [2, 0] + Array("TARWIN".utf8) + Array("THROTTLE".utf8) + [1, 0, 0, 0]
  result += Array("TWIN".utf8) + [1, 0, 0, 0]
  result += scope
  result[9] = 0 &- result.reduce(0, &+)
  return result
}

private func registerBuffer(space: UInt8, bitWidth: UInt8, accessSize: UInt8, address: UInt64) -> [UInt8] {
  var descriptor = [0x82, 0x0c, 0x00, space, bitWidth, 0, accessSize]
  descriptor += (0..<8).map { UInt8(address >> (8 * $0) & 0xff) }
  descriptor += [0x79, 0x00]
  return [0x11] + throttlePkgBytes(throttleInteger(UInt32(descriptor.count)) + descriptor)
}

private func throttlingStatesObject(duplicate: Bool = false, invalidPercent: Bool = false) -> [UInt8] {
  let secondPercent: UInt32 = duplicate ? 100 : invalidPercent ? 101 : 75
  return throttleNamedPackage("_TSS", [
    throttlePackage([
      throttleInteger(100), throttleInteger(1_000), throttleInteger(10),
      throttleInteger(0), throttleInteger(0),
    ]),
    throttlePackage([
      throttleInteger(secondPercent), throttleInteger(800), throttleInteger(20),
      throttleInteger(1), throttleInteger(1),
    ]),
    throttlePackage([
      throttleInteger(50), throttleInteger(600), throttleInteger(30),
      throttleInteger(2), throttleInteger(2),
    ]),
  ])
}

private func throttlingControlObject() -> [UInt8] {
  throttleNamedPackage("_PTC", [
    registerBuffer(space: 0x7f, bitWidth: 32, accessSize: 3, address: 0x199),
    registerBuffer(space: 0x7f, bitWidth: 32, accessSize: 3, address: 0x198),
  ])
}

private func throttlingDomainObject(revision: UInt32 = 0) -> [UInt8] {
  throttleNamedPackage("_TSD", [
    throttlePackage([
      throttleInteger(5), throttleInteger(revision), throttleInteger(7),
      throttleInteger(0xfd), throttleInteger(2),
    ])
  ])
}

private func throttlingFixture(
  duplicatePercent: Bool = false, invalidPercent: Bool = false, missingControl: Bool = false,
  orphanDomain: Bool = false, badDomainRevision: Bool = false, outOfRangeLimit: Bool = false,
  depthLimit: UInt32? = nil
) -> [UInt8] {
  func processor(
    _ name: String, uid: UInt32, limit: UInt32?, depth: UInt32?, domain: Bool
  ) -> [UInt8] {
    var body = throttleName("_HID", [0x0d] + Array("ACPI0007".utf8) + [0])
    body += throttleName("_UID", throttleInteger(uid))
    body += throttlingStatesObject(duplicate: duplicatePercent, invalidPercent: invalidPercent)
    if !missingControl { body += throttlingControlObject() }
    if let limit { body += throttleName("_TPC", throttleInteger(limit)) }
    if let depth { body += throttleName("_TDL", throttleInteger(depth)) }
    if domain { body += throttlingDomainObject(revision: badDomainRevision ? 1 : 0) }
    return throttleDevice(name, body)
  }
  var objects = processor(
    "PR00", uid: 0, limit: outOfRangeLimit ? 3 : 1, depth: depthLimit, domain: true)
  objects += processor("PR01", uid: 1, limit: 0, depth: depthLimit, domain: true)
  if orphanDomain {
    var body = throttleName("_HID", [0x0d] + Array("ACPI0007".utf8) + [0])
    body += throttleName("_UID", throttleInteger(2))
    body += throttlingDomainObject()
    objects += throttleDevice("PR02", body)
  } else {
    var body = throttleName("_HID", [0x0d] + Array("ACPI0007".utf8) + [0])
    body += throttleName("_UID", throttleInteger(2))
    objects += throttleDevice("PR02", body)
  }
  return throttleTable(scopeObjects: objects)
}

private struct DecodedThrottling: Equatable {
  var tables: AcpiThrottlingTables
  var states: [AcpiThrottlingState]
  var cpus: [AcpiCPUThrottling]

  func states(cpu: Int) -> [AcpiThrottlingState] {
    Array(states[cpus[cpu].stateStart..<cpus[cpu].stateStart + cpus[cpu].stateCount])
  }
}

private func throttling(
  _ acpi: inout Firmware, uids: [UInt64], stateCapacity: Int = 16, cpuCapacity: Int? = nil
) -> Result<DecodedThrottling, AcpiThrottlingFailure> {
  let states = UnsafeMutableBufferPointer<AcpiThrottlingState>.allocate(capacity: stateCapacity)
  let cpus = UnsafeMutableBufferPointer<AcpiCPUThrottling>.allocate(
    capacity: cpuCapacity ?? max(uids.count, 1))
  defer {
    states.deallocate()
    cpus.deallocate()
  }
  return acpiThrottlingStates(&acpi, processorUIDs: uids, states: states, cpus: cpus).map {
    DecodedThrottling(
      tables: $0, states: Array(states[0..<$0.stateCount]), cpus: Array(cpus[0..<$0.cpuCount]))
  }
}

private func withThrottlingEventTable<Result>(
  _ capacity: Int, _ body: (inout AcpiThrottlingEventTable) throws -> Result
) throws -> Result {
  var slots = [AcpiThrottlingEventSlot](repeating: AcpiThrottlingEventSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < capacity { bucketCount <<= 1 }
  var nodeBuckets = [Int](repeating: -1, count: bucketCount)
  var cpuBuckets = [Int](repeating: -1, count: bucketCount)
  var domainBuckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try nodeBuckets.withUnsafeMutableBufferPointer { nodeBuffer in
      try cpuBuckets.withUnsafeMutableBufferPointer { cpuBuffer in
        try domainBuckets.withUnsafeMutableBufferPointer { domainBuffer in
          var table = AcpiThrottlingEventTable(
            slots: slotBuffer, nodeBuckets: nodeBuffer,
            cpuBuckets: cpuBuffer, domainBuckets: domainBuffer)!
          return try body(&table)
        }
      }
    }
  }
}

final class AcpiThrottlingTests: XCTestCase {
  func testThrottlingTablesDecodeExactlyAndShareIdenticalStates() throws {
    var acpi = loaded(throttlingFixture())
    let decoded = try throttling(&acpi, uids: [0, 1, 2]).get()
    XCTAssertEqual(decoded.tables.stateCount, 3)
    XCTAssertEqual(decoded.tables.cpuCount, 3)
    XCTAssertEqual(decoded.cpus[0].stateStart, decoded.cpus[1].stateStart)
    XCTAssertEqual(decoded.states(cpu: 0).map(\.percent), [100, 75, 50])
    XCTAssertEqual(decoded.states(cpu: 0).map(\.control), [0, 1, 2])
    XCTAssertEqual(decoded.states(cpu: 0).map(\.powerMicrowatts), [1_000_000, 800_000, 600_000])
    XCTAssertEqual(decoded.cpus[0].maximumPercent, 100)
    XCTAssertEqual(decoded.cpus[0].control?.space, 0x7f)
    XCTAssertEqual(decoded.cpus[0].control?.address, 0x199)
    XCTAssertEqual(decoded.cpus[0].status?.address, 0x198)
    XCTAssertTrue(decoded.cpus[0].hasLimit)
    XCTAssertEqual(decoded.cpus[0].domain?.domain, 7)
    XCTAssertEqual(decoded.cpus[0].domain?.coordination, .softwareAny)
    XCTAssertEqual(decoded.cpus[1].domain, decoded.cpus[0].domain)
    XCTAssertEqual(decoded.cpus[2].stateCount, 0)
    XCTAssertNil(decoded.cpus[2].control)
    XCTAssertNil(decoded.cpus[2].domain)
  }

  func testFirmwareLimitAndCeilingSelectOnlyCertifiedStates() throws {
    var acpi = loaded(throttlingFixture())
    let decoded = try throttling(&acpi, uids: [0, 1, 2]).get()
    try decoded.states.withUnsafeBufferPointer { states in
      XCTAssertEqual(acpiThrottlingLimit(&acpi, cpu: decoded.cpus[0], states: states), 75)
      XCTAssertEqual(acpiThrottlingLimit(&acpi, cpu: decoded.cpus[1], states: states), 100)
      XCTAssertNil(acpiThrottlingLimit(&acpi, cpu: decoded.cpus[2], states: states))

      let at80 = try XCTUnwrap(
        acpiThrottlingStateIndex(notAbove: 80, cpu: decoded.cpus[0], states: states))
      XCTAssertEqual(states[at80].percent, 75)
      XCTAssertEqual(states[at80].control, 1)
      let at100 = try XCTUnwrap(
        acpiThrottlingStateIndex(notAbove: 100, cpu: decoded.cpus[0], states: states))
      XCTAssertEqual(states[at100].percent, 100)
      XCTAssertNil(acpiThrottlingStateIndex(notAbove: 49, cpu: decoded.cpus[0], states: states))
      XCTAssertNil(acpiThrottlingStateIndex(notAbove: 0, cpu: decoded.cpus[0], states: states))
    }
  }

  func testDepthLimitsFormPassiveControlRangeAndPresentCapabilitiesWinConflicts() throws {
    var shallow = loaded(throttlingFixture(depthLimit: 1))
    var decoded = try throttling(&shallow, uids: [0, 1, 2]).get()
    try decoded.states.withUnsafeBufferPointer { states in
      XCTAssertEqual(
        acpiThrottlingDepthLimit(&shallow, cpu: decoded.cpus[0], states: states), 75)
      let range = try XCTUnwrap(
        acpiThrottlingControlRange(&shallow, cpu: decoded.cpus[0], states: states))
      XCTAssertEqual(range.minimumPercent, 75)
      XCTAssertEqual(range.maximumPercent, 75)

      // CPU1 has no ceiling, so the same depth limit admits every state down
      // to T1 but not deeper T2.
      let uncapped = try XCTUnwrap(
        acpiThrottlingControlRange(&shallow, cpu: decoded.cpus[1], states: states))
      XCTAssertEqual(uncapped.minimumPercent, 75)
      XCTAssertEqual(uncapped.maximumPercent, 100)
    }

    // A contradictory shallow floor cannot make passive control choose the
    // faster state forbidden by the present-capability ceiling.
    var contradictory = loaded(throttlingFixture(depthLimit: 0))
    decoded = try throttling(&contradictory, uids: [0]).get()
    try decoded.states.withUnsafeBufferPointer { states in
      let range = try XCTUnwrap(
        acpiThrottlingControlRange(&contradictory, cpu: decoded.cpus[0], states: states))
      XCTAssertEqual(range.minimumPercent, 75)
      XCTAssertEqual(range.maximumPercent, 75)
    }

    var absent = loaded(throttlingFixture())
    decoded = try throttling(&absent, uids: [1]).get()
    try decoded.states.withUnsafeBufferPointer { states in
      let range = try XCTUnwrap(
        acpiThrottlingControlRange(&absent, cpu: decoded.cpus[0], states: states))
      XCTAssertEqual(range.minimumPercent, 50)
      XCTAssertEqual(range.maximumPercent, 100)
    }

    var outside = loaded(throttlingFixture(depthLimit: 3))
    decoded = try throttling(&outside, uids: [0]).get()
    try decoded.states.withUnsafeBufferPointer { states in
      XCTAssertNil(acpiThrottlingDepthLimit(&outside, cpu: decoded.cpus[0], states: states))
      XCTAssertNil(acpiThrottlingControlRange(&outside, cpu: decoded.cpus[0], states: states))
    }
  }

  func testMalformedThrottlingObjectsAndCapacityAreRefused() {
    for fixture in [
      throttlingFixture(duplicatePercent: true),
      throttlingFixture(invalidPercent: true),
      throttlingFixture(missingControl: true),
      throttlingFixture(orphanDomain: true),
      throttlingFixture(badDomainRevision: true),
    ] {
      var acpi = loaded(fixture)
      XCTAssertEqual(throttling(&acpi, uids: [0, 1, 2]).failure, .malformedTable)
    }
    var acpi = loaded(throttlingFixture())
    XCTAssertEqual(throttling(&acpi, uids: [0, 1, 2], stateCapacity: 2).failure, .capacity)
    XCTAssertEqual(throttling(&acpi, uids: [0, 1, 2], cpuCapacity: 2).failure, .capacity)
  }

  /// Capacity is proved after validation but before the first output write:
  /// a too-small pinned table is never a partially decoded machine.
  func testCapacityFailureLeavesStateStorageUntouched() {
    var acpi = loaded(throttlingFixture())
    let sentinel = AcpiThrottlingState(
      percent: 7, powerMicrowatts: 8, transitionLatencyUS: 9,
      control: 10, status: 11, firmwareIndex: 12)
    let states = UnsafeMutableBufferPointer<AcpiThrottlingState>.allocate(capacity: 2)
    let cpus = UnsafeMutableBufferPointer<AcpiCPUThrottling>.allocate(capacity: 3)
    states.baseAddress!.initialize(repeating: sentinel, count: 2)
    defer {
      states.baseAddress!.deinitialize(count: 2)
      states.deallocate()
      cpus.deallocate()
    }
    XCTAssertEqual(
      acpiThrottlingStates(&acpi, processorUIDs: [0, 1, 2], states: states, cpus: cpus).failure,
      .capacity)
    XCTAssertEqual(states[0], sentinel)
    XCTAssertEqual(states[1], sentinel)
  }

  func testOutOfRangeFirmwareLimitFailsClosed() throws {
    var acpi = loaded(throttlingFixture(outOfRangeLimit: true))
    let decoded = try throttling(&acpi, uids: [0]).get()
    try decoded.states.withUnsafeBufferPointer { states in
      XCTAssertNil(acpiThrottlingLimit(&acpi, cpu: decoded.cpus[0], states: states))
    }
  }

  func testThrottlingNotifyAggregatesCoordinatedDomainAndRepeatsUnchanged() throws {
    var acpi = loaded(throttlingFixture())
    let decoded = try throttling(&acpi, uids: [0, 1]).get()
    try decoded.cpus.withUnsafeBufferPointer { cpus in
      try decoded.states.withUnsafeBufferPointer { states in
        try withThrottlingEventTable(2) { table in
          // CPU0's stored 50% is deliberately stale boot input. Re-reading
          // `_TPC` finds 75%, while CPU1's valid 100% does not lift the
          // coordinated domain above the slower member's limit.
          XCTAssertTrue(
            table.bind(
              node: cpus[0].node, cpu: 0, domain: 0, ceilingPercent: 50, ceilingValid: true))
          XCTAssertTrue(
            table.bind(
              node: cpus[1].node, cpu: 1, domain: 0, ceilingPercent: 100, ceilingValid: true))
          XCTAssertEqual(table.domainCeiling(0), AcpiThrottlingDomainCeiling(valid: true, percent: 50))
          XCTAssertEqual(
            table.throttlingChanged(&acpi, node: cpus[0].node, cpus: cpus, states: states),
            .ceilingChanged(cpu: 0, domain: 0, percent: 75))
          XCTAssertEqual(table.domainCeiling(0), AcpiThrottlingDomainCeiling(valid: true, percent: 75))
          XCTAssertEqual(
            table.throttlingChanged(&acpi, node: cpus[0].node, cpus: cpus, states: states),
            .ceilingUnchanged(cpu: 0, domain: 0, percent: 75))
        }
      }
    }
  }

  func testUnreadableThrottlingInputInvalidatesItsDomain() throws {
    var acpi = loaded(throttlingFixture())
    let decoded = try throttling(&acpi, uids: [0, 1, 2]).get()
    try decoded.cpus.withUnsafeBufferPointer { cpus in
      try decoded.states.withUnsafeBufferPointer { states in
        try withThrottlingEventTable(3) { table in
          XCTAssertTrue(
            table.bind(node: cpus[0].node, cpu: 0, domain: 0, ceilingPercent: 75, ceilingValid: true))
          XCTAssertTrue(
            table.bind(node: cpus[1].node, cpu: 1, domain: 0, ceilingPercent: 100, ceilingValid: true))
          // The composition must not bind a CPU with no `_TSS`; doing so in a
          // rebuilt table is represented here to prove the failure is closed.
          XCTAssertTrue(
            table.bind(node: cpus[2].node, cpu: 2, domain: 0, ceilingPercent: 100, ceilingValid: true))
          XCTAssertEqual(
            table.throttlingChanged(&acpi, node: cpus[2].node, cpus: cpus, states: states),
            .ceilingInvalidated(cpu: 2, domain: 0))
          XCTAssertEqual(table.domainCeiling(0), AcpiThrottlingDomainCeiling(valid: false, percent: 75))
        }
      }
    }
  }

  func testThrottlingEventBindingValidationAndUnbind() throws {
    var acpi = loaded(throttlingFixture())
    let decoded = try throttling(&acpi, uids: [0, 1]).get()
    try withThrottlingEventTable(2) { table in
      XCTAssertTrue(
        table.bind(node: decoded.cpus[0].node, cpu: 0, domain: 0, ceilingPercent: 75, ceilingValid: true))
      XCTAssertFalse(
        table.bind(node: decoded.cpus[0].node, cpu: 1, domain: 0, ceilingPercent: 75, ceilingValid: true))
      XCTAssertFalse(
        table.bind(node: decoded.cpus[1].node, cpu: 0, domain: 0, ceilingPercent: 75, ceilingValid: true))
      XCTAssertFalse(
        table.bind(node: decoded.cpus[1].node, cpu: 1, domain: 0, ceilingPercent: 0, ceilingValid: true))
      XCTAssertTrue(
        table.bind(node: decoded.cpus[1].node, cpu: 1, domain: 0, ceilingPercent: 100, ceilingValid: true))
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(table.binding(node: decoded.cpus[0].node)?.cpu, 0)
      XCTAssertEqual(table.binding(cpu: 1)?.node, decoded.cpus[1].node)
      XCTAssertTrue(table.unbind(cpu: 0))
      XCTAssertNil(table.binding(node: decoded.cpus[0].node))
      XCTAssertEqual(table.domainCeiling(0), AcpiThrottlingDomainCeiling(valid: true, percent: 100))
      XCTAssertEqual(table.count, 1)
      XCTAssertFalse(table.unbind(cpu: 0))
    }
  }

  /// Event dispatch is notification-path lookup work. The fixed node hash
  /// keeps lookup level as processor count grows; scanning bindings or empty
  /// capacity diverges.
  func testThrottlingEventLookupCostDoesNotGrowWithProcessorCapacity() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    }
    func measure(_ count: Int) throws -> Double {
      let acpi = loaded(processorBlock(count: count, firstUID: 0, returning: [["PLPI"]]))
      var nodes: [AcpiNodeID] = []
      nodes.reserveCapacity(count)
      for index in 0..<count {
        let path = Array(("\\_SB." + throttleNumberedName(index)).utf8)
        guard let node = acpi.lookup(path) else { XCTFail("no processor"); return 0 }
        nodes.append(node)
      }
      return try withThrottlingEventTable(count) { table in
        for index in 0..<count {
          XCTAssertTrue(
            table.bind(
              node: nodes[index], cpu: UInt32(index), domain: UInt32(index),
              ceilingPercent: 100, ceilingValid: true))
        }
        let strideBy = max(1, count / 64)
        var targets: [AcpiNodeID] = []
        for index in Swift.stride(from: 0, to: count, by: strideBy) { targets.append(nodes[index]) }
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
    print("ACPI throttling event lookup: \(small) ns at 64 processors, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 3)
  }
}
