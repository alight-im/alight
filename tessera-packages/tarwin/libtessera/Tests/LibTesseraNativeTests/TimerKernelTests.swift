import Foundation
import LibTesseraNative
import LibTesseraPortRings
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import Testing

// Section 31 row "Time", the timer objects of section 17.2, against the
// kernel's own timer pool (`TarwinIPCKernel.KernelTimerSpace`): the timer
// objects, their shards and heaps and the completions they reserve on a port
// are the kernel's, reached through the entry dispatcher and `TimerCalls`.
// The test is the clock and each CPU's timer interrupt: it sets the
// Monotonic instant and fires the shards.

extension ObjectKernel.Machine: TimerCallMachine {
  var wakeEntitled: Bool { kernel.wakeEntitled.load(ordering: .relaxed) }
  func timerDeadlineChanged(shard: Int, deadline: UInt64) {
    kernel.timerPrograms.wrappingAdd(1, ordering: .relaxed)
  }
}

/// The timer calls of a thread's trap.
enum TimerGate {
  static func carries(_ number: UInt64) -> Bool {
    number == TarwinCall.timerCreate || number == TarwinCall.timerSet
      || number == TarwinCall.timerSetPeriodic || number == TarwinCall.timerCancel
  }
}

extension PortGate {
  func timerCall(_ context: Context, _ number: UInt64, _ registers: CallRegisters) -> CallResult {
    // `Timer.setPeriodic` has seven words: where the instruction set passes
    // fewer in registers they come from the argument block, which the
    // kernel's adapter copies with the unprivileged primitive.
    var provider = UserCopyProvider(
      domain: TimerCalls(
        context: KernelTimerContext(
          calls: context, timers: UnsafePointer(kernel.timers), ports: UnsafePointer(kernel.ports))),
      primitive: context.machine.copy, userRange: context.machine.userRange)
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: context.machine.userRange, number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

extension ObjectKernel {
  private var timerContext: KernelTimerContext<Machine> {
    KernelTimerContext(
      calls: KernelCallContext(
        space: UnsafePointer(space), process: process,
        machine: Machine(kernel: self, threadSlot: 0, objectWait: false)),
      timers: UnsafePointer(timers), ports: UnsafePointer(ports))
  }

  /// Each CPU's timer interrupt, for its shard.
  func fireTimers() {
    let context = timerContext
    for shard in 0..<timers.pointee.shardCount { context.fire(shard: shard) }
  }

  /// The timer tick carrying out what closes and cancellations left pending,
  /// and the read epoch giving closed timers' storage back.
  func liveTimers() -> Int {
    let context = timerContext
    while timers.pointee.pendingCount != 0 { context.settle() }
    while space.pointee.reclaimer.outstandingCount != 0 { _ = space.pointee.reclaim(limit: 4) }
    _ = timers.pointee.reclaim()
    _ = timers.pointee.reclaim()
    return timers.pointee.timerCount
  }

  var armedShards: Int {
    (0..<timers.pointee.shardCount).count { timers.pointee.nextDeadline(shard: $0) != nil }
  }
}

private var everyISA: [CallISA] { [.aarch64, .x64, .rv64] }

private func poll(_ tessera: inout LibTessera<PortGate>, _ port: Handle, max: Int = 8) throws
  -> [Completion]
{
  var out = [Completion](repeating: Completion(), count: max)
  let count = try out.withUnsafeMutableBufferPointer {
    try tessera.portWait(port, out: $0, deadline: Deadline.poll)
  }
  return Array(out[..<count])
}

/// Section 17.2: a one-shot timer completes on its port when its deadline
/// is reached, not before, and once, saying when it fired.
@Test func aTimerCompletesOnItsPortAtItsDeadlineAndOnce() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    kernel.manualClock.store(1_000, ordering: .relaxed)
    var tessera = kernel.ports(thread: 0, isa: isa)
    let port = try tessera.portCreate()
    let timer = try tessera.timerCreate(clock: .monotonic)
    #expect(try tessera.handleInfo(timer).type == .timer)

    try tessera.timerSet(timer, deadline: 5_000, port: port, key: 9)
    #expect(kernel.armedShards == 1)
    #expect(kernel.timerPrograms.load(ordering: .relaxed) > 0)
    kernel.manualClock.store(4_999, ordering: .relaxed)
    kernel.fireTimers()
    #expect(try poll(&tessera, port).isEmpty)

    kernel.manualClock.store(5_003, ordering: .relaxed)
    kernel.fireTimers()
    let fired = try poll(&tessera, port)
    #expect(fired.count == 1)
    let completion = try #require(fired.first)
    #expect(completion.key == 9 && completion.kind == .timer && completion.error == nil)
    #expect(completion.result0 == 1 && completion.result1 == 5_003 && !completion.hasMore)
    #expect(completion.timestamp == 5_003)

    kernel.manualClock.store(50_000, ordering: .relaxed)
    kernel.fireTimers()
    #expect(try poll(&tessera, port).isEmpty)
    #expect(kernel.armedShards == 0)

    try tessera.handleClose(timer)
    #expect(kernel.liveTimers() == 0)
  }
}

/// A periodic timer keeps one completion on the port, marked MORE, that
/// counts the periods that passed since the last one was read.
@Test func aPeriodicTimerCountsThePeriodsNobodyRead() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    kernel.manualClock.store(1_000, ordering: .relaxed)
    var tessera = kernel.ports(thread: 0, isa: isa)
    let port = try tessera.portCreate()
    let timer = try tessera.timerCreate(clock: .boottime)
    try tessera.timerSetPeriodic(timer, first: 2_000, period: 100, port: port, key: 4)

    kernel.manualClock.store(2_000, ordering: .relaxed)
    kernel.fireTimers()
    let first = try poll(&tessera, port)
    #expect(first.map(\.key) == [4])
    #expect(first.allSatisfy { $0.kind == .timer && $0.hasMore && $0.error == nil })
    #expect(first.first?.result0 == 1)

    // Three periods pass before the next interrupt: one completion counts
    // them all.
    kernel.manualClock.store(2_300, ordering: .relaxed)
    kernel.fireTimers()
    let late = try poll(&tessera, port)
    #expect(late.count == 1)
    #expect(late.first?.result0 == 3 && late.first?.hasMore == true)
    #expect(late.first?.result1 == 2_300)
    #expect(try poll(&tessera, port).isEmpty)

    // While a completion waits unread the port holds only that one, and the
    // periods that pass behind it are counted into the next: none is lost.
    for instant in [UInt64(2_400), 2_500, 2_600] {
      kernel.manualClock.store(instant, ordering: .relaxed)
      kernel.fireTimers()
    }
    let waiting = try poll(&tessera, port)
    #expect(waiting.count == 1)
    kernel.manualClock.store(2_700, ordering: .relaxed)
    kernel.fireTimers()
    let caughtUp = try poll(&tessera, port)
    #expect(caughtUp.count == 1)
    #expect((waiting + caughtUp).reduce(0) { $0 + $1.result0 } == 4)

    // Cancelling ends the series: the arming is owed its last completion,
    // Cancelled and without MORE, and nothing fires afterwards.
    #expect(try tessera.timerCancel(timer))
    let last = try poll(&tessera, port)
    #expect(last.map(\.key) == [4])
    #expect(last.first?.error?.code == .cancelled && last.first?.hasMore == false)
    kernel.manualClock.store(9_000, ordering: .relaxed)
    kernel.fireTimers()
    #expect(try poll(&tessera, port).isEmpty)
    #expect(try !tessera.timerCancel(timer))
  }
}

/// Every arming is owed exactly one final completion: an arming that is
/// replaced or cancelled completes with `Cancelled`, and only the arming
/// that stands fires.
@Test func aReplacedOrCancelledArmingCompletesAsCancelled() throws {
  let kernel = ObjectKernel()
  kernel.manualClock.store(1_000, ordering: .relaxed)
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  let other = try tessera.portCreate()
  let timer = try tessera.timerCreate(clock: .monotonic)

  try tessera.timerSet(timer, deadline: 2_000, port: port, key: 1)
  // The second arming names another port; the first still ends on its own.
  try tessera.timerSet(timer, deadline: 3_000, port: other, key: 2)
  let replaced = try poll(&tessera, port)
  #expect(replaced.map(\.key) == [1])
  #expect(replaced.first?.error?.code == .cancelled && replaced.first?.kind == .timer)

  kernel.manualClock.store(2_500, ordering: .relaxed)
  kernel.fireTimers()
  #expect(try poll(&tessera, other).isEmpty)
  kernel.manualClock.store(3_000, ordering: .relaxed)
  kernel.fireTimers()
  let fired = try poll(&tessera, other)
  #expect(fired.map(\.key) == [2])
  #expect(fired.first?.error == nil)

  // Nothing is armed now, so there is nothing to cancel.
  #expect(try !tessera.timerCancel(timer))
  try tessera.timerSet(timer, deadline: 8_000, port: port, key: 3)
  #expect(try tessera.timerCancel(timer))
  let cancelled = try poll(&tessera, port)
  #expect(cancelled.map(\.key) == [3])
  #expect(cancelled.first?.error?.code == .cancelled)
  kernel.manualClock.store(9_000, ordering: .relaxed)
  kernel.fireTimers()
  #expect(try poll(&tessera, port).isEmpty)
}

/// `Port.cancel` reaches a timer's arming by its key, and closing the last
/// name of an armed timer withdraws the arming; neither fires later.
@Test func anArmingEndsWithItsKeyOrItsTimer() throws {
  let kernel = ObjectKernel()
  kernel.manualClock.store(1_000, ordering: .relaxed)
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  let byKey = try tessera.timerCreate(clock: .monotonic)
  let byClose = try tessera.timerCreate(clock: .monotonic)
  try tessera.timerSet(byKey, deadline: 2_000, port: port, key: 11)
  try tessera.timerSet(byClose, deadline: 2_000, port: port, key: 12)

  #expect(try tessera.portCancel(port, key: 11) == 1)
  try tessera.handleClose(byClose)
  #expect(kernel.liveTimers() == 1)
  let ended = try poll(&tessera, port)
  #expect(Set(ended.map(\.key)) == [11, 12])
  #expect(ended.allSatisfy { $0.error?.code == .cancelled })

  kernel.manualClock.store(5_000, ordering: .relaxed)
  kernel.fireTimers()
  #expect(try poll(&tessera, port).isEmpty)
  // The timer whose arming was cancelled by key is idle and can be armed
  // again.
  #expect(try !tessera.timerCancel(byKey))
  try tessera.timerSet(byKey, deadline: 6_000, port: port, key: 13)
  kernel.manualClock.store(6_000, ordering: .relaxed)
  kernel.fireTimers()
  #expect(try poll(&tessera, port).map(\.key) == [13])
}

/// What the kernel refuses, by the error LibTessera reports; a clock no
/// timer runs on and a period of zero never reach it.
@Test func timerCallsAreRefusedByTypeRightEntitlementAndLimit() throws {
  let kernel = ObjectKernel(timers: 2)
  kernel.manualClock.store(1_000, ordering: .relaxed)
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  let timer = try tessera.timerCreate(clock: .monotonic)

  var entries = tessera.gate.entries
  #expect(refusal { _ = try tessera.timerCreate(clock: .realtime) } == .invalidArgument)
  #expect(
    refusal { try tessera.timerSetPeriodic(timer, first: 2_000, period: 0, port: port, key: 1) }
      == .invalidArgument)
  #expect(tessera.gate.entries == entries)

  let event = try tessera.eventCreate()
  #expect(refusal { try tessera.timerSet(event, deadline: 2_000, port: port, key: 1) } == .wrongType)
  #expect(refusal { try tessera.timerSet(timer, deadline: 2_000, port: event, key: 1) } != nil)
  #expect(
    refusal { try tessera.timerSet(Handle(raw: 0x7777), deadline: 2_000, port: port, key: 1) }
      == .invalidHandle)
  #expect(refusal { _ = try tessera.timerCancel(event) } == .wrongType)

  // Arming and cancelling write the timer.
  let readOnly = try tessera.handleDuplicate(timer, rights: [.wait, .inspect])
  #expect(
    refusal { try tessera.timerSet(readOnly, deadline: 2_000, port: port, key: 1) }
      == .accessDenied)
  #expect(refusal { _ = try tessera.timerCancel(readOnly) } == .accessDenied)

  // Section 17.2 rule 2: a wake source needs `tessera.power.wake`, read at
  // each arming.
  #expect(
    refusal { try tessera.timerSet(timer, deadline: 2_000, options: .wake, port: port, key: 2) }
      == .notEntitled)
  kernel.wakeEntitled.store(true, ordering: .relaxed)
  try tessera.timerSet(timer, deadline: 2_000, options: .wake, port: port, key: 2)
  kernel.wakeEntitled.store(false, ordering: .relaxed)
  #expect(
    refusal { try tessera.timerSet(timer, deadline: 3_000, options: .wake, port: port, key: 3) }
      == .notEntitled)
  // The refused arming did not disturb the one that stands.
  kernel.manualClock.store(2_000, ordering: .relaxed)
  kernel.fireTimers()
  #expect(try poll(&tessera, port).map(\.key) == [2])

  // The pool is the limit, and a closed timer's place is taken again.
  let second = try tessera.timerCreate(clock: .boottime)
  entries = tessera.gate.entries
  #expect(refusal { _ = try tessera.timerCreate(clock: .monotonic) } != nil)
  #expect(tessera.gate.entries == entries + 1)
  try tessera.handleClose(second)
  #expect(kernel.liveTimers() == 1)
  let again = try tessera.timerCreate(clock: .monotonic)
  #expect(try tessera.handleInfo(again).type == .timer)
}

/// A thread asleep in `Port.wait` is woken by the completion of a timer
/// another thread armed, on the machine's real clock.
@Test func aFiringTimerWakesAThreadAsleepOnThePort() throws {
  let kernel = ObjectKernel()
  var tessera = kernel.ports(thread: 0)
  let port = try tessera.portCreate()
  let timer = try tessera.timerCreate(clock: .monotonic)
  let sleeper = Running { () -> [Completion] in
    var mine = kernel.ports(thread: 1)
    var out = [Completion](repeating: Completion(), count: 2)
    let count =
      (try? out.withUnsafeMutableBufferPointer {
        try mine.portWait(port, out: $0, deadline: Deadline.never)
      }) ?? 0
    return Array(out[..<count])
  }
  eventually { kernel.isBlocked(1) }
  let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000
  try tessera.timerSet(timer, deadline: deadline, port: port, key: 31)
  #expect(kernel.isBlocked(1))
  eventually {
    kernel.fireTimers()
    return kernel.armedShards == 0
  }
  let woken = try #require(sleeper.result())
  #expect(woken.map(\.key) == [31])
  #expect(woken.first?.result1 ?? 0 >= deadline)
}

/// Section 10.5: a timer written to a port's submission ring is armed by
/// the kernel on that port, and its completion is read from the completion
/// ring without another entry.
@Test func aTimerWrittenToTheRingFiresIntoTheRing() throws {
  for isa in everyISA {
    let kernel = ObjectKernel()
    kernel.manualClock.store(1_000, ordering: .relaxed)
    var tessera = kernel.ports(thread: 0, isa: isa)
    let memory = kernel.memory(bytes: Int(ProcessRings.length))
    let port = try tessera.portCreate(
      ring: PortRingDescriptor(
        memory: memory.handle, offset: 0, length: ProcessRings.length,
        entryCount: ProcessRings.entries))
    let koid = try tessera.handleInfo(port).objectId
    var rings = try #require(ProcessRings(port: port, koid: koid, pages: memory.pages))
    let once = try tessera.timerCreate(clock: .monotonic)
    let ticking = try tessera.timerCreate(clock: .monotonic)

    try rings.submit { ring in
      _ = try ring.timerSet(once, deadline: 2_000, key: 21)
      _ = try ring.timerSetPeriodic(ticking, first: 2_500, period: 500, key: 22)
      // A name that is no timer completes at once, with the error.
      _ = try ring.timerSet(port, deadline: 2_000, key: 23)
    }
    try tessera.portFlush(port)
    #expect(kernel.armedShards >= 1)
    var out = [Completion](repeating: Completion(), count: 8)
    func drain() throws -> [Completion] {
      let count = try out.withUnsafeMutableBufferPointer {
        try tessera.portWait(port, out: $0, deadline: Deadline.poll, rings: &rings)
      }
      return Array(out[..<count])
    }
    let refused = try drain()
    #expect(refused.map(\.key) == [23])
    #expect(refused.first?.error?.code == .wrongType)

    kernel.manualClock.store(3_100, ordering: .relaxed)
    kernel.fireTimers()
    let entries = tessera.gate.entries
    let fired = try drain()
    #expect(tessera.gate.entries == entries)
    #expect(fired.map(\.key).sorted() == [21, 22])
    #expect(fired.allSatisfy { $0.kind == .timer && $0.error == nil })
    let single = try #require(fired.first { $0.key == 21 })
    let periodic = try #require(fired.first { $0.key == 22 })
    #expect(single.result0 == 1 && !single.hasMore)
    // 2500 and 3000 have both passed.
    #expect(periodic.result0 == 2 && periodic.hasMore)

    #expect(try tessera.timerCancel(ticking))
    #expect(try drain().map(\.error?.code) == [.cancelled])
  }
}
