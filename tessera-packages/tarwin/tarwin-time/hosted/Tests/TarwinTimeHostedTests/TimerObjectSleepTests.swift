import Foundation
import TarwinABI
import TarwinArchHostedMachine
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import TarwinTime
import TarwinTimeHosted
import XCTest

private let clockResource: UInt64 = 0x436c_6f63_6b
private let powerResource: UInt64 = 0x506f_7765_72
private let second: UInt64 = 1_000_000_000

/// The kernel's table of timer objects (`TarwinIPCObservers.TimerTable`),
/// armed straight through the table, with one port that holds every
/// completion.
private final class TimerObjects: SignalPorts {
  let source = KoidSource()
  let headers: UnsafeMutablePointer<ObjectHeader>
  let cells: UnsafeMutableBufferPointer<HandleCell>
  let timerSlots: UnsafeMutableBufferPointer<TarwinIPCObservers.TimerSlot>
  let portSlots: UnsafeMutableBufferPointer<PortSlot>
  var table: HandleTable
  var timers: TimerTable
  var queue: CompletionPort
  var minted = 0
  let portKoid: UInt64
  let portName: UInt64
  var names: [UInt64] = []

  init?(capacity: Int) {
    headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: capacity + 1)
    cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity + 1)
    timerSlots = UnsafeMutableBufferPointer.allocate(capacity: capacity)
    portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: capacity * 2)
    timerSlots.initialize(repeating: TarwinIPCObservers.TimerSlot())
    portSlots.initialize(repeating: PortSlot())
    guard
      let port = ObjectHeader(
        source: source, ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)
    else { return nil }
    portKoid = port.koid
    headers.initialize(to: port)
    minted = 1
    guard var table = HandleTable(storage: cells, salt: 3),
      let queue = CompletionPort(storage: portSlots)
    else { return nil }
    guard
      case .installed(let name) = table.install(UnsafePointer(headers), rights: TarwinRights.write)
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

  /// A new timer object on `clock`, armed for `deadline`; its completion
  /// carries `key`.
  func arm(
    _ clock: TimerClock, at deadline: UInt64, slack: UInt64 = 0, wake: Bool = false, key: UInt64,
    now: UInt64
  ) {
    let header = ObjectHeader(
      source: source, ownerJob: 1, kind: TarwinKind.timer,
      maximumRights: TarwinRights.defaultCreated)!
    let koid = header.koid
    (headers + minted).initialize(to: header)
    minted += 1
    precondition(timers.register(koid, clock: clock))
    guard
      case .installed(let name) = table.install(
        UnsafePointer(headers + minted - 1), rights: TarwinRights.defaultCreated)
    else { preconditionFailure() }
    names.append(name)
    var ports = self
    let result = timers.arm(
      process: 7, source: name, first: deadline, period: 0, slack: slack, wake: wake,
      wakeEntitled: true, destination: portName, key: key, table: table, at: now, ports: &ports)
    XCTAssertEqual(result, .armed)
  }

  func fireDue(_ now: UInt64) {
    var ports = self
    timers.fireDue(now, ports: &ports)
  }

  func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    id == portKoid ? body(&queue) : nil
  }

  func wake(port: UInt64, count: Int) {}

  /// The keys of the timers that have fired since the last look, sorted.
  func fired() -> [UInt64] {
    var result: [UInt64] = []
    while let packet = queue.take() { if packet.error == 0 { result.append(packet.key) } }
    return result.sorted()
  }

  /// What the table owes a sleep.
  func include(in owed: inout SystemSleepTimers, at now: SystemTime) {
    owed.includeTimerObjects(
      nextWakeBoot: timers.nextWakeBoot, monotonicWakeSources: timers.monotonicWakeSources,
      at: now)
  }
}

/// Tarwin.md section 17.2 rule 2 on the hosted machine: the kernel's timer
/// objects decide when a system sleep ends, and the sleep decides which of
/// them are due after it.
final class TimerObjectSleepTests: XCTestCase {
  private func boot() throws -> (HostedMachine, HostedTimekeeper) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 777)))
    let keeper = try XCTUnwrap(
      machine.run(cpu: 0) {
        try? HostedTimekeeper(
          boot: machine, clockResource: clockResource, powerResource: powerResource,
          wait: { machine.advanceCounter(by: $0) })
      } ?? nil)
    return (machine, keeper)
  }

  /// The suspending CPU's deepest idle: ended by the machine's wake alarm,
  /// or, with no alarm, by a device `otherwise` seconds on.
  private func park(_ machine: HostedMachine, alarm: UInt64?, otherwise: UInt64 = 0) {
    let prior = machine.maskInterrupts()
    let end = alarm ?? machine.counter() + otherwise * second
    machine.armWakeAlarm(end, target: 0)
    let host = Thread { machine.advanceCounter(by: end - machine.counter()) }
    host.start()
    machine.waitForWake()
    machine.cancelWakeAlarm()
    machine.restoreInterrupts(prior)
  }

  func testAWakeTimerObjectEndsTheSleepAndOthersAreDeferredThroughIt() throws {
    let (machine, keeper) = try boot()
    let objects = try XCTUnwrap(TimerObjects(capacity: 16))
    machine.run(cpu: 0) {
      machine.advanceCounter(by: second)
      let before = keeper.now()!
      let m = before.monotonic, b = before.boot
      // On Boot: a wake source 30 s on with 2 s of slack, a later one, and
      // two that are no wake source, one before and one after the wake.
      objects.arm(.boot, at: b + 30 * second, slack: 2 * second, wake: true, key: 1, now: m)
      objects.arm(.boot, at: b + 90 * second, wake: true, key: 2, now: m)
      objects.arm(.boot, at: b + 10 * second, key: 3, now: m)
      objects.arm(.boot, at: b + 40 * second, key: 4, now: m)
      // On Monotonic, no wake source: 20 s of being awake on.
      objects.arm(.monotonic, at: m + 20 * second, key: 5, now: m)

      var armedFor: UInt64??
      let outcome = keeper.sleep(
        authorizedBy: powerResource,
        timers: { owed, _, _, now in objects.include(in: &owed, at: now) },
        park: { alarm in
          armedFor = .some(alarm)
          self.park(machine, alarm: alarm)
        },
        afterWake: { _, slept in objects.timers.systemSlept(for: slept) })
      // The alarm is the end of the wake source's window: the timer that is
      // no wake source did not end the sleep ten seconds in.
      XCTAssertEqual(outcome, .slept(32 * second))
      XCTAssertNotNil(armedFor ?? nil, "the sleep was entered with an alarm")
      let after = keeper.now()!
      XCTAssertEqual(after.monotonic, m)
      XCTAssertEqual(after.boot, b + 32 * second)

      // The first turn after the sleep fires what the sleep made due on
      // Boot, deferred or not, and nothing on Monotonic.
      objects.fireDue(after.monotonic)
      XCTAssertEqual(objects.fired(), [1, 3])

      // Awake, the CPU's timer is programmed from the table's next
      // deadline: the Boot timer 8 s on comes before the Monotonic one.
      XCTAssertEqual(
        TimerWakePlan.atMonotonic(objects.timers.nextDeadline, at: after),
        .atBoot(b + 40 * second))
      machine.advanceCounter(by: 8 * second)
      objects.fireDue(keeper.now()!.monotonic)
      XCTAssertEqual(objects.fired(), [4])
      let awake = keeper.now()!
      XCTAssertEqual(
        TimerWakePlan.atMonotonic(objects.timers.nextDeadline, at: awake),
        .atBoot(awake.boot + 12 * second), "Monotonic did not count the sleep")
      machine.advanceCounter(by: 12 * second)
      objects.fireDue(keeper.now()!.monotonic)
      XCTAssertEqual(objects.fired(), [5])
    }
  }

  func testASleepIsNotEnteredOverAWakeItCannotKeep() throws {
    let (machine, keeper) = try boot()
    let objects = try XCTUnwrap(TimerObjects(capacity: 16))
    machine.run(cpu: 0) {
      machine.advanceCounter(by: second)
      let start = keeper.now()!
      var parked = 0
      let sleep = {
        keeper.sleep(
          authorizedBy: powerResource,
          timers: { owed, _, _, now in objects.include(in: &owed, at: now) },
          park: { alarm in
            parked += 1
            self.park(machine, alarm: alarm, otherwise: 3)
          },
          afterWake: { _, slept in objects.timers.systemSlept(for: slept) })
      }
      // A wake source on Monotonic: its clock would stop for the sleep.
      objects.arm(.monotonic, at: start.monotonic + 5 * second, wake: true, key: 1, now: start.monotonic)
      XCTAssertEqual(sleep(), .monotonicWakeSource)
      XCTAssertEqual(parked, 0)
      XCTAssertNotNil(keeper.now(), "a refused sleep leaves the clocks running")
      machine.advanceCounter(by: 5 * second)
      objects.fireDue(keeper.now()!.monotonic)
      XCTAssertEqual(objects.fired(), [1])

      // A Boot wake source whose window has ended fires before any sleep.
      let then = keeper.now()!
      objects.arm(.boot, at: then.boot + second, wake: true, key: 2, now: then.monotonic)
      machine.advanceCounter(by: second)
      XCTAssertEqual(sleep(), .wakeOwed)
      XCTAssertEqual(parked, 0)
      objects.fireDue(keeper.now()!.monotonic)
      XCTAssertEqual(objects.fired(), [2])

      // With no wake source armed the sleep has no alarm and lasts until
      // something else ends it; a timer that is no wake source waits.
      let last = keeper.now()!
      objects.arm(.boot, at: last.boot + second, key: 3, now: last.monotonic)
      XCTAssertEqual(sleep(), .slept(3 * second))
      XCTAssertEqual(parked, 1)
      objects.fireDue(keeper.now()!.monotonic)
      XCTAssertEqual(objects.fired(), [3])

      // Only the Power resource sleeps, whatever the timers allow.
      XCTAssertEqual(
        keeper.sleep(
          authorizedBy: clockResource, timers: { _, _, _, _ in }, park: { _ in parked += 1 }),
        .refused)
      XCTAssertEqual(parked, 1)
    }
  }

  func testAQueueAndATableAreFoldedIntoOneAlarm() throws {
    let (machine, keeper) = try boot()
    let objects = try XCTUnwrap(TimerObjects(capacity: 16))
    machine.run(cpu: 0) {
      machine.advanceCounter(by: second)
      let now = keeper.now()!
      var slots = Array(repeating: TarwinTime.TimerSlot(), count: 8)
      slots.withUnsafeMutableBufferPointer { storage in
        guard
          var queue = unsafe OneShotTimers(
            storage: storage, identity: 1, domain: .boot, wakesSystem: true)
        else { return XCTFail("no timer queue") }
        objects.arm(.boot, at: now.boot + 50 * second, wake: true, key: 1, now: now.monotonic)
        XCTAssertNotNil(
          queue.arm(
            deadline: now.boot + 20 * second, at: now, tolerance: .strict, cookie: 9,
            wakeSource: true))
        // The earlier of the two, whichever table holds it.
        for (expected, cancelQueue) in [(20 * second, false), (50 * second, true)] {
          if cancelQueue {
            let again = keeper.now()!
            XCTAssertEqual(queue.takeDue(at: again), 9, "the queue's timer is due")
          }
          let from = keeper.now()!.boot
          let outcome = keeper.sleep(
            authorizedBy: powerResource,
            timers: { owed, clocks, counter, at in
              owed.include(queue, clock: clocks, counter: counter)
              objects.include(in: &owed, at: at)
            },
            park: { self.park(machine, alarm: $0) },
            afterWake: { _, slept in objects.timers.systemSlept(for: slept) })
          XCTAssertEqual(outcome, .slept(now.boot + expected - from))
        }
      }
    }
  }
}
