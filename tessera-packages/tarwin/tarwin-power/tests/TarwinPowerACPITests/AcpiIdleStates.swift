import TarwinFirmware
import TarwinPower
import TarwinPowerACPI
import TarwinSched
import XCTest

private func platform(
  _ processor: AcpiIdleProcessor, timerAlwaysRuns: Bool = false, factor: UInt32 = 3
) -> AcpiIdlePlatform {
  AcpiIdlePlatform(
    processor: processor, timerAlwaysRuns: timerAlwaysRuns, cStateResidencyFactor: factor)!
}

/// CPUID.05H:EDX of a processor with one sub-state of C1, C2 and C3.
private let threeCStates: UInt32 = 0x1110

final class AcpiIdleStateTests: XCTestCase {
  func testAProcessorsStatesAreFlattenedWithItsContainers() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm), uids: [0, 1, 2, 3]).get()
    let states = decoded.states(cpu: 0)
    // The processor's own enabled states, then each cluster state entered
    // together with the processor states that allow it.
    XCTAssertEqual(
      states.map(\.entry),
      [
        .architectural, .firmwareCall(0x0000_0001), .firmwareCall(0x4000_0002),
        .firmwareCall(0x0100_0001), .firmwareCall(0x4100_0002), .firmwareCall(0x4200_0002),
      ])
    // Wake latencies add up; the residency is the longer of the two.
    XCTAssertEqual(states.map(\.wakeLatency), [1, 10, 350, 510, 850, 1_350].map { $0 * 1_000 })
    XCTAssertEqual(
      states.map(\.minResidency), [1, 150, 2_000, 2_500, 2_500, 3_500].map { $0 * 1_000 })
    // Context is lost when the processor's or the cluster's state loses it,
    // and such a state stops the processor's timer.
    XCTAssertEqual(states.map(\.losesContext), [false, false, true, false, true, true])
    XCTAssertEqual(states.map(\.localTimerStops), states.map(\.losesContext))
    XCTAssertEqual(states.map(\.entryLatency), [0, 0, 0, 0, 0, 0])
  }

  func testProcessorsWithTheSameStatesShareOneSlice() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm), uids: [0, 1, 2, 3]).get()
    XCTAssertEqual(decoded.ranges[0], decoded.ranges[1])
    XCTAssertNotEqual(decoded.ranges[0], decoded.ranges[2])
    XCTAssertEqual(decoded.tables.stateCount, 6 + 2 + 1)
    XCTAssertEqual(decoded.tables.cpuCount, 4)
  }

  func testAContainerWithoutStatesAddsNone() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm), uids: [2]).get()
    XCTAssertEqual(decoded.states(cpu: 0).map(\.entry), [.architectural, .firmwareCall(1)])
    XCTAssertEqual(decoded.states(cpu: 0)[1].minResidency, 400_000)
  }

  func testAProcessorWithoutIdleObjectsHasOnlyTheWait() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm), uids: [3]).get()
    XCTAssertEqual(decoded.states(cpu: 0), [.architectural])
  }

  func testTheTablesFollowTheKernelsCPUOrder() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm), uids: [3, 2, 0]).get()
    XCTAssertEqual(decoded.states(cpu: 0).count, 1)
    XCTAssertEqual(decoded.states(cpu: 1).count, 2)
    XCTAssertEqual(decoded.states(cpu: 2).count, 6)
  }

  func testATimerThatAlwaysRunsIsNotStopped() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm, timerAlwaysRuns: true), uids: [0]).get()
    XCTAssertEqual(decoded.states(cpu: 0).filter(\.localTimerStops).count, 0)
    XCTAssertEqual(decoded.states(cpu: 0).filter(\.losesContext).count, 3)
  }

  func testRISCVStatesAreSBISuspendTypes() throws {
    var acpi = loaded(riscvTable)
    let decoded = try idle(&acpi, platform(.riscv), uids: [0]).get()
    let states = decoded.states(cpu: 0)
    // The register with another type code and the one with reserved bits
    // set name nothing this processor can enter.
    XCTAssertEqual(states.map(\.entry), [.firmwareCall(0), .firmwareCall(0x8000_0000)])
    XCTAssertEqual(states.map(\.losesContext), [false, true])
    XCTAssertEqual(states.map(\.wakeLatency), [5_000, 600_000])
  }

  func testAnotherArchitecturesRegistersAreNoStates() throws {
    // Arm power states read as RISC-V: none is an SBI register, so the
    // processor is left with the wait.
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.riscv), uids: [0]).get()
    XCTAssertEqual(decoded.states(cpu: 0), [.architectural])
  }

  func testCStatesAreMonitorWaitHintsAndPorts() throws {
    var acpi = loaded(x64Table)
    let decoded = try idle(
      &acpi, platform(.x64(monitorWaitSubstates: threeCStates)), uids: [0, 1]
    ).get()
    let first = decoded.states(cpu: 0)
    XCTAssertEqual(first.map(\.entry), [.monitorWait(0x00), .monitorWait(0x10), .portRead(0x415)])
    XCTAssertEqual(first.map(\.wakeLatency), [1_000, 50_000, 400_000])
    // `_CST` states no residency: the latency times the board's factor.
    XCTAssertEqual(first.map(\.minResidency), [3_000, 150_000, 1_200_000])
    XCTAssertEqual(first.map(\.localTimerStops), [false, true, true])
    XCTAssertEqual(first.map(\.losesContext), [false, false, false])

    // C1 through a register that is no native C-state is the halt; a
    // register in memory is no state.
    let second = decoded.states(cpu: 1)
    XCTAssertEqual(second.map(\.entry), [.architectural, .portRead(0x414)])
    XCTAssertEqual(second.map(\.wakeLatency), [2_000, 80_000])
  }

  func testAProcessorWithoutMonitorWaitHaltsAndReadsPorts() throws {
    var acpi = loaded(x64Table)
    let decoded = try idle(&acpi, platform(.x64(monitorWaitSubstates: nil)), uids: [0]).get()
    XCTAssertEqual(decoded.states(cpu: 0).map(\.entry), [.architectural, .portRead(0x415)])
    // A processor that reports no sub-state for C2 does not have that hint.
    let decodedC1 = try idle(&acpi, platform(.x64(monitorWaitSubstates: 0x10)), uids: [0]).get()
    XCTAssertEqual(decodedC1.states(cpu: 0).map(\.entry), [.monitorWait(0), .portRead(0x415)])
  }


  func testStateOriginsJoinFilteredTablesToRawCStateIndexes() throws {
    var acpi = loaded(x64Table)
    let decoded = try idleWithOrigins(
      &acpi, platform(.x64(monitorWaitSubstates: threeCStates)), uids: [0, 1, 2]
    ).get()
    XCTAssertEqual(decoded.origins(cpu: 0), [.cState(0), .cState(1), .cState(2)])
    // CPU1's memory-register C-state is dropped, but the surviving port read
    // remains raw `_CST` entry one rather than becoming index zero.
    XCTAssertEqual(decoded.origins(cpu: 1), [.cState(0), .cState(1)])
    XCTAssertEqual(
      decoded.origins(cpu: 2), [.lowPowerIdle, .lowPowerIdle, .lowPowerIdle])
  }

  func testAnInsertedArchitecturalWaitIsNotACStateOrigin() throws {
    var acpi = loaded(x64Table)
    let decoded = try idleWithOrigins(
      &acpi, platform(.x64(monitorWaitSubstates: nil)), uids: [2]
    ).get()
    XCTAssertEqual(decoded.states(cpu: 0).map(\.entry), [.architectural, .portRead(0x416)])
    XCTAssertEqual(decoded.origins(cpu: 0), [.architecturalWait, .lowPowerIdle])
  }

  func testOriginStorageTooSmallIsRefused() {
    var acpi = loaded(x64Table)
    XCTAssertEqual(
      idleWithOrigins(
        &acpi, platform(.x64(monitorWaitSubstates: threeCStates)), uids: [0],
        stateCapacity: 3, originCapacity: 2
      ).failure, .capacity)
  }

  func testLowPowerIdleIsReadBeforeCStates() throws {
    var acpi = loaded(x64Table)
    let decoded = try idle(
      &acpi, platform(.x64(monitorWaitSubstates: threeCStates)), uids: [2]
    ).get()
    let states = decoded.states(cpu: 0)
    XCTAssertEqual(states.map(\.entry), [.monitorWait(0x00), .monitorWait(0x20), .portRead(0x416)])
    XCTAssertEqual(states.map(\.minResidency), [2_000, 800_000, 5_000_000])
    XCTAssertEqual(states.map(\.localTimerStops), [false, true, true])
  }

  func testAContainersRegisterReplacesTheProcessors() throws {
    var acpi = loaded(defectsTable)
    let decoded = try idle(
      &acpi, platform(.x64(monitorWaitSubstates: threeCStates)), uids: [11]
    ).get()
    let states = decoded.states(cpu: 0)
    XCTAssertEqual(states.map(\.entry), [.monitorWait(0), .portRead(0x500)])
    XCTAssertEqual(states.map(\.wakeLatency), [1_000, 901_000])
    XCTAssertEqual(states.map(\.minResidency), [2_000, 4_000_000])
  }

  func testTheWaitGoesBeforeAFirstStateThatTakesSomethingAway() throws {
    // Without MONITOR/MWAIT the processor's first usable `_LPI` state is a
    // port read, which stops its timer.
    var acpi = loaded(x64Table)
    let decoded = try idle(&acpi, platform(.x64(monitorWaitSubstates: nil)), uids: [2]).get()
    XCTAssertEqual(decoded.states(cpu: 0).map(\.entry), [.architectural, .portRead(0x416)])
    // A first state that loses context.
    var defects = loaded(defectsTable)
    let lost = try idle(&defects, platform(.arm), uids: [10]).get()
    XCTAssertEqual(lost.states(cpu: 0).map(\.entry), [.architectural, .firmwareCall(0x4000_0002)])
    XCTAssertEqual(lost.states(cpu: 0).map(\.losesContext), [false, true])
  }

  func testOnlyProcessorObjectsAreProcessors() throws {
    // The UART's `_UID` is 0 too; it is not the CPU.
    var acpi = loaded(armTable)
    XCTAssertEqual(try idle(&acpi, platform(.arm), uids: [0]).get().states(cpu: 0).count, 6)
  }

  func testAKernelCPUWithoutOneProcessorObjectIsRefused() {
    var acpi = loaded(armTable)
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [0, 77]).failure, .processors)
    // The cluster's `_UID` names no processor.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [0x100]).failure, .processors)
    // The kernel's own list names one twice.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [0, 1, 0]).failure, .processors)
    var defects = loaded(defectsTable)
    // Two objects with one identifier.
    XCTAssertEqual(idle(&defects, platform(.arm), uids: [8]).failure, .processors)
  }

  func testMalformedFirmwareIsRefusedNotGuessed() {
    var acpi = loaded(defectsTable)
    // A count that is not the number of states.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [0]).failure, .malformedState)
    // An unknown revision.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [1]).failure, .malformedState)
    // A processor state entered by an integer.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [2]).failure, .malformedState)
    // A method that fails.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [3]).failure, .evaluation)
    // A latency wider than the field.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [4]).failure, .malformedState)
    // The same C-state register twice.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [5]).failure, .malformedState)
    // A C-state type that does not exist, and a register that is none.
    let x64 = platform(.x64(monitorWaitSubstates: nil))
    XCTAssertEqual(idle(&acpi, x64, uids: [6]).failure, .malformedState)
    XCTAssertEqual(idle(&acpi, x64, uids: [7]).failure, .malformedState)
    // A container whose states cannot be read.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [9]).failure, .malformedState)
    // A good processor before a bad one does not make the read succeed.
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [10, 0]).failure, .malformedState)
  }

  func testStorageTooSmallIsRefused() {
    var acpi = loaded(armTable)
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [0, 2], stateCapacity: 7).failure, .capacity)
    XCTAssertNil(idle(&acpi, platform(.arm), uids: [0, 2], stateCapacity: 8).failure)
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: [0, 2], rangeCapacity: 1).failure, .capacity)
    XCTAssertEqual(idle(&acpi, platform(.arm), uids: []).failure, .capacity)
    XCTAssertNil(AcpiIdlePlatform(processor: .arm, timerAlwaysRuns: true, cStateResidencyFactor: 0))
  }

  /// The decoded tables are the kernel's idle states: the suspend path
  /// parks a CPU in the deepest one it returns from, and the scheduler's
  /// governor chooses among them by index.
  func testTheDecodedTablesDriveSuspendAndTheIdleGovernor() throws {
    var acpi = loaded(armTable)
    let decoded = try idle(&acpi, platform(.arm), uids: [0, 1, 2, 3]).get()
    decoded.states.withUnsafeBufferPointer { states in
      decoded.ranges.withUnsafeBufferPointer { ranges in
        guard let set = CPUIdleStateSet(states: states, ranges: ranges) else {
          return XCTFail("decoded tables refused")
        }
        XCTAssertEqual(set.cpuCount, 4)
        XCTAssertEqual(set.widestCount, 6)
        let everything = IdleCapabilities(wakesWithoutLocalTimer: true, restoresContext: true)
        let nothing = IdleCapabilities(wakesWithoutLocalTimer: false, restoresContext: false)
        // With save/restore and an outside timer a suspended CPU is powered
        // down with its cluster; without them it stays in cluster retention.
        XCTAssertEqual(
          set.suspendState(cpu: 0, capabilities: everything).flatMap {
            set.state(cpu: 0, index: $0)
          }?.entry, .firmwareCall(0x4200_0002))
        XCTAssertEqual(
          set.suspendState(cpu: 0, capabilities: nothing).flatMap {
            set.state(cpu: 0, index: $0)
          }?.entry, .firmwareCall(0x0100_0001))
        XCTAssertEqual(set.suspendState(cpu: 3, capabilities: everything), 0)

        var scratch = [IdleState](
          repeating: IdleState(power: 0, entryLatency: 0, exitLatency: 0, targetResidency: 0),
          count: 6)
        scratch.withUnsafeMutableBufferPointer { scratch in
          let count = set.schedulerStates(cpu: 0, capabilities: everything, into: scratch)
          XCTAssertEqual(count, 6)
          let offered = UnsafeBufferPointer(rebasing: scratch[0..<count])
          let short = selectIdleState(
            offered, predictedIdleNS: 5_000, wakeLatencyToleranceNS: .max)
          XCTAssertEqual(short.flatMap { set.state(cpu: 0, index: $0) }?.entry, .architectural)
          // A long idle that must wake within 100 µs stays in core retention.
          let bounded = selectIdleState(
            offered, predictedIdleNS: 50_000_000, wakeLatencyToleranceNS: 100_000)
          XCTAssertEqual(
            bounded.flatMap { set.state(cpu: 0, index: $0) }?.entry, .firmwareCall(1))
        }
      }
    }
  }

  /// The namespace is walked once and a processor costs its own object:
  /// 4,096 processors take about 16 times as long as 256.
  func testDecodeScalesWithTheNamespaceNotWithCPUsSquared() throws {
    func nanosecondsPerCPU(_ cpus: Int) throws -> Double {
      let block = processorBlock(
        count: cpus, firstUID: 1_000,
        returning: [["_SB_", "CLU0", "PLPI"], ["_SB_", "CLU1", "CP02", "_LPI"]])
      let uids = (0..<cpus).map { UInt64(1_000 + $0) }
      var best = Double.infinity
      for _ in 0..<3 {
        var acpi = loaded(armTable, block)
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = idle(&acpi, platform(.arm), uids: uids)
        clock_gettime(CLOCK_MONOTONIC, &end)
        let decoded = try result.get()
        XCTAssertEqual(decoded.tables.cpuCount, cpus)
        // Two distinct tables however many processors share them.
        XCTAssertEqual(decoded.tables.stateCount, 3 + 2)
        XCTAssertEqual(decoded.states(cpu: cpus - 1).count, 2)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(cpus))
      }
      return best
    }
    let small = try nanosecondsPerCPU(256)
    let large = try nanosecondsPerCPU(4_096)
    print("ACPI idle states: \(small) ns/CPU at 256, \(large) ns/CPU at 4,096")
    // Per-CPU cost does not grow with the number of CPUs (a wide margin for
    // a shared machine; a quadratic decode would be 16 times slower).
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
