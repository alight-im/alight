import TarwinABI
import TarwinCounterKernel
import TarwinCounters
import TarwinObject
import TarwinSyscall
import XCTest

/// Tarwin §28.3 over the native call context: PerformanceSession objects
/// give a thread's or a process's counters to its owner and the system's to
/// a holder of the Debug resource.
final class SessionSpaceTests: XCTestCase {
  private let instructions = CounterSelection(event: .instructions)!
  private let everything = CounterSelection(event: .cycles, user: true, kernel: true)!

  func testAThreadSessionCountsItsThreadWhileStarted() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let created = client.create(scope: 1, target: thread.name)
    XCTAssertEqual(created.status, 0)
    let session = created.first

    // Nothing is counted before the start.
    host.run(thread: thread.koid, process: client.koid, on: 0)
    host.events(50, on: 0)
    XCTAssertEqual(client.read(session).first, 0)

    XCTAssertEqual(client.start(session, instructions), 0)
    host.events(700, on: 0)
    // Another thread runs: its events are not the session's.
    host.run(thread: thread.koid + 1000, process: client.koid, on: 0)
    host.events(9_000, on: 0)
    host.run(thread: thread.koid, process: client.koid, on: 0)
    host.events(300, on: 0)
    // The kernel's work on the thread's behalf is not the owner's to see.
    host.events(4_000, kernel: true, on: 0)
    let counted = client.read(session)
    XCTAssertEqual(counted.status, 0)
    XCTAssertEqual(counted.first, 1_000)

    XCTAssertEqual(client.stop(session), 0)
    host.events(5_000, on: 0)
    XCTAssertEqual(client.read(session).first, 1_000)
    // Started again, the count goes on from where it stopped.
    XCTAssertEqual(client.start(session, instructions), 0)
    host.events(11, on: 0)
    XCTAssertEqual(client.read(session).first, 1_011)
  }

  func testAProcessSessionCountsEveryThreadOfTheProcessOnEveryCpu() {
    let host = Host()
    var client = Client(host)
    let target = host.object(TarwinKind.process)
    let name = client.install(target, rights: TarwinRights.manage | TarwinRights.inspect)
    let session = client.create(scope: 2, target: name).first
    XCTAssertEqual(client.start(session, instructions), 0)
    let process = target.pointee.koid
    host.run(thread: 501, process: process, on: 0)
    host.run(thread: 502, process: process, on: 1)
    host.tick()
    host.events(40, on: 0)
    host.events(60, on: 1)
    // A stop collects what the other CPU counted before it answers.
    XCTAssertEqual(client.stop(session), 0)
    XCTAssertEqual(client.read(session).first, 100)
    XCTAssertEqual(host.claimedCounters, 0)
  }

  func testASystemSessionNeedsTheDebugResource() {
    let host = Host()
    var client = Client(host)
    let debug = client.install(host.debug, rights: TarwinRights.inspect)
    let other = client.install(host.probe, rights: TarwinRights.inspect)
    let blind = client.install(host.debug, rights: TarwinRights.transfer)
    let thread = client.thread()

    // Another resource, a handle without the right and an object that is
    // no resource give nothing.
    XCTAssertEqual(client.create(scope: 3, target: other).status, status(4))
    XCTAssertEqual(client.create(scope: 3, target: blind).status, status(4))
    XCTAssertEqual(client.create(scope: 3, target: thread.name).status, status(3))
    XCTAssertEqual(host.counters.pointee.sessionCount, 0)

    let created = client.create(scope: 3, target: debug)
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(client.start(created.first, everything), 0)
    host.tick()
    host.run(thread: 9, process: 8, on: 0)
    host.events(5, on: 0)
    host.events(7, kernel: true, on: 1)
    XCTAssertEqual(client.stop(created.first), 0)
    XCTAssertEqual(client.read(created.first).first, 12)
  }

  func testOnlyASystemSessionCountsTheKernel() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let session = client.create(scope: 1, target: thread.name).first
    XCTAssertEqual(client.start(session, everything), status(4))
    XCTAssertEqual(host.claimedCounters, 0)
    // The refusal left the session as it was.
    XCTAssertEqual(client.start(session, instructions), 0)
  }

  func testTheTargetHandleIsCheckedForTypeThenRights() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let process = host.object(TarwinKind.process)
    let unmanaged = client.install(process, rights: TarwinRights.inspect | TarwinRights.wait)
    let unseen = client.install(host.object(TarwinKind.thread), rights: TarwinRights.wait)

    XCTAssertEqual(client.create(scope: 1, target: 0x7777).status, status(2))
    XCTAssertEqual(client.create(scope: 2, target: thread.name).status, status(3))
    XCTAssertEqual(client.create(scope: 1, target: unmanaged).status, status(3))
    XCTAssertEqual(client.create(scope: 2, target: unmanaged).status, status(4))
    XCTAssertEqual(client.create(scope: 1, target: unseen).status, status(4))
    XCTAssertEqual(client.create(scope: 0, target: thread.name).status, status(1))
    XCTAssertEqual(client.create(scope: 4, target: thread.name).status, status(1))
    XCTAssertEqual(host.counters.pointee.sessionCount, 0)
  }

  func testASessionIsStartedOnceAndStoppedOnce() {
    let host = Host()
    var client = Client(host)
    let session = client.create(scope: 1, target: client.thread().name).first
    XCTAssertEqual(client.stop(session), status(23))
    XCTAssertEqual(client.start(session, instructions), 0)
    XCTAssertEqual(client.start(session, instructions), status(23))
    XCTAssertEqual(client.stop(session), 0)
    XCTAssertEqual(client.stop(session), status(23))
  }

  func testATransferredHandleGivesNoCountersButItsCloseStopsTheSession() {
    let host = Host()
    var owner = Client(host)
    var other = Client(host)
    let thread = owner.thread()
    let session = owner.create(scope: 1, target: thread.name).first
    XCTAssertEqual(owner.start(session, instructions), 0)
    host.run(thread: thread.koid, process: owner.koid, on: 0)
    host.events(25, on: 0)

    let moved = other.receive(session, from: &owner, rights: KernelCounterSpace.sessionRights)
    XCTAssertNotEqual(moved, 0)
    XCTAssertEqual(other.read(moved).status, status(4))
    XCTAssertEqual(other.stop(moved), status(4))
    XCTAssertEqual(other.start(moved, instructions), status(4))
    XCTAssertEqual(owner.read(session).first, 25)

    // The owner lets go first: the session lives on in the other process
    // and still holds its counter.
    owner.close(session)
    XCTAssertEqual(host.counters.pointee.sessionCount, 1)
    XCTAssertEqual(host.claimedCounters, 1)
    // The last handle goes: the counter is free again.
    other.close(moved)
    XCTAssertEqual(host.counters.pointee.sessionCount, 0)
    XCTAssertEqual(host.claimedCounters, 0)
    XCTAssertEqual(host.read { $0.destroyedElsewhere }, 0)
  }

  func testAHandleWithoutWriteReadsButDoesNotControl() {
    let host = Host()
    var client = Client(host)
    let session = client.create(scope: 1, target: client.thread().name).first
    var same = client
    let reader = client.receive(session, from: &same, rights: TarwinRights.read)
    let writer = client.receive(session, from: &same, rights: TarwinRights.write)
    XCTAssertEqual(client.start(reader, instructions), status(4))
    XCTAssertEqual(client.start(writer, instructions), 0)
    XCTAssertEqual(client.read(writer).status, status(4))
    XCTAssertEqual(client.read(reader).status, 0)
    XCTAssertEqual(client.stop(reader), status(4))
  }

  func testAHandleOfAnotherTypeIsNotASession() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    XCTAssertEqual(client.read(thread.name).status, status(3))
    XCTAssertEqual(client.stop(thread.name), status(3))
    XCTAssertEqual(client.start(thread.name, instructions), status(3))
    XCTAssertEqual(client.read(0x4242).status, status(2))
  }

  func testTheWordsOfACallAreChecked() {
    let host = Host()
    var client = Client(host)
    let session = client.create(scope: 1, target: client.thread().name).first
    // An event number no unit has, a bit outside the selection, a period
    // too short to sample with.
    for word: UInt64 in [200, instructions.word | 1 << 20, 0] {
      XCTAssertEqual(
        client.sessions.call(TarwinCall.performanceSessionStart, [session, word, 0, 0]).status,
        status(1))
    }
    XCTAssertEqual(
      client.sessions.call(TarwinCall.performanceSessionStart, [session, instructions.word, 0, 5])
        .status, status(1))
    XCTAssertEqual(
      client.sessions.call(TarwinCall.performanceSessionRead, [session, 0]).status, status(1))
    XCTAssertEqual(client.sessions.call(TarwinCall.handleClose, [session]).status, status(10))
    XCTAssertNil(client.sessions.argumentCount(for: TarwinCall.handleClose))
  }

  func testThePoolAndTheHandleTableBoundTheSessions() {
    let host = Host(sessions: 3)
    var client = Client(host, handles: 16)
    let thread = client.thread()
    var names: [UInt64] = []
    for _ in 0..<3 {
      let made = client.create(scope: 1, target: thread.name)
      XCTAssertEqual(made.status, 0)
      names.append(made.first)
    }
    XCTAssertEqual(client.create(scope: 1, target: thread.name).status, status(33))
    // A closed session's slot comes back once the handle readers have left.
    client.close(names[0])
    XCTAssertEqual(client.create(scope: 1, target: thread.name).status, status(33))
    host.tick()
    host.tick()
    XCTAssertEqual(client.create(scope: 1, target: thread.name).status, 0)

    // A process whose table is full gets no session and leaves none behind.
    var small = Client(host, handles: 1)
    let only = small.thread()
    XCTAssertNotEqual(only.name, 0)
    let before = host.counters.pointee.sessionCount
    XCTAssertEqual(small.create(scope: 1, target: only.name).status, status(33))
    XCTAssertEqual(host.counters.pointee.sessionCount, before)
  }

  func testTheCountersTableBoundsTheStartedSessions() {
    let host = Host(sessions: 16)
    var client = Client(host)
    let thread = client.thread()
    var refused = 0
    for _ in 0..<12 {
      let session = client.create(scope: 1, target: thread.name).first
      let started = client.start(session, instructions)
      if started != 0 {
        XCTAssertEqual(started, status(33))
        refused += 1
        // A refused start left the session stopped.
        XCTAssertEqual(client.stop(session), status(23))
      }
    }
    XCTAssertGreaterThan(refused, 0)
    XCTAssertLessThan(refused, 12)
  }

  func testAStopOnAnotherCpuCollectsTheCount() {
    let host = Host()
    var first = Client(host)
    var second = Client(host, process: first.process, cpu: 1)
    let thread = first.thread()
    let session = first.create(scope: 1, target: thread.name).first
    XCTAssertEqual(first.start(session, instructions), 0)
    host.run(thread: thread.koid, process: first.koid, on: 0)
    host.events(321, on: 0)
    XCTAssertEqual(second.stop(session), 0)
    XCTAssertGreaterThan(host.read { $0.remoteReaps }, 0)
    XCTAssertEqual(second.read(session).first, 321)
    XCTAssertEqual(host.claimedCounters, 0)
  }
}
