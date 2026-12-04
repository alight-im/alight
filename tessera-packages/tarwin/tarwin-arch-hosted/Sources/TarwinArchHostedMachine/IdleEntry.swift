import KCore

// How a CPU gets into an idle state (Tarwin.md sections 12.7 and 26.1). The
// kernel does not enter a state by its place in a table: it makes the call
// the firmware tables name for the state, with the parameter they give. On
// the hosted machine that is the firmware call of a PSCI platform, whose
// parameter is the power state the tree (`arm,psci-suspend-param`) and the
// ACPI tables (`_LPI`'s entry register) state. The firmware answers as
// firmware does: a parameter that is not a state of the calling CPU is
// invalid, a state can be one the firmware does not take although its
// tables describe it, and a call can be denied this once.

/// How a state is entered, in the shape of `IdleEntry` in tarwin-power.
public enum HostedIdleEntry: Equatable, Sendable {
  /// The wait every CPU has, whatever its table.
  case architectural
  /// The firmware call, with the state's power state.
  case firmwareCall(UInt32)
  /// MONITOR/MWAIT with a hint. The hosted machine has no such instruction.
  case monitorWait(UInt32)
  /// A read of a processor-control I/O port. The hosted machine has no
  /// I/O ports.
  case portRead(UInt16)
}

/// What became of a request to enter a state, in the shape of `IdleStay`
/// in tarwin-power.
public enum HostedIdleEntryStay: Equatable, Sendable {
  /// The CPU was in the state and runs again. With `contextLost` it was
  /// powered down: what it cached is gone, what the kernel left in its
  /// registers was kept.
  case stayed(contextLost: Bool)
  /// A wake was already pending: the CPU did not wait.
  case woken
  /// The state was not entered this time and nothing changed: the firmware
  /// denied the call, the CPU still held what the state would lose
  /// (`HostedIdleRefusal`), or the calling thread executes for no CPU.
  case refused
  /// The firmware or the machine does not take this state at all.
  case rejected
}

/// The firmware's own count of one CPU's idle calls.
public struct HostedIdleFirmwareCalls: Equatable, Sendable {
  /// Calls made, whatever their answer.
  public var made: UInt64 = 0
  /// Calls whose parameter was not a state the firmware takes on that CPU.
  public var invalid: UInt64 = 0
  /// Calls denied this once.
  public var denied: UInt64 = 0
  public init() {}
}

/// The power states of the machine's firmware: one number a state, the
/// same on every CPU that has the state and for as long as the machine
/// lasts, as a platform's states are. Firmware knows a state as its tables
/// state it, to the microsecond; states that differ only below that are one
/// power state.
final class HostedIdleFirmwareState: @unchecked Sendable {
  private struct Key: Hashable {
    let entry: UInt64
    let exit: UInt64
    let wake: UInt64
    let residency: UInt64
    let timerStops: Bool
    let losesContext: Bool
  }

  private let lock = HostMonitor()
  private var known: [Key: UInt32] = [:]

  private static func microseconds(_ ticks: UInt64) -> UInt64 {
    let (sum, overflow) = ticks.addingReportingOverflow(999)
    return overflow ? UInt64.max / 1_000 + 1 : sum / 1_000
  }

  /// The power state of each state of a table, zero for the architectural
  /// wait at its head. Nil, with nothing added, when the firmware would
  /// have more states than the 16 bits of a state identifier name.
  func powerStates(of states: [HostedIdleState]) -> [UInt32]? {
    lock.lock()
    defer { lock.unlock() }
    var added: [Key: UInt32] = [:]
    var row: [UInt32] = []
    row.reserveCapacity(states.count)
    for (position, state) in states.enumerated() {
      if position == 0, state == .architectural {
        row.append(0)
        continue
      }
      let key = Key(
        entry: Self.microseconds(state.entryLatency), exit: Self.microseconds(state.exitLatency),
        wake: Self.microseconds(state.wakeLatency),
        residency: Self.microseconds(state.minResidency),
        timerStops: state.localTimerStops, losesContext: state.losesContext)
      let identifier: UInt32
      if let found = known[key] ?? added[key] {
        identifier = found
      } else {
        identifier = UInt32(known.count + added.count + 1)
        guard identifier <= 0xFFFF else { return nil }
        added[key] = identifier
      }
      row.append(identifier | (state.losesContext ? 1 << 16 : 0))
    }
    for (key, identifier) in added { known[key] = identifier }
    return row
  }
}

extension HostedMachine {
  /// How the firmware tables say the state at `index` of a CPU's table is
  /// entered: the architectural wait, or the firmware call with the power
  /// state the tree and the ACPI tables give it. Nil for a CPU or an index
  /// outside the machine's tables.
  public func idleEntry(cpu: Int, index: Int) -> HostedIdleEntry? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let target = cpus[cpu]
    target.monitor.lock()
    defer { target.monitor.unlock() }
    guard index >= 0, index < target.idle.powerStates.count else { return nil }
    let powerState = target.idle.powerStates[index]
    return powerState == 0 ? .architectural : .firmwareCall(powerState)
  }

  /// The place in `cpu`'s table of the state the firmware knows by
  /// `powerState`. A table has at most `maximumIdleStateCount` states, so
  /// this reads no more than that whatever the machine holds. With the
  /// monitor of `cpu` held.
  private func idleIndex(of cpu: HostedCPU, powerState: UInt32) -> Int? {
    guard powerState != 0 else { return nil }
    return cpu.idle.powerStates.firstIndex(of: powerState)
  }

  /// Whether the calling CPU can enter a state described this way: the
  /// wait always, a firmware call when its parameter is the power state of
  /// one of the CPU's states, nothing else. This is what the tables say,
  /// not what the firmware will do: a state the firmware does not take
  /// (`setIdleFirmwareRejects`) is admitted here and rejected when entered.
  /// False on a thread that executes for no CPU.
  public func admitsIdleEntry(_ entry: HostedIdleEntry) -> Bool {
    guard let cpu = current() else { return false }
    switch entry {
    case .architectural: return true
    case .firmwareCall(let powerState):
      return cpu.monitor.withLock { idleIndex(of: cpu, powerState: powerState) != nil }
    case .monitorWait, .portRead: return false
    }
  }

  /// Puts the calling CPU in the state entered this way and returns when
  /// it runs again, as `enterIdleState` does for a place in the table.
  ///
  /// The architectural wait is entered whatever the CPU's table holds, and
  /// counted in the machine's residency counts when it is the table's
  /// first state. A firmware call is counted by the firmware
  /// (`idleFirmwareCalls`) and answered by it: a parameter that is not the
  /// power state of one of the calling CPU's states, or names a state the
  /// firmware does not take, is rejected; a call the firmware was told to
  /// deny is refused; otherwise the CPU enters the state, and a state that
  /// loses context is refused when the CPU still holds what it would lose.
  /// MONITOR/MWAIT and port reads are rejected.
  public func enterIdle(by entry: HostedIdleEntry) -> HostedIdleEntryStay {
    guard let cpu = current() else { return .refused }
    let result: HostedIdleResult
    switch entry {
    case .monitorWait, .portRead:
      return .rejected
    case .architectural:
      cpu.monitor.lock()
      let first = cpu.idle.states[0] == .architectural
      result = stay(of: cpu, in: .architectural, index: 0, counted: first)
    case .firmwareCall(let powerState):
      cpu.monitor.lock()
      cpu.idle.firmwareCalls.made &+= 1
      guard let index = idleIndex(of: cpu, powerState: powerState),
        cpu.idle.firmwareRejects & (1 << UInt64(index)) == 0
      else {
        cpu.idle.firmwareCalls.invalid &+= 1
        cpu.monitor.unlock()
        return .rejected
      }
      if cpu.idle.firmwareDenials != 0 {
        cpu.idle.firmwareDenials -= 1
        cpu.idle.firmwareCalls.denied &+= 1
        cpu.monitor.unlock()
        return .refused
      }
      cpu.monitor.unlock()
      // The table may be replaced between the firmware's answer and the
      // entry; the entry then answers for the table it finds.
      result = enterIdleState(index)
    }
    switch result {
    case .refused(.noSuchState): return .rejected
    case .refused: return .refused
    case .stayed(let stay): return stay.entered ? .stayed(contextLost: stay.contextLost) : .woken
    }
  }

  /// Makes the firmware of `cpu` take, or not take, the state at `index`
  /// of the CPU's table, whatever its tables say: firmware whose tables
  /// describe a state it does not implement. The tables are unchanged.
  /// Installing a table gives the CPU firmware that takes every state.
  /// False for a CPU or an index outside the tables, or for the
  /// architectural wait, which is not the firmware's.
  @discardableResult
  public func setIdleFirmwareRejects(cpu: Int, index: Int, _ rejects: Bool) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    target.monitor.lock()
    defer { target.monitor.unlock() }
    guard index >= 0, index < target.idle.powerStates.count, target.idle.powerStates[index] != 0
    else { return false }
    if rejects {
      target.idle.firmwareRejects |= 1 << UInt64(index)
    } else {
      target.idle.firmwareRejects &= ~(1 << UInt64(index))
    }
    return true
  }

  /// Makes the firmware deny the next `count` idle calls of `cpu` that it
  /// would otherwise take, as firmware does while something it waits for
  /// is pending. Replaces what was left of an earlier count. False for a
  /// CPU outside the machine.
  @discardableResult
  public func denyIdleFirmwareCalls(cpu: Int, count: UInt64) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    target.monitor.withLock { target.idle.firmwareDenials = count }
    return true
  }

  /// The firmware's count of a CPU's idle calls since the machine was
  /// made; nil for a CPU outside the machine.
  public func idleFirmwareCalls(cpu: Int) -> HostedIdleFirmwareCalls? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let target = cpus[cpu]
    return target.monitor.withLock { target.idle.firmwareCalls }
  }
}

/// One CPU's way into its idle states, member for member the
/// `IdleEntryPort` of tarwin-power over the hosted machine's own entry and
/// stay types; the conformance in a higher package converts the two enums.
public struct HostedIdleEntryPort: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }

  public func admits(_ entry: HostedIdleEntry) -> Bool { machine.admitsIdleEntry(entry) }
  public func enter(_ entry: HostedIdleEntry) -> HostedIdleEntryStay { machine.enterIdle(by: entry) }
}
