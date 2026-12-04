import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSched
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Timer objects on both clocks, armed straight through the table, with one
/// port large enough for every arming.
private final class ClockFixture: SignalPorts {
  let capacity: Int
  let source = KoidSource()
  let headers: UnsafeMutablePointer<ObjectHeader>
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let timerSlots: UnsafeMutableBufferPointer<TimerSlot>
  let portSlots: UnsafeMutableBufferPointer<PortSlot>
  var table: HandleTable
  var timers: TimerTable
  var queue: CompletionPort
  var minted = 0
  let portKoid: UInt64
  let portName: UInt64
  var names: [UInt64] = []
  var koids: [UInt64] = []

  init?(capacity: Int) {
    self.capacity = capacity
    headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: capacity + 1)
    cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity + 1)
    timerSlots = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: capacity)
    portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: capacity * 2)
    timerSlots.initialize(repeating: TimerSlot())
    portSlots.initialize(repeating: PortSlot())
    guard let port = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.port,
      maximumRights: TarwinRights.defaultCreated)
    else { return nil }
    portKoid = port.koid
    headers.initialize(to: port)
    minted = 1
    guard var table = HandleTable(storage: cells, salt: 3),
      let queue = CompletionPort(storage: portSlots)
    else { return nil }
    guard case .installed(let name) = table.install(
      UnsafePointer(headers), rights: TarwinRights.write)
    else { return nil }
    self.table = table
    timers = TimerTable(storage: timerSlots)
    self.queue = queue
    portName = name
  }

  deinit {
    for i in 0..<minted { (headers + i).deinitialize(count: 1) }
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    timerSlots.deinitialize()
    timerSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }

  /// A new timer object on `clock`; its index.
  @discardableResult
  func add(_ clock: TimerClock) -> Int {
    let header = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.timer,
      maximumRights: TarwinRights.defaultCreated)!
    let koid = header.koid
    (headers + minted).initialize(to: header)
    minted += 1
    precondition(timers.register(koid, clock: clock))
    guard case .installed(let name) = table.install(
      UnsafePointer(headers + minted - 1), rights: TarwinRights.defaultCreated)
    else { preconditionFailure() }
    names.append(name)
    koids.append(koid)
    return names.count - 1
  }

  /// Arm timer `index`; its completions carry `key`.
  func arm(
    _ index: Int, at deadline: UInt64, period: UInt64 = 0, slack: UInt64 = 0, wake: Bool = false,
    key: UInt64, now: UInt64 = 0
  ) {
    var ports = self
    let result = timers.arm(
      process: 7, source: names[index], first: deadline, period: period, slack: slack,
      wake: wake, wakeEntitled: true, destination: portName, key: key, table: table,
      at: now, ports: &ports)
    XCTAssertEqual(result, .armed)
  }

  func cancel(_ index: Int, now: UInt64 = 0) {
    var ports = self
    _ = timers.cancel(koids[index], at: now, ports: &ports)
  }

  func destroy(_ index: Int, now: UInt64 = 0) {
    var ports = self
    timers.unregister(koids[index], at: now, ports: &ports)
  }

  func fireDue(_ now: UInt64) {
    var ports = self
    timers.fireDue(now, ports: &ports)
  }

  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    id == portKoid ? body(&queue) : nil
  }

  func wake(port: UInt64, count: Int) {}

  /// The successful fires waiting on the port, in order: (key, fire instant).
  func fires() -> [[UInt64]] {
    var result: [[UInt64]] = []
    while let packet = queue.take() {
      if packet.error == 0 { result.append([packet.key, packet.result1]) }
    }
    return result
  }
}

private func clockNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private struct Generator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func below(_ bound: UInt64) -> UInt64 { next() % bound }
}

final class TimerClockTests: XCTestCase {
  /// §17.1: the Boot clock counts a sleep and the Monotonic clock does not,
  /// so the same deadline is past for one timer and still ahead for the other.
  func testASleepCarriesABootTimerPastItsDeadlineAndNotAMonotonicOne() {
    let f = ClockFixture(capacity: 4)!
    let monotonic = f.add(.monotonic)
    let boot = f.add(.boot)
    f.arm(monotonic, at: 5_000, key: 1)
    f.arm(boot, at: 5_000, key: 2)
    f.fireDue(1_000)
    XCTAssertEqual(f.fires(), [])
    f.timers.systemSlept(for: 10_000)
    f.fireDue(1_001)
    // The fire instant is on the timer's own clock.
    XCTAssertEqual(f.fires(), [[2, 11_001]])
    f.fireDue(4_999)
    XCTAssertEqual(f.fires(), [])
    f.fireDue(5_000)
    XCTAssertEqual(f.fires(), [[1, 5_000]])
  }

  /// A timer created through the call is on the clock the call names.
  func testTheClockOfTimerCreateDecidesWhatASleepDoes() {
    let f = CallFixture()!
    var calls = TimerCalls(context: f)
    let boot = f.invoke(&calls, TarwinCall.timerCreate, [1]).first
    let monotonic = f.invoke(&calls, TarwinCall.timerCreate, [0]).first
    let port = f.installPort()
    XCTAssertEqual(f.invoke(&calls, TarwinCall.timerSet, [boot, 9_000, 0, 0, port, 11]).status, 0)
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [monotonic, 9_000, 0, 0, port, 12]).status, 0)
    f.timers.systemSlept(for: 8_500)
    var ports = f
    f.timers.fireDue(1_000, ports: &ports)
    XCTAssertEqual(f.queue.take()?.key, 11)
    XCTAssertNil(f.queue.take())
  }

  /// While awake both clocks advance together, so the instant to program is
  /// the earlier of the two clocks' next windows, read on the Monotonic clock.
  func testTheProgrammedInstantCoversBothClocks() {
    let f = ClockFixture(capacity: 4)!
    let monotonic = f.add(.monotonic)
    let boot = f.add(.boot)
    f.timers.systemSlept(for: 700)
    f.arm(boot, at: 2_000, slack: 100, key: 1)
    XCTAssertEqual(f.timers.nextDeadline, 1_400)
    f.arm(monotonic, at: 1_200, key: 2)
    XCTAssertEqual(f.timers.nextDeadline, 1_200)
    f.cancel(monotonic)
    XCTAssertEqual(f.timers.nextDeadline, 1_400)
    // Another sleep brings the Boot deadline closer on the Monotonic clock,
    // and past it: then it is due at once.
    f.timers.systemSlept(for: 1_000)
    XCTAssertEqual(f.timers.nextDeadline, 400)
    f.timers.systemSlept(for: 1_000)
    XCTAssertEqual(f.timers.nextDeadline, 0)
    // Firing at the programmed instant leaves nothing due.
    f.fireDue(0)
    XCTAssertEqual(f.fires(), [[1, 2_700]])
    XCTAssertNil(f.timers.nextDeadline)
  }

  /// Timers due on different clocks at one turn fire in the order their
  /// deadlines passed.
  func testDueTimersOfBothClocksFireInDeadlineOrder() {
    let f = ClockFixture(capacity: 8)!
    f.timers.systemSlept(for: 1_000)
    // Boot deadlines 1_100, 1_300, 1_500 passed at Monotonic 100, 300, 500.
    for (key, deadline) in [(1, 1_300), (2, 1_100), (3, 1_500)] {
      f.arm(f.add(.boot), at: UInt64(deadline), key: UInt64(key))
    }
    for (key, deadline) in [(4, 400), (5, 200), (6, 600)] {
      f.arm(f.add(.monotonic), at: UInt64(deadline), key: UInt64(key))
    }
    f.fireDue(550)
    XCTAssertEqual(f.fires().map { $0[0] }, [2, 5, 1, 4, 3])
    f.fireDue(600)
    XCTAssertEqual(f.fires().map { $0[0] }, [6])
  }

  /// A periodic Boot timer counts the periods that ran out during a sleep.
  func testAPeriodicBootTimerCountsThePeriodsSleptThrough() {
    let f = ClockFixture(capacity: 2)!
    let timer = f.add(.boot)
    f.arm(timer, at: 1_000, period: 1_000, key: 9)
    f.timers.systemSlept(for: 4_500)
    f.fireDue(100)
    guard let packet = f.queue.take() else { return XCTFail("no fire after the sleep") }
    XCTAssertEqual(packet.result0, 4)
    XCTAssertEqual(packet.result1, 4_600)
    // The next expiration is the Boot instant 5_000: Monotonic 500.
    XCTAssertEqual(f.timers.nextDeadline, 500)
  }

  /// §17.2 rule 2: only wake sources set the wake alarm; the others are
  /// deferred by a sleep.
  func testOnlyWakeSourcesNameAWakeInstant() {
    let f = ClockFixture(capacity: 8)!
    let plain = f.add(.boot)
    let late = f.add(.boot)
    let early = f.add(.boot)
    f.arm(plain, at: 1_000, key: 1)
    XCTAssertNil(f.timers.nextWakeBoot)
    f.arm(late, at: 9_000, slack: 500, wake: true, key: 2)
    XCTAssertEqual(f.timers.nextWakeBoot, 9_500)
    f.arm(early, at: 4_000, wake: true, key: 3)
    XCTAssertEqual(f.timers.nextWakeBoot, 4_000)
    // Arming the same timer again without the mark withdraws it.
    f.arm(early, at: 4_000, key: 4)
    XCTAssertEqual(f.timers.nextWakeBoot, 9_500)
    f.arm(early, at: 3_000, wake: true, key: 5)
    XCTAssertEqual(f.timers.nextWakeBoot, 3_000)
    f.cancel(early)
    XCTAssertEqual(f.timers.nextWakeBoot, 9_500)
    f.destroy(late)
    XCTAssertNil(f.timers.nextWakeBoot)
    // The sleep the alarm did not shorten defers the plain timer to resume.
    f.timers.systemSlept(for: 50_000)
    f.fireDue(10)
    XCTAssertEqual(f.fires(), [[1, 50_010]])
  }

  /// A one-shot wake source is spent by its fire; a periodic one names its
  /// next expiration.
  func testFiringMovesTheWakeInstant() {
    let f = ClockFixture(capacity: 4)!
    let once = f.add(.boot)
    let periodic = f.add(.boot)
    f.arm(once, at: 1_000, wake: true, key: 1)
    f.arm(periodic, at: 2_000, period: 3_000, wake: true, key: 2)
    XCTAssertEqual(f.timers.nextWakeBoot, 1_000)
    f.fireDue(1_000)
    XCTAssertEqual(f.timers.nextWakeBoot, 2_000)
    f.fireDue(2_000)
    XCTAssertEqual(f.timers.nextWakeBoot, 5_000)
    f.cancel(periodic)
    XCTAssertNil(f.timers.nextWakeBoot)
  }

  /// A wake source on the Monotonic clock cannot be carried across its
  /// deadline by a sleep; the table reports it while it is armed so the
  /// kernel refuses the sleep, and never offers it as a wake instant.
  func testAMonotonicWakeSourceIsReportedWhileArmed() {
    let f = ClockFixture(capacity: 4)!
    let once = f.add(.monotonic)
    let periodic = f.add(.monotonic)
    XCTAssertEqual(f.timers.monotonicWakeSources, 0)
    f.arm(once, at: 1_000, wake: true, key: 1)
    f.arm(periodic, at: 500, period: 500, wake: true, key: 2)
    XCTAssertEqual(f.timers.monotonicWakeSources, 2)
    XCTAssertNil(f.timers.nextWakeBoot)
    f.fireDue(1_000)
    XCTAssertEqual(f.timers.monotonicWakeSources, 1)
    f.arm(periodic, at: 5_000, period: 500, key: 3)
    XCTAssertEqual(f.timers.monotonicWakeSources, 0)
    f.arm(once, at: 6_000, wake: true, key: 4)
    f.destroy(once)
    XCTAssertEqual(f.timers.monotonicWakeSources, 0)
  }

  /// Random histories of arming, cancelling, destroying, sleeping and firing
  /// against a direct statement: a timer fires at the first turn at which
  /// its clock has reached its deadline, the programmed instant is the
  /// earliest window end, and the wake instant the earliest among Boot wake
  /// sources.
  func testRandomHistoriesAgreeWithADirectStatement() {
    struct Model {
      var clock: TimerClock
      var alive = true
      var armed = false
      var deadline: UInt64 = 0, slack: UInt64 = 0, period: UInt64 = 0, key: UInt64 = 0
      var wake = false
    }
    var random = Generator(state: 0x7A11)
    for _ in 0..<40 {
      let capacity = 24
      let f = ClockFixture(capacity: capacity)!
      var models: [Model] = []
      var now: UInt64 = 0
      var slept: UInt64 = 0
      var nextKey: UInt64 = 1
      for _ in 0..<400 {
        switch random.below(10) {
        case 0 where models.count < capacity:
          let clock: TimerClock = random.below(2) == 0 ? .monotonic : .boot
          f.add(clock)
          models.append(Model(clock: clock))
        case 1...4 where !models.isEmpty:
          let index = Int(random.below(UInt64(models.count)))
          guard models[index].alive else { continue }
          let base = models[index].clock == .boot ? now + slept : now
          let deadline = base + 1 + random.below(400)
          let period = random.below(3) == 0 ? 1 + random.below(200) : 0
          let slack = random.below(2) == 0 ? random.below(100) : 0
          let wake = random.below(2) == 0
          f.arm(
            index, at: deadline, period: period, slack: slack, wake: wake, key: nextKey, now: now)
          models[index].armed = true
          models[index].deadline = deadline
          models[index].period = period
          models[index].slack = slack
          models[index].wake = wake
          models[index].key = nextKey
          nextKey += 1
        case 5 where !models.isEmpty:
          let index = Int(random.below(UInt64(models.count)))
          guard models[index].alive else { continue }
          f.cancel(index, now: now)
          models[index].armed = false
        case 6 where !models.isEmpty && random.below(4) == 0:
          let index = Int(random.below(UInt64(models.count)))
          guard models[index].alive else { continue }
          f.destroy(index, now: now)
          models[index].alive = false
          models[index].armed = false
        case 7:
          let duration = random.below(600)
          f.timers.systemSlept(for: duration)
          slept += duration
        default:
          now += random.below(150)
          f.fireDue(now)
          var expected: [(UInt64, UInt64, UInt64)] = []  // order, key, instant
          for index in models.indices where models[index].armed {
            let instant = models[index].clock == .boot ? now + slept : now
            guard models[index].deadline <= instant else { continue }
            let passedAt =
              models[index].clock == .boot
              ? (models[index].deadline > slept ? models[index].deadline - slept : 0)
              : models[index].deadline
            expected.append((passedAt, models[index].key, instant))
            if models[index].period == 0 {
              models[index].armed = false
            } else {
              let periods = (instant - models[index].deadline) / models[index].period + 1
              models[index].deadline += periods * models[index].period
            }
          }
          var fired: [UInt64: UInt64] = [:]
          var order: [UInt64] = []
          while let packet = f.queue.take() {
            guard packet.error == 0 else { continue }
            fired[packet.key] = packet.result1
            order.append(packet.key)
          }
          XCTAssertEqual(
            fired, Dictionary(uniqueKeysWithValues: expected.map { ($0.1, $0.2) }))
          // Deadline order, where the model's deadlines differ.
          let passed = Dictionary(uniqueKeysWithValues: expected.map { ($0.1, $0.0) })
          for (earlier, later) in zip(order, order.dropFirst()) {
            XCTAssertLessThanOrEqual(passed[earlier] ?? 0, passed[later] ?? .max)
          }
        }
        // Cancelled completions of replaced armings; every fire was read above.
        while f.queue.take() != nil {}
        var programmed: UInt64?
        var wake: UInt64?
        var monotonicWake = 0
        for model in models where model.armed {
          let end = model.deadline + model.slack
          let instant = model.clock == .boot ? (end > slept ? end - slept : 0) : end
          programmed = min(programmed ?? .max, instant)
          guard model.wake else { continue }
          if model.clock == .boot { wake = min(wake ?? .max, end) } else { monotonicWake += 1 }
        }
        XCTAssertEqual(f.timers.nextDeadline, programmed)
        XCTAssertEqual(f.timers.nextWakeBoot, wake)
        XCTAssertEqual(f.timers.monotonicWakeSources, monotonicWake)
      }
    }
  }

  /// §17.2 rule 1: the calling thread's class caps the slack its timers may
  /// carry. A UserInteractive thread that states 10 ms of slack arms a
  /// coalescing window of at most 1 ms.
  func testTheCallerClassCapsStatedSlack() {
    let f = CallFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.invoke(&calls, TarwinCall.timerCreate, [0]).first
    let port = f.installPort()
    f.schedulingClass = SchedClass.interactive
    let deadline: UInt64 = 1_000_000_000
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [timer, deadline, 10_000_000, 0, port, 1]).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, deadline + 1_000_000)
    // Without a class the stated slack stands as it is.
    f.schedulingClass = nil
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [timer, deadline, 10_000_000, 0, port, 1]).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, deadline + 10_000_000)
    // Slack below the cap is never widened.
    f.schedulingClass = SchedClass.interactive
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [timer, deadline, 500_000, 0, port, 1]).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, deadline + 500_000)
  }

  /// §17.2 rule 1: a Deadline thread's timers are precise whatever slack is
  /// stated, and precise slack (0) stays precise in every class.
  func testDeadlineClassTimersArePreciseAndStatedPrecisionStands() {
    let f = CallFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.invoke(&calls, TarwinCall.timerCreate, [0]).first
    let port = f.installPort()
    let deadline: UInt64 = 1_000_000_000
    f.schedulingClass = SchedClass.deadline
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [timer, deadline, 10_000_000, 0, port, 1]).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, deadline)
    f.schedulingClass = SchedClass.background
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [timer, deadline, 0, 0, port, 1]).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, deadline)
  }

  /// §17.2 rule 1: the Background band is ten percent of the interval, at
  /// most one second — the period for a periodic timer, the span from
  /// arming to the deadline for a one-shot.
  func testTheBackgroundBandFollowsTheInterval() {
    let f = CallFixture()!
    var calls = TimerCalls(context: f)
    let timer = f.invoke(&calls, TarwinCall.timerCreate, [0]).first
    let port = f.installPort()
    f.schedulingClass = SchedClass.background
    // Periodic, period 200 ms: the cap is 20 ms, not the stated second.
    XCTAssertEqual(
      f.invoke(
        &calls, TarwinCall.timerSetPeriodic, [timer, 100_000_000, 200_000_000, 1_000_000_000, 0, port, 1]
      ).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, 120_000_000)
    // Periodic, period 30 s: the cap is the one-second ceiling, not 3 s.
    XCTAssertEqual(
      f.invoke(
        &calls, TarwinCall.timerSetPeriodic,
        [timer, 100_000_000, 30_000_000_000, 60_000_000_000, 0, port, 1]
      ).status, 0)
    XCTAssertEqual(f.timers.nextDeadline, 100_000_000 + 1_000_000_000)
    // One-shot 100 ms ahead: the cap is 10 ms. The fixture arms at instant 0.
    let oneShot = f.invoke(&calls, TarwinCall.timerCreate, [0]).first
    XCTAssertEqual(
      f.invoke(&calls, TarwinCall.timerSet, [oneShot, 100_000_000, 500_000_000, 0, port, 2]).status,
      0)
    XCTAssertEqual(f.timers.nextDeadline, 100_000_000 + 10_000_000)
  }

  /// Arming and cancelling a wake source that becomes the earliest, and
  /// reading the wake instant, go through the heaps: the cost follows the
  /// logarithm of the armed timers, never their number. Sixteen times as
  /// many armed wake sources on both clocks cost less than twice as much.
  func testWakeSourceCostFollowsTheHeapDepth() {
    func measure(others: Int) -> UInt64 {
      let f = ClockFixture(capacity: others + 1)!
      for i in 0..<others {
        let clock: TimerClock = i % 2 == 0 ? .boot : .monotonic
        f.arm(
          f.add(clock), at: 1_000_000 + UInt64(i) * 7, slack: UInt64(i % 13), wake: true,
          key: UInt64(i))
      }
      let probe = f.add(.boot)
      var best = UInt64.max
      var sink: UInt64 = 0
      for _ in 0..<7 {
        let start = clockNanoseconds()
        for round in 0..<2_000 {
          f.arm(probe, at: 500 + UInt64(round), wake: true, key: 1)
          sink &+= f.timers.nextWakeBoot ?? 0
          sink &+= f.timers.nextDeadline ?? 0
          f.cancel(probe)
          while f.queue.take() != nil {}
        }
        best = min(best, clockNanoseconds() - start)
      }
      XCTAssertNotEqual(sink, 0)
      return best
    }
    let few = measure(others: 1_024)
    let many = measure(others: 16_384)
    print(
      "timer wake-source arm+read+cancel x2000: \(few) ns with 1024 armed, \(many) ns with 16384")
    XCTAssertLessThan(many, few * 2, "wake-source cost grew with the number of armed timers")
  }
}

/// The timer calls over a table, for the test that goes through
/// `Timer.create`.
private final class CallFixture: TimerCaller, SignalPorts {
  let source = KoidSource()
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 8)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let timerSlots = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 4)
  let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 8)
  var table: HandleTable
  var timers: TimerTable
  var queue: CompletionPort
  var minted = 0
  var wakeEntitled = false
  var schedulingClass: UInt8?
  var callerSchedulingClass: UInt8? { schedulingClass }
  let portKoid: UInt64

  init?() {
    timerSlots.initialize(repeating: TimerSlot())
    portSlots.initialize(repeating: PortSlot())
    let port = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.port,
      maximumRights: TarwinRights.defaultCreated)!
    portKoid = port.koid
    headers.initialize(to: port)
    minted = 1
    guard let table = HandleTable(storage: cells, salt: 3),
      let queue = CompletionPort(storage: portSlots)
    else { return nil }
    self.table = table
    timers = TimerTable(storage: timerSlots)
    self.queue = queue
  }
  deinit {
    for i in 0..<minted { (headers + i).deinitialize(count: 1) }
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    timerSlots.deinitialize()
    timerSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
  }

  func installPort() -> UInt64 {
    guard case .installed(let name) = table.install(
      UnsafePointer(headers), rights: TarwinRights.write)
    else { fatalError() }
    return name
  }
  func withNewTimer(
    clock: UInt64,
    _ body: (UnsafePointer<ObjectHeader>, inout TimerTable, inout HandleTable) -> CallResult
  ) -> CallResult {
    let header = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.timer,
      maximumRights: TarwinRights.defaultCreated)!
    (headers + minted).initialize(to: header)
    minted += 1
    return body(UnsafePointer(headers + minted - 1), &timers, &table)
  }
  func withTimers<R>(
    source: UInt64,
    _ body: (UInt64, borrowing HandleTable, inout TimerTable, inout CallFixture, UInt64) -> R
  ) -> R {
    var this = self
    return body(7, table, &timers, &this, 0)
  }
  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    id == portKoid ? body(&queue) : nil
  }
  func wake(port: UInt64, count: Int) {}
  func invoke(_ calls: inout TimerCalls<CallFixture>, _ number: UInt64, _ words: [UInt64])
    -> CallResult
  {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }
}
