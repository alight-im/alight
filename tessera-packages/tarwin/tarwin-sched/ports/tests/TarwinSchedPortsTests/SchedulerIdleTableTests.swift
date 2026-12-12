import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinSched
import TarwinSchedPorts
import XCTest

private func idle(
  power: UInt32, entry: UInt64, exit: UInt64, residency: UInt64
) -> IdleState {
  IdleState(power: power, entryLatency: entry, exitLatency: exit, targetResidency: residency)
}

/// Section 12.7 idle-table composition: the scheduler's portable rows and
/// each architecture's exact entry words are bound immutably before the
/// first idle decision. A malformed machine model is refused at boot rather
/// than interpreted in the idle loop.
final class SchedulerIdleTableTests: XCTestCase {
  func testArmTableCopiesRowsAndKeepsTheirPSCIIdentity() {
    let firstPower = ArmPSCIPowerState(rawValue: 0x0000_0001, extendedFormat: false)!
    let secondPower = ArmPSCIPowerState(rawValue: 0x4000_0002, extendedFormat: true)!
    let entries = [
      ArmSchedulerIdleState(
        scheduler: idle(power: 20, entry: 40, exit: 60, residency: 200), powerState: firstPower, localTimerStops: false),
      ArmSchedulerIdleState(
        scheduler: idle(power: 5, entry: 400, exit: 600, residency: 2_000), powerState: secondPower, localTimerStops: false),
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)

    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe ArmSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }
    XCTAssertNotNil(table)
    XCTAssertEqual(table?.idleStates.count, 2)
    XCTAssertEqual(table?.idleStates[0], entries[0].scheduler)
    XCTAssertEqual(table?.idleStates[1], entries[1].scheduler)
    XCTAssertEqual(table?.powerState(at: 0), firstPower)
    XCTAssertEqual(table?.powerState(at: 1), secondPower)
    XCTAssertNil(table?.powerState(at: 2))

    let duplicateRows = [
      ArmSchedulerIdleState(scheduler: entries[0].scheduler, powerState: secondPower, localTimerStops: false),
      entries[1],
    ]
    let duplicate = duplicateRows.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe ArmSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }
    XCTAssertNil(duplicate)
  }

  func testArmTableRejectsARepresentabilityOverflow() {
    let power = ArmPSCIPowerState(rawValue: 1, extendedFormat: false)!
    let entries = [
      ArmSchedulerIdleState(
        scheduler: idle(power: 1, entry: UInt64.max, exit: 1, residency: 0), powerState: power, localTimerStops: false)
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 1)
    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe ArmSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }
    XCTAssertNil(table)
  }

  func testX64TableValidatesMonitorHintsAgainstExactCPUIDEvidence() {
    let capabilities = X64MonitorWaitCapabilities(
      cpuid1ECX: 1 << 3,
      leaf5: (eax: 64, ebx: 64, ecx: 3, edx: 0x0000_1011))
    let entries = [
      X64SchedulerIdleState(
        scheduler: idle(power: 20, entry: 1, exit: 1, residency: 2),
        kind: .monitor(.c1, .heldPending)),
      X64SchedulerIdleState(
        scheduler: idle(power: 5, entry: 30, exit: 80, residency: 300),
        kind: .monitor(X64IdleHint(cState: 3, subState: 0)!, .heldPending)),
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)

    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe X64SchedulerIdleTable(
          entries: entryStorage, into: states, capabilities: capabilities)
      }
    }
    XCTAssertNotNil(table)
    XCTAssertEqual(table?.idleStates[1], entries[1].scheduler)
    XCTAssertEqual(table?.kind(at: 1), entries[1].kind)

    let missingSubState = [
      X64SchedulerIdleState(
        scheduler: entries[0].scheduler,
        kind: .monitor(X64IdleHint(cState: 4, subState: 0)!, .heldPending)),
      entries[1],
    ]
    let refused = missingSubState.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe X64SchedulerIdleTable(
          entries: entryStorage, into: states, capabilities: capabilities)
      }
    }
    XCTAssertNil(refused)
  }

  func testX64TableRejectsDuplicatesAndUnusableMonitorHardware() {
    let capabilities = X64MonitorWaitCapabilities(
      cpuid1ECX: 1 << 3,
      leaf5: (eax: 64, ebx: 64, ecx: 3, edx: 0xffff_ffff))
    let row = X64SchedulerIdleState(
      scheduler: idle(power: 1, entry: 1, exit: 1, residency: 1),
      kind: .monitor(.c1, .taken))
    let entries = [row, row]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)
    let duplicate = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe X64SchedulerIdleTable(
          entries: entryStorage, into: states, capabilities: capabilities)
      }
    }
    XCTAssertNil(duplicate)

    let sameHintOtherDelivery = [
      row,
      X64SchedulerIdleState(
        scheduler: row.scheduler, kind: .monitor(.c1, .heldPending)),
    ]
    let duplicatePhysicalState = sameHintOtherDelivery.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe X64SchedulerIdleTable(
          entries: entryStorage, into: states, capabilities: capabilities)
      }
    }
    XCTAssertNil(duplicatePhysicalState)

    let absent = X64MonitorWaitCapabilities(
      cpuid1ECX: 0,
      leaf5: (eax: 64, ebx: 64, ecx: 3, edx: 0xffff_ffff))
    let noHardware = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe X64SchedulerIdleTable(
          entries: entryStorage, into: states, capabilities: absent)
      }
    }
    XCTAssertNil(noHardware)
  }

  /// Whole-machine idle composition uses the machine-wide architectural
  /// processor ceiling rather than a policy of the idle port.
  func testKernelIdleCompositionCPUCountValidation() {
    XCTAssertTrue(kernelIdleCompositionCPUCountValid(1))
    XCTAssertTrue(kernelIdleCompositionCPUCountValid(4_096))
    XCTAssertFalse(kernelIdleCompositionCPUCountValid(0))
    XCTAssertFalse(kernelIdleCompositionCPUCountValid(-1))
    XCTAssertFalse(kernelIdleCompositionCPUCountValid(4_097))
  }

  /// The whole-machine x64 composition admits only exact parallel per-CPU
  /// storage. A missing observation, capability or wake-word slot cannot
  /// silently make two CPUs share the monitored pre-decision evidence.
  func testX64KernelIdleCompositionShapeRequiresExactParallelStorage() {
    XCTAssertTrue(x64KernelIdleCompositionShapeValid(
      tableCount: 1, wakeWordCount: 1, observationCount: 1, capabilityCount: 1))
    XCTAssertTrue(x64KernelIdleCompositionShapeValid(
      tableCount: 4_096, wakeWordCount: 4_096, observationCount: 4_096, capabilityCount: 4_096))
    XCTAssertFalse(x64KernelIdleCompositionShapeValid(
      tableCount: 0, wakeWordCount: 0, observationCount: 0, capabilityCount: 0))
    XCTAssertFalse(x64KernelIdleCompositionShapeValid(
      tableCount: 4_097, wakeWordCount: 4_097, observationCount: 4_097, capabilityCount: 4_097))
    XCTAssertFalse(x64KernelIdleCompositionShapeValid(
      tableCount: 2, wakeWordCount: 1, observationCount: 2, capabilityCount: 2))
    XCTAssertFalse(x64KernelIdleCompositionShapeValid(
      tableCount: 2, wakeWordCount: 2, observationCount: 1, capabilityCount: 2))
    XCTAssertFalse(x64KernelIdleCompositionShapeValid(
      tableCount: 2, wakeWordCount: 2, observationCount: 2, capabilityCount: 1))

    let usable = X64MonitorWaitCapabilities(
      cpuid1ECX: 1 << 3,
      leaf5: (eax: 64, ebx: 64, ecx: 3, edx: 0xffff_ffff))
    let unusable = X64MonitorWaitCapabilities(
      cpuid1ECX: 0,
      leaf5: (eax: 64, ebx: 64, ecx: 3, edx: 0xffff_ffff))
    XCTAssertEqual([usable].withUnsafeBufferPointer {
      x64KernelIdleWakeStorageBytes(capabilities: $0)
    }, 64)
    XCTAssertEqual(Array(repeating: usable, count: 4).withUnsafeBufferPointer {
      x64KernelIdleWakeStorageBytes(capabilities: $0)
    }, 256)
    XCTAssertEqual([usable, unusable, usable].withUnsafeBufferPointer {
      x64KernelIdleWakeStorageBytes(capabilities: $0)
    }, 192)
    XCTAssertEqual(Array(repeating: unusable, count: 4).withUnsafeBufferPointer {
      x64KernelIdleWakeStorageBytes(capabilities: $0)
    }, 0)
    let empty = UnsafeBufferPointer<X64MonitorWaitCapabilities>(start: nil, count: 0)
    XCTAssertNil(x64KernelIdleWakeStorageBytes(capabilities: empty))
    let wider = X64MonitorWaitCapabilities(
      cpuid1ECX: 1 << 3,
      leaf5: (eax: 64, ebx: 128, ecx: 3, edx: 0xffff_ffff))
    XCTAssertEqual([usable, wider].withUnsafeBufferPointer {
      x64KernelIdleWakeStorageBytes(capabilities: $0)
    }, 256)
    XCTAssertEqual([unusable, wider].withUnsafeBufferPointer {
      x64KernelIdleUniformWakeBlockBytes($0)
    }, 128)
    XCTAssertEqual([unusable, unusable].withUnsafeBufferPointer {
      x64KernelIdleUniformWakeBlockBytes($0)
    }, 0)
    XCTAssertNil(x64KernelIdleUniformWakeBlockBytes(empty))
  }

  func testX64IdleObservationIsSingleShotAndRearmable() {
    var observation = X64SchedulerIdleObservation()
    XCTAssertNil(observation.take())

    observation.arm(41)
    XCTAssertTrue(observation.armed)
    XCTAssertEqual(observation.take(), 41)
    XCTAssertFalse(observation.armed)
    XCTAssertNil(observation.take())

    observation.arm(42)
    observation.arm(43)
    XCTAssertEqual(observation.take(), 43)
    XCTAssertNil(observation.take())
  }

  func testSelectedSchedulerIndexResolvesToTheSameArchitectureRow() {
    let firstPower = ArmPSCIPowerState(rawValue: 1, extendedFormat: false)!
    let secondPower = ArmPSCIPowerState(rawValue: 2, extendedFormat: false)!
    let entries = [
      ArmSchedulerIdleState(
        scheduler: idle(power: 30, entry: 10, exit: 10, residency: 30), powerState: firstPower, localTimerStops: false),
      ArmSchedulerIdleState(
        scheduler: idle(power: 3, entry: 100, exit: 200, residency: 600), powerState: secondPower, localTimerStops: false),
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)
    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe ArmSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }!

    let selected = selectIdleState(
      table.idleStates, predictedIdleNS: 1_000, wakeLatencyToleranceNS: 400)
    XCTAssertEqual(selected, 1)
    XCTAssertEqual(table.powerState(at: selected!), secondPower)
  }

  func testArmTablesHaveNoSmallFirmwareRowCapAndSelectionStaysIndexExact() {
    let count = 512
    var entries: [ArmSchedulerIdleState] = []
    for index in 0..<count {
      entries.append(
        ArmSchedulerIdleState(
          scheduler: idle(
            power: UInt32(count - index), entry: UInt64(index + 1), exit: 1,
            residency: UInt64(index + 2)),
          powerState: ArmPSCIPowerState(rawValue: UInt32(index + 1), extendedFormat: false)!,
          localTimerStops: false))
    }
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: count)
    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe ArmSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }!

    XCTAssertEqual(table.idleStates.count, count)
    let selected = selectIdleState(
      table.idleStates, predictedIdleNS: UInt64(count + 1), wakeLatencyToleranceNS: UInt64(count + 2))
    XCTAssertEqual(selected, count - 1)
    XCTAssertEqual(table.powerState(at: selected!)?.rawValue, UInt32(count))
  }

  func testRvTableCopiesRowsRejectsDuplicatesAndKeepsSuspendTypes() {
    let firstType = RvHartSuspendType.defaultRetentive
    let secondType = RvHartSuspendType(rawValue: 0x9000_0001)!
    let entries = [
      RvSchedulerIdleState(
        scheduler: idle(power: 12, entry: 30, exit: 20, residency: 100), suspendType: firstType, localTimerStops: false),
      RvSchedulerIdleState(
        scheduler: idle(power: 2, entry: 300, exit: 500, residency: 1_500), suspendType: secondType, localTimerStops: false),
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)

    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe RvSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }
    XCTAssertNotNil(table)
    XCTAssertEqual(table?.idleStates[0], entries[0].scheduler)
    XCTAssertEqual(table?.suspendType(at: 1), secondType)

    let duplicate = [
      entries[0],
      RvSchedulerIdleState(scheduler: entries[1].scheduler, suspendType: firstType, localTimerStops: false),
    ]
    let refused = duplicate.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe RvSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }
    XCTAssertNil(refused)
  }

  func testArmTimerStoppingStateIsRefusedOnlyWhileAWakeIsProgrammed() {
    let standby = ArmPSCIPowerState(rawValue: 1, extendedFormat: false)!
    let powerDown = ArmPSCIPowerState(rawValue: 0x0001_0002, extendedFormat: false)!
    let entries = [
      ArmSchedulerIdleState(
        scheduler: idle(power: 10, entry: 1, exit: 1, residency: 4), powerState: standby, localTimerStops: false),
      ArmSchedulerIdleState(
        scheduler: idle(power: 1, entry: 20, exit: 30, residency: 100), powerState: powerDown,
        localTimerStops: true),
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)
    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe ArmSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }!

    XCTAssertEqual(table.localTimerStops(at: 0), false)
    XCTAssertEqual(table.localTimerStops(at: 1), true)
    XCTAssertEqual(table.entryResolution(at: 1, programmedWake: nil), .enter(powerDown))
    XCTAssertEqual(table.entryResolution(at: 1, programmedWake: 500), .timerUnsafeFallback)
    XCTAssertEqual(
      table.entryResolution(at: 1, programmedWake: 500, independentWakeRegistered: true),
      .enter(powerDown))
    XCTAssertEqual(table.entryResolution(at: 0, programmedWake: 500), .enter(standby))
    XCTAssertEqual(table.entryResolution(at: nil, programmedWake: nil), .architecturalWait)
    XCTAssertEqual(table.entryResolution(at: 2, programmedWake: nil), .architecturalWait)
  }

  func testRvTimerStoppingStateIsRefusedOnlyWhileAWakeIsProgrammed() {
    let retentive = RvHartSuspendType.defaultRetentive
    let nonRetentive = RvHartSuspendType.defaultNonRetentive
    let entries = [
      RvSchedulerIdleState(
        scheduler: idle(power: 10, entry: 1, exit: 1, residency: 4), suspendType: retentive, localTimerStops: false),
      RvSchedulerIdleState(
        scheduler: idle(power: 1, entry: 20, exit: 30, residency: 100), suspendType: nonRetentive,
        localTimerStops: true),
    ]
    var output = [IdleState](repeating: idle(power: 0, entry: 0, exit: 0, residency: 0), count: 2)
    let table = entries.withUnsafeBufferPointer { entryStorage in
      output.withUnsafeMutableBufferPointer { states in
        unsafe RvSchedulerIdleTable(entries: entryStorage, into: states)
      }
    }!

    XCTAssertEqual(table.localTimerStops(at: 0), false)
    XCTAssertEqual(table.localTimerStops(at: 1), true)
    XCTAssertEqual(table.entryResolution(at: 1, programmedWake: nil), .enter(nonRetentive))
    XCTAssertEqual(table.entryResolution(at: 1, programmedWake: 500), .timerUnsafeFallback)
    XCTAssertEqual(
      table.entryResolution(at: 1, programmedWake: 500, independentWakeRegistered: true),
      .enter(nonRetentive))
    XCTAssertEqual(table.entryResolution(at: 0, programmedWake: 500), .enter(retentive))
    XCTAssertEqual(table.entryResolution(at: nil, programmedWake: nil), .architecturalWait)
    XCTAssertEqual(table.entryResolution(at: 2, programmedWake: nil), .architecturalWait)
  }

  func testX64EntryDecisionSeparatesTimerSafetyFromMonitorEvidence() {
    let mutableRetention = X64IdleRetention(cpuid6EAX: 0, cpuid80000007EDX: 0)
    let immutableTimerRetention = X64IdleRetention(cpuid6EAX: 4, cpuid80000007EDX: 0)
    let deep = X64IdleHint(cState: 3, subState: 0)!
    let port = X64PortIdleState(port: 0x414)!

    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: nil, programmedWake: nil, retention: mutableRetention,
        wakeWordAvailable: true, monitorExpected: 1),
      .missingStateFallback)
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .halt, programmedWake: 100, retention: mutableRetention,
        wakeWordAvailable: false, monitorExpected: nil),
      .enterHalt)
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .monitor(deep, .heldPending), programmedWake: 100, retention: mutableRetention,
        wakeWordAvailable: true, monitorExpected: 7),
      .timerUnsafeFallback)
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .monitor(deep, .heldPending), programmedWake: 100,
        retention: immutableTimerRetention, wakeWordAvailable: true, monitorExpected: 7),
      .enterMonitor(deep, .heldPending, expected: 7))
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .monitor(deep, .heldPending), programmedWake: nil,
        retention: immutableTimerRetention, wakeWordAvailable: false, monitorExpected: 7),
      .monitorObservationUnavailable)
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .monitor(deep, .heldPending), programmedWake: nil,
        retention: immutableTimerRetention, wakeWordAvailable: true, monitorExpected: nil),
      .monitorObservationUnavailable)
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .port(port, stopsLocalTimer: true), programmedWake: 100,
        retention: immutableTimerRetention, wakeWordAvailable: false, monitorExpected: nil),
      .timerUnsafeFallback)
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .port(port, stopsLocalTimer: true), programmedWake: nil,
        retention: immutableTimerRetention, wakeWordAvailable: false, monitorExpected: nil),
      .enterPort(port))
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .port(port, stopsLocalTimer: true), programmedWake: 100,
        retention: immutableTimerRetention, wakeWordAvailable: false, monitorExpected: nil,
        independentWakeRegistered: true),
      .enterPort(port))
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .monitor(deep, .heldPending), programmedWake: 100,
        retention: immutableTimerRetention, wakeWordAvailable: true, monitorExpected: 7,
        independentWakeRegistered: true),
      .enterMonitor(deep, .heldPending, expected: 7))
    XCTAssertEqual(
      x64SchedulerIdleEntryDecision(
        kind: .monitor(deep, .heldPending), programmedWake: 100,
        retention: mutableRetention, wakeWordAvailable: true, monitorExpected: 7,
        independentWakeRegistered: true),
      .enterMonitor(deep, .heldPending, expected: 7))
  }
}
