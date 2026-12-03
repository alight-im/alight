import TarwinCounterCalls
import TarwinCounters
import TarwinSyscall
import TarwinTrace
import Testing

/// Counters that advance when the test says events happened in user mode
/// or in the kernel.
final class Unit {
  var selections: [CounterSelection?]
  var values: [UInt64]
  var running: [Bool]
  init(count: Int) {
    selections = Array(repeating: nil, count: count)
    values = Array(repeating: 0, count: count)
    running = Array(repeating: false, count: count)
  }
  func run(_ events: UInt64, kernel: Bool) {
    for index in values.indices {
      guard running[index], let selection = selections[index],
        kernel ? selection.kernel : selection.user
      else { continue }
      values[index] &+= events
    }
  }
}

struct UnitHardware: CounterHardware {
  let unit: Unit
  var slots: UInt8 { UInt8(unit.values.count) }
  var overflowInterrupt: Bool { false }
  func width(_ slot: UInt8) -> UInt8 { 64 }
  mutating func claim(_ selection: CounterSelection, busy: UInt64) -> UInt8? {
    for index in unit.values.indices where busy & (1 << UInt64(index)) == 0 {
      unit.selections[index] = selection
      return UInt8(index)
    }
    return nil
  }
  mutating func start(_ slot: UInt8, value: UInt64, interrupt: Bool) {
    unit.values[Int(slot)] = value
    unit.running[Int(slot)] = true
  }
  mutating func stop(_ slot: UInt8) { unit.running[Int(slot)] = false }
  func read(_ slot: UInt8) -> UInt64 { unit.values[Int(slot)] }
  mutating func overflowed() -> UInt64 { 0 }
  mutating func release(_ slot: UInt8) { unit.selections[Int(slot)] = nil }
}

final class Machine {
  let memory: UnsafeMutableRawBufferPointer
  let sessions: CounterSessions
  init?() {
    guard let bytes = CounterSessions.regionBytes(capacity: 64) else { return nil }
    memory = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 64)
    guard let sessions = CounterSessions(region: memory, capacity: 64) else {
      memory.deallocate()
      return nil
    }
    self.sessions = sessions
  }
  deinit { memory.deallocate() }
}

// §28.3 end to end: the calls of a session object count on the CPU's
// counters, for the session's own target, and only for its owner.

@Test func anOwnersProcessSessionCountsItsProcessThroughTheCalls() throws {
  let machine = try #require(Machine())
  let unit = Unit(count: 2)
  var cpu = CpuCounters(hardware: UnitHardware(unit: unit), sessions: machine.sessions)
  guard var session = createOwnedPerformanceSession(TarwinCall.performanceSessionCreate, .process, 40, 7, 7)
  else {
    Issue.record("no session object")
    return
  }
  let instructions = try #require(CounterSelection(event: .instructions))
  cpu.switched(thread: 400, process: 40)

  // Reading before starting is zero; another caller gets nothing.
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionRead, &session, caller: 7, selection: nil, on: &cpu,
      elsewhere: {}) == 0)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStart, &session, caller: 8, selection: instructions,
      on: &cpu, elsewhere: {}) == nil)
  #expect(cpu.scheduledCount == 0)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStart, &session, caller: 7, selection: instructions,
      on: &cpu, elsewhere: {}) == 0)
  // Started twice is refused and takes no second counter.
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStart, &session, caller: 7, selection: instructions,
      on: &cpu, elsewhere: {}) == nil)
  #expect(cpu.scheduledCount == 1)

  unit.run(1_000, kernel: false)
  unit.run(300, kernel: true)
  cpu.switched(thread: 500, process: 50)  // another process
  unit.run(9_000, kernel: false)
  cpu.switched(thread: 401, process: 40)
  unit.run(24, kernel: false)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionRead, &session, caller: 8, selection: nil, on: &cpu,
      elsewhere: {}) == nil)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionRead, &session, caller: 7, selection: nil, on: &cpu,
      elsewhere: {}) == 1_024)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStop, &session, caller: 7, selection: nil, on: &cpu,
      elsewhere: {}) == 0)
  #expect(cpu.scheduledCount == 0)
  unit.run(77, kernel: false)
  // The total stays readable, and a second start adds to it.
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionRead, &session, caller: 7, selection: nil, on: &cpu,
      elsewhere: {}) == 1_024)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStart, &session, caller: 7, selection: instructions,
      on: &cpu, elsewhere: {}) == 0)
  unit.run(6, kernel: false)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionRead, &session, caller: 7, selection: nil, on: &cpu,
      elsewhere: {}) == 1_030)
  // Destroying the object frees its counter whoever closes the handle.
  #expect(performanceSessionDestroyed(&session, on: &cpu, elsewhere: {}))
  #expect(cpu.scheduledCount == 0 && machine.sessions.targeted == 0)
  #expect(!performanceSessionDestroyed(&session, on: &cpu, elsewhere: {}))
}

@Test func anOwnersSessionCannotCountTheKernelAndASystemSessionCan() throws {
  let machine = try #require(Machine())
  let unit = Unit(count: 2)
  var cpu = CpuCounters(hardware: UnitHardware(unit: unit), sessions: machine.sessions)
  let withKernel = try #require(CounterSelection(event: .cycles, user: true, kernel: true))
  cpu.switched(thread: 400, process: 40)

  guard var own = createOwnedPerformanceSession(TarwinCall.performanceSessionCreate, .thread, 400, 7, 7)
  else {
    Issue.record("no session object")
    return
  }
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStart, &own, caller: 7, selection: withKernel, on: &cpu,
      elsewhere: {}) == nil)
  #expect(cpu.scheduledCount == 0)

  guard var system = PerformanceSession(target: 0, scope: .system, owner: 7)
  else {
    Issue.record("no session object")
    return
  }
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStart, &system, caller: 7, selection: withKernel, on: &cpu,
      elsewhere: {}) == 0)
  unit.run(100, kernel: true)
  cpu.switched(thread: 900, process: 90)
  unit.run(11, kernel: false)
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionRead, &system, caller: 7, selection: nil, on: &cpu,
      elsewhere: {}) == 111)

  // A stop that another CPU still counts for asks the other CPUs first.
  let far = Unit(count: 2)
  var other = CpuCounters(hardware: UnitHardware(unit: far), sessions: machine.sessions)
  other.reap()
  far.run(1_000, kernel: true)
  var asked = 0
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionStop, &system, caller: 7, selection: nil, on: &cpu,
      elsewhere: {
        asked += 1
        other.reap()
      }) == 0)
  #expect(asked == 1)
  #expect(system.total == 1_111)
  #expect(other.scheduledCount == 0)
  // A call that is not a session call does nothing.
  #expect(
    performanceSessionCall(
      TarwinCall.performanceSessionCreate, &system, caller: 7, selection: withKernel, on: &cpu,
      elsewhere: {}) == nil)
}
