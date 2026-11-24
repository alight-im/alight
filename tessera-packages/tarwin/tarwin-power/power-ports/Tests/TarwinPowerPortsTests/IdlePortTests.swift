import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinPower
import TarwinPowerPorts
import XCTest

/// A hosted CPU that decides as the aarch64 port does and has a model of
/// firmware in place of the `CPU_SUSPEND` call.
private final class ModelArmCPU: IdleEntryPort {
  let features: ArmPSCISuspendFeatures?
  /// What firmware does with each power state it is asked for.
  var firmware: (ArmPSCIPowerState) -> ArmFirmwareIdleOutcome = { state in
    .woke(contextLost: state.losesContext)
  }
  var asked: [UInt32] = []
  var waits = 0

  init(features: ArmPSCISuspendFeatures?) { self.features = features }

  func admits(_ entry: IdleEntry) -> Bool { armIdleAdmits(entry, firmware: features) }

  func enter(_ entry: IdleEntry) -> IdleStay {
    switch entry {
    case .architectural:
      waits += 1
      return .stayed(contextLost: false)
    case .firmwareCall(let parameter):
      guard let state = armIdlePowerState(parameter, firmware: features) else {
        return .rejected
      }
      asked.append(state.rawValue)
      return armIdleStay(firmware(state))
    case .monitorWait, .portRead:
      return .rejected
    }
  }
}

final class IdlePortTests: XCTestCase {
  private func features(extended: Bool) -> ArmPSCISuspendFeatures {
    ArmPSCISuspendFeatures(.available(bits: extended ? 2 : 0))!
  }

  /// CPUID of a CPU with MONITOR/MWAIT whose leaf 5 reports `subStates`.
  private func monitorWait(
    present: Bool = true, interruptBreak: Bool = true, subStates: UInt32 = 0x0000_2110
  ) -> X64MonitorWaitCapabilities {
    X64MonitorWaitCapabilities(
      cpuid1ECX: present ? 1 << 3 : 0,
      leaf5: (eax: 64, ebx: 64, ecx: interruptBreak ? 3 : 1, edx: subStates))
  }

  func testArmAdmitsFirmwareStatesOnlyInTheLayoutFirmwareUses() {
    let extended = features(extended: true)
    let original = features(extended: false)
    // A power-down state of the extended layout sets a bit the original
    // layout reserves, and the reverse.
    XCTAssertTrue(armIdleAdmits(.firmwareCall(0x4000_0003), firmware: extended))
    XCTAssertFalse(armIdleAdmits(.firmwareCall(0x4000_0003), firmware: original))
    XCTAssertTrue(armIdleAdmits(.firmwareCall(0x0101_0002), firmware: original))
    XCTAssertFalse(armIdleAdmits(.firmwareCall(0x8000_0000), firmware: extended))
    XCTAssertEqual(
      armIdlePowerState(0x4000_0003, firmware: extended)?.losesContext, true)
    XCTAssertEqual(
      armIdlePowerState(0x0101_0002, firmware: original)?.losesContext, true)
    XCTAssertEqual(armIdlePowerState(0x0000_0001, firmware: extended)?.losesContext, false)
    // No suspend call: the wait instruction is all there is.
    XCTAssertFalse(armIdleAdmits(.firmwareCall(1), firmware: nil))
    XCTAssertTrue(armIdleAdmits(.architectural, firmware: nil))
    XCTAssertFalse(armIdleAdmits(.monitorWait(0), firmware: extended))
    XCTAssertFalse(armIdleAdmits(.portRead(0x414), firmware: extended))
  }

  func testFirmwareAnswersBecomeStays() {
    XCTAssertEqual(armIdleStay(.woke(contextLost: true)), .stayed(contextLost: true))
    XCTAssertEqual(armIdleStay(.woke(contextLost: false)), .stayed(contextLost: false))
    XCTAssertEqual(armIdleStay(.refused), .refused)
    XCTAssertEqual(armIdleStay(.failure(.invalidParameters)), .rejected)
    XCTAssertEqual(armIdleStay(.malformed), .rejected)
    // The arch package's own decoding of the routine's two words leads to
    // the same stays.
    XCTAssertEqual(
      armIdleStay(armDecodeFirmwareIdle(routine: 2, firmware: 0)), .stayed(contextLost: true))
    XCTAssertEqual(
      armIdleStay(armDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: -2))),
      .rejected)
    XCTAssertEqual(armIdleStay(armDecodeFirmwareIdle(routine: 0, firmware: 0)), .refused)

    XCTAssertEqual(
      rvIdleStay(rvDecodeFirmwareIdle(routine: 2, firmware: 0)), .stayed(contextLost: true))
    XCTAssertEqual(
      rvIdleStay(rvDecodeFirmwareIdle(routine: 1, firmware: 0)), .stayed(contextLost: false))
    XCTAssertEqual(
      rvIdleStay(rvDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: -3))), .rejected)
    XCTAssertEqual(
      rvIdleStay(rvDecodeFirmwareIdle(routine: 1, firmware: 77)), .rejected)
    XCTAssertEqual(rvIdleStay(rvDecodeFirmwareIdle(routine: 0, firmware: 0)), .refused)

    XCTAssertEqual(x64IdleStay(.woke), .stayed(contextLost: false))
    XCTAssertEqual(x64IdleStay(.signalled), .woken)
    XCTAssertEqual(x64IdleStay(.refused), .refused)
  }

  func testRvAdmitsSuspendTypesFirmwareDefines() {
    XCTAssertTrue(rvIdleAdmits(.firmwareCall(0), firmwareIdle: true))
    XCTAssertTrue(rvIdleAdmits(.firmwareCall(0x8000_0000), firmwareIdle: true))
    XCTAssertTrue(rvIdleAdmits(.firmwareCall(0x1000_0000), firmwareIdle: true))
    // Between the default state and the platform's range is reserved.
    XCTAssertFalse(rvIdleAdmits(.firmwareCall(0x0000_0001), firmwareIdle: true))
    XCTAssertFalse(rvIdleAdmits(.firmwareCall(0x8000_0001), firmwareIdle: true))
    XCTAssertFalse(rvIdleAdmits(.firmwareCall(0), firmwareIdle: false))
    XCTAssertTrue(rvIdleAdmits(.architectural, firmwareIdle: false))
    XCTAssertFalse(rvIdleAdmits(.monitorWait(0), firmwareIdle: true))
    XCTAssertEqual(
      rvIdleSuspendType(0x8000_0000, firmwareIdle: true)?.losesContext, true)
  }

  func testX64AdmitsTheHintsTheProcessorReports() {
    // C1 and C2 with one sub-state each, C3 with two (EDX nibbles 1 to 3).
    let processor = monitorWait()
    XCTAssertTrue(x64IdleAdmits(.architectural, capabilities: processor))
    XCTAssertTrue(x64IdleAdmits(.monitorWait(0x00), capabilities: processor))
    XCTAssertTrue(x64IdleAdmits(.monitorWait(0x10), capabilities: processor))
    XCTAssertTrue(x64IdleAdmits(.monitorWait(0x21), capabilities: processor))
    XCTAssertFalse(x64IdleAdmits(.monitorWait(0x22), capabilities: processor))
    XCTAssertFalse(x64IdleAdmits(.monitorWait(0x30), capabilities: processor))
    XCTAssertFalse(x64IdleAdmits(.monitorWait(0x100), capabilities: processor))
    XCTAssertFalse(x64IdleAdmits(.portRead(0x414), capabilities: processor))
    XCTAssertFalse(x64IdleAdmits(.firmwareCall(0), capabilities: processor))
    XCTAssertEqual(x64IdleDelivery(processor), .heldPending)

    // Without the interrupt-break extension the interrupt is taken inside
    // the wait, and the same hints are entered.
    let older = monitorWait(interruptBreak: false)
    XCTAssertEqual(x64IdleDelivery(older), .taken)
    XCTAssertTrue(x64IdleAdmits(.monitorWait(0x10), capabilities: older))

    // Without MONITOR/MWAIT nothing is admitted: there is no port.
    let without = monitorWait(present: false)
    XCTAssertFalse(x64IdleAdmits(.architectural, capabilities: without))
    XCTAssertFalse(x64IdleAdmits(.monitorWait(0x00), capabilities: without))
  }

  func testCapabilitiesFollowWhatThePortRestores() {
    let deep = CPUIdleState(
      deviceTree: .firmwareCall(0x4000_0003), entryLatencyUS: 300, exitLatencyUS: 700,
      minResidencyUS: 5_000, localTimerStops: false, losesContext: true)!
    let states = [CPUIdleState.architectural, deep]
    let ranges = [CPUIdleRange(start: 0, count: 2)!]
    states.withUnsafeBufferPointer { stateBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer) else {
          return XCTFail()
        }
        // A CPU with a suspend block is parked in the power-down state for
        // a sleep; one without stays in the wait.
        XCTAssertEqual(
          set.suspendState(
            cpu: 0,
            capabilities: armIdleCapabilities(suspendBlock: true, wakesWithoutLocalTimer: false)),
          1)
        XCTAssertEqual(
          set.suspendState(
            cpu: 0,
            capabilities: armIdleCapabilities(
              suspendBlock: false, wakesWithoutLocalTimer: false)),
          0)
        XCTAssertEqual(
          set.suspendState(
            cpu: 0,
            capabilities: rvIdleCapabilities(suspendBlock: false, wakesWithoutLocalTimer: true)),
          0)
        XCTAssertEqual(
          set.suspendState(
            cpu: 0, capabilities: x64IdleCapabilities(wakesWithoutLocalTimer: false)),
          1)
      }
    }
  }

  /// The idle entry path over a CPU that decides as the aarch64 port does:
  /// a table from another firmware layout is withdrawn at boot, a state
  /// firmware turns down is withdrawn at first use, and the CPU waits
  /// either way.
  func testEntryPathOverTheArmDecisions() {
    let states = [
      CPUIdleState.architectural,
      CPUIdleState(
        deviceTree: .firmwareCall(0x0000_0001), entryLatencyUS: 40, exitLatencyUS: 60,
        minResidencyUS: 500, localTimerStops: false, losesContext: false)!,
      CPUIdleState(
        deviceTree: .firmwareCall(0x4000_0003), entryLatencyUS: 300, exitLatencyUS: 700,
        minResidencyUS: 5_000, localTimerStops: false, losesContext: true)!,
      // A state of the original layout in a table for extended firmware.
      CPUIdleState(
        deviceTree: .firmwareCall(0x8001_0004), entryLatencyUS: 900, exitLatencyUS: 900,
        minResidencyUS: 9_000, localTimerStops: false, losesContext: true)!,
    ]
    let ranges = [CPUIdleRange(start: 0, count: 4)!]
    let bookMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: IdleResidencyBook.byteCount(cpuCount: 1, widestCount: 4)!, alignment: 8)
    let withdrawalMemory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: IdleStateWithdrawals.byteCount(cpuCount: 1)!, alignment: 8)
    defer {
      bookMemory.deallocate()
      withdrawalMemory.deallocate()
    }
    states.withUnsafeBufferPointer { stateBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer),
          let book = IdleResidencyBook(initializing: bookMemory, cpuCount: 1, widestCount: 4),
          let withdrawals = IdleStateWithdrawals(initializing: withdrawalMemory, cpuCount: 1)
        else { return XCTFail() }
        let cpu = ModelArmCPU(features: features(extended: true))
        XCTAssertEqual(set.withdrawUnenterable(cpu: 0, port: cpu, withdrawals: withdrawals), 1)
        XCTAssertTrue(withdrawals.isWithdrawn(cpu: 0, state: 3))

        // The deepest request reaches firmware as the power-down state.
        let deep = set.enterIdle(
          cpu: 0, index: 3, port: cpu, book: book, withdrawals: withdrawals, bootNow: { 0 })
        XCTAssertEqual(deep?.state, 2)
        XCTAssertEqual(deep?.contextLost, true)
        XCTAssertEqual(cpu.asked, [0x4000_0003])

        // Firmware turns the power-down state down from now on.
        cpu.firmware = { state in
          state.losesContext ? .failure(.invalidParameters) : .woke(contextLost: false)
        }
        let turnedDown = set.enterIdle(
          cpu: 0, index: 3, port: cpu, book: book, withdrawals: withdrawals, bootNow: { 0 })
        XCTAssertEqual(turnedDown?.withdrew, true)
        XCTAssertEqual(turnedDown?.waitedInstead, true)
        XCTAssertEqual(cpu.waits, 1)
        let after = set.enterIdle(
          cpu: 0, index: 3, port: cpu, book: book, withdrawals: withdrawals, bootNow: { 0 })
        XCTAssertEqual(after?.state, 1)
        XCTAssertEqual(cpu.asked, [0x4000_0003, 0x4000_0003, 0x0000_0001])
        XCTAssertEqual(cpu.waits, 1)
      }
    }
  }
}
