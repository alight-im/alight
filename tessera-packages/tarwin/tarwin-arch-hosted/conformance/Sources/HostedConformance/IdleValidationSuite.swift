import TarwinArchHostedMachine
import TarwinArchHostedPower
import TarwinPower

// Supplemental hosted idle-entry evidence. Sections 12.7 and 26.1 are power
// architecture behavior rather than a separate section 34.1 catalog row. The
// case's `hosted.` prefix records that distinction while the chain itself is
// production: tarwin-power chooses, withdraws, falls back and accounts, and
// the hosted machine's idle firmware supplies admission, denial and wake.

private func idleVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

/// Install the two firmware states the case uses. The table is deliberately
/// small; what matters is that the deep state is a real firmware call whose
/// admission and rejection are machine state, not a closure in the harness.
private func installIdleConformanceStates(_ machine: HostedMachine) -> Bool {
  guard let retention = HostedIdleState(
    entryLatency: 1_000, wakeLatency: 3_000, minResidency: 10_000,
    localTimerStops: false, losesContext: false),
    let deep = HostedIdleState(
      entryLatency: 10_000, wakeLatency: 50_000, minResidency: 500_000,
      localTimerStops: true, losesContext: true)
  else { return false }
  return machine.installIdleStates([.architectural, retention, deep], cpus: 0..<machine.cpuCount)
}

/// Execute tarwin-power's idle entry path over the machine, including one
/// initial admission pass and one forced firmware rejection. Every result is
/// optional because failure to construct pinned production bookkeeping is a
/// not-verified harness fact, never a passing kernel behavior.
private func hostedIdleEntrySequence(
  _ context: HostedCaseContext
) -> (
  constructed: Bool, admissionExact: Bool, entryThroughFirmware: Bool,
  denialFallback: Bool, rejectionFallback: Bool
)? {
  let machine = context.machine
  guard machine.cpuCount >= 2, installIdleConformanceStates(machine),
    case .firmwareCall(let deepPowerState)? = machine.idleEntry(cpu: 0, index: 2),
    let deepState = CPUIdleState(
      deviceTree: .firmwareCall(deepPowerState), entryLatencyUS: 10,
      exitLatencyUS: 40, minResidencyUS: 500, localTimerStops: true,
      losesContext: true),
    let unsupportedState = CPUIdleState(
      deviceTree: .monitorWait(0x20), entryLatencyUS: 1, exitLatencyUS: 2,
      minResidencyUS: 4, localTimerStops: false, losesContext: false),
    let range = CPUIdleRange(start: 0, count: 3)
  else { return nil }

  let states: [CPUIdleState] = [.architectural, deepState, unsupportedState]
  let ranges = [CPUIdleRange](repeating: range, count: machine.cpuCount)
  return states.withUnsafeBufferPointer { stateBuffer in
    ranges.withUnsafeBufferPointer { rangeBuffer in
      guard let set = CPUIdleStateSet(states: stateBuffer, ranges: rangeBuffer),
        let bookBytes = IdleResidencyBook.byteCount(
          cpuCount: machine.cpuCount, widestCount: set.widestCount),
        let withdrawalBytes = IdleStateWithdrawals.byteCount(cpuCount: machine.cpuCount)
      else { return nil }
      let bookMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: bookBytes, alignment: 8)
      let withdrawalMemory = UnsafeMutableRawBufferPointer.allocate(
        byteCount: withdrawalBytes, alignment: 8)
      defer {
        bookMemory.deallocate()
        withdrawalMemory.deallocate()
      }
      guard let book = IdleResidencyBook(
        initializing: bookMemory, cpuCount: machine.cpuCount,
        widestCount: set.widestCount),
        let withdrawals = IdleStateWithdrawals(
          initializing: withdrawalMemory, cpuCount: machine.cpuCount)
      else { return nil }

      let port = HostedIdleEntryPort(machine: machine)
      guard let admission = context.onCPU(0, {
        (
          set.withdrawUnenterable(cpu: 0, port: port, withdrawals: withdrawals),
          withdrawals.isWithdrawn(cpu: 0, state: 1),
          withdrawals.isWithdrawn(cpu: 0, state: 2)
        )
      }), let withdrawnCount = admission.0 else { return nil }
      let admissionExact = withdrawnCount == 1 && !admission.1 && admission.2
      // State 1 remains usable after the x64-only state was withdrawn.
      _ = withdrawals.reinstate(cpu: 0)

      guard let normal = context.onCPU(0, {
        machine.sendReschedule(to: 0)
        return set.enterIdle(
          cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
          bootNow: { machine.counter() })
      }), let normalReport = normal else { return nil }
      let normalCalls = machine.idleFirmwareCalls(cpu: 0)
      let entryThroughFirmware = normalReport.state == 1 && normalReport.stay == .woken
        && !normalReport.waitedInstead && !normalReport.withdrew
        && normalCalls?.made == 1 && normalCalls?.invalid == 0
        && machine.idleFirmwareCalls(cpu: 1)?.made == 0

      // A one-shot denial is transient: the stay falls back to the
      // architectural wait, nothing is withdrawn, and the state entered
      // through firmware again once the denial was spent.
      guard machine.denyIdleFirmwareCalls(cpu: 0, count: 1),
        let denied = context.onCPU(0, {
          machine.sendReschedule(to: 0)
          return set.enterIdle(
            cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
            bootNow: { machine.counter() })
        }), let deniedReport = denied,
        let retried = context.onCPU(0, {
          machine.sendReschedule(to: 0)
          return set.enterIdle(
            cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
            bootNow: { machine.counter() })
        }), let retriedReport = retried
      else {
        return (true, admissionExact, entryThroughFirmware, false, false)
      }
      let deniedCalls = machine.idleFirmwareCalls(cpu: 0)
      let denialFallback = deniedReport.state == 1 && deniedReport.stay == .woken
        && deniedReport.waitedInstead && !deniedReport.withdrew
        && !withdrawals.isWithdrawn(cpu: 0, state: 1)
        && retriedReport.stay == .woken && !retriedReport.waitedInstead
        && !retriedReport.withdrew
        && deniedCalls?.made == 3 && deniedCalls?.denied == 1 && deniedCalls?.invalid == 0

      guard machine.setIdleFirmwareRejects(cpu: 0, index: 2, true),
        let rejected = context.onCPU(0, {
          machine.sendReschedule(to: 0)
          return set.enterIdle(
            cpu: 0, index: 1, port: port, book: book, withdrawals: withdrawals,
            bootNow: { machine.counter() })
        }), let rejectedReport = rejected
      else {
        return (true, admissionExact, entryThroughFirmware, denialFallback, false)
      }
      let rejectedCalls = machine.idleFirmwareCalls(cpu: 0)
      let rejectionFallback = rejectedReport.state == 1 && rejectedReport.stay == .woken
        && rejectedReport.waitedInstead && rejectedReport.withdrew
        && rejectedCalls?.made == 4 && rejectedCalls?.invalid == 1
      return (true, admissionExact, entryThroughFirmware, denialFallback, rejectionFallback)
    }
  }
}

func makeHostedIdleEntryCase() -> HostedCase {
  HostedCase(
    key: "hosted.power.idle-entry", suite: HostedSuiteName.power,
    title: "production idle admission entry withdrawal and fallback through hosted firmware",
    cpuCount: 2
  ) { context in
    guard let observed = hostedIdleEntrySequence(context) else {
      return .notVerified("the idle-state composition could not be constructed")
    }
    let rows = [
      "idle-entry\tproduction-admission-withdraws-unsupported\t" + idleVerdict(observed.admissionExact),
      "idle-entry\tnormal-entry-reaches-hosted-firmware\t" + idleVerdict(observed.entryThroughFirmware),
      "idle-entry\tfirmware-denial-falls-back-without-withdrawal\t" + idleVerdict(observed.denialFallback),
      "idle-entry\tfirmware-rejection-withdraws-and-falls-back\t" + idleVerdict(observed.rejectionFallback),
    ]
    let holds = observed.constructed && observed.admissionExact
      && observed.entryThroughFirmware && observed.denialFallback && observed.rejectionFallback
    let row = "power-behavior\tidle-entry-production-chain\t" + idleVerdict(holds)
    return holds
      ? .passed(
        "the production idle path entered and withdrew states through hosted firmware",
        rows: rows + [row])
      : .failed(
        "the hosted idle-entry chain violated admission fallback or accounting",
        rows: rows + [row])
  }
}
