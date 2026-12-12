import TarwinCallKernel
import TarwinObject
import TarwinSyscall
import XCTest

final class RealtimeReservationTests: XCTestCase {
  /// A pool-minted live thread object, as the scheduler names it. The direct
  /// object construction helper in Host is for process-registry tests and
  /// deliberately bypasses the thread pool's object index.
  private func mintedThread(
    in process: UnsafeMutablePointer<ProcessCallState>, host: Host
  ) -> UInt64 {
    var calls = threadCalls(host, process)
    let made = calls.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(made.status, 0)
    return host.object(made.first, of: process).pointee.koid
  }

  /// The scheduler-facing access resolves a thread koid to the job key fixed
  /// at thread-object creation, exposes the inherited realtime room, and
  /// commits only a mutation whose foreign half committed (Tarwin §12.3).
  func testThreadRealtimeTransactionAccessUsesExactJobAndCommitEvidence() {
    var limits = Host.wide
    limits.realtimeLimitPpb = 300_000_000
    let host = Host(events: 4, jobs: 2, processes: 2, rootLimits: limits)
    let process = host.process(handles: 4)
    let thread = mintedThread(in: process, host: host)
    let tasks = host.tasks

    XCTAssertEqual(tasks.pointee.jobKey(ofThread: thread), process.pointee.jobKey)
    XCTAssertEqual(
      tasks.pointee.realtimeTerms(forThread: thread),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 300_000_000))
    XCTAssertNil(tasks.pointee.realtimeTerms(forThread: .max))

    var mutations = 0
    let refused = tasks.pointee.transactRealtimeReservation(
      forThread: thread, replacing: 0, with: 100_000_000
    ) {
      mutations += 1
      return (result: false, commit: false)
    }
    XCTAssertEqual(refused, false)
    XCTAssertEqual(mutations, 1)
    XCTAssertEqual(
      tasks.pointee.realtimeTerms(forThread: thread),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 300_000_000))

    let overCap = tasks.pointee.transactRealtimeReservation(
      forThread: thread, replacing: 0, with: 300_000_001
    ) {
      mutations += 1
      return (result: true, commit: true)
    }
    XCTAssertNil(overCap)
    XCTAssertEqual(mutations, 1)

    let admitted = tasks.pointee.transactRealtimeReservation(
      forThread: thread, replacing: 0, with: 100_000_000
    ) {
      mutations += 1
      return (result: true, commit: true)
    }
    XCTAssertEqual(admitted, true)
    XCTAssertEqual(mutations, 2)
    XCTAssertEqual(
      tasks.pointee.realtimeTerms(forThread: thread),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 200_000_000))
    XCTAssertEqual(
      tasks.pointee.realtimeTerms(forThread: thread, replacing: 100_000_000),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 300_000_000))

    XCTAssertTrue(
      tasks.pointee.replaceRealtimeReservation(
        forThread: thread, replacing: 100_000_000, with: 0))
    XCTAssertEqual(
      tasks.pointee.realtimeTerms(forThread: thread),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 300_000_000))
    XCTAssertFalse(
      tasks.pointee.replaceRealtimeReservation(forThread: .max, replacing: 0, with: 1))
  }

  /// The fixed thread koid index distinguishes simultaneous live objects and
  /// does not confuse one thread's job-accounting identity with another's.
  func testThreadRealtimeLookupSelectsExactKoidAmongLiveThreads() {
    var limits = Host.wide
    limits.realtimeLimitPpb = 500_000_000
    let host = Host(events: 4, jobs: 3, processes: 3, rootLimits: limits)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var jobs = taskCalls(host, launcher)
    let created = jobs.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(created.status, 0)
    let firstProcess = host.process(handles: 4)
    let secondProcess = host.process(handles: 4, in: host.object(created.first, of: launcher))
    let first = mintedThread(in: firstProcess, host: host)
    let second = mintedThread(in: secondProcess, host: host)

    XCTAssertEqual(host.tasks.pointee.jobKey(ofThread: first), firstProcess.pointee.jobKey)
    XCTAssertEqual(host.tasks.pointee.jobKey(ofThread: second), secondProcess.pointee.jobKey)
    XCTAssertNotEqual(firstProcess.pointee.jobKey, secondProcess.pointee.jobKey)
    XCTAssertNotEqual(first, second)
    XCTAssertNil(host.tasks.pointee.jobKey(ofThread: 0))

    XCTAssertTrue(
      host.tasks.pointee.replaceRealtimeReservation(
        forThread: first, replacing: 0, with: 125_000_000))
    XCTAssertEqual(
      host.tasks.pointee.realtimeTerms(forThread: first),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 375_000_000))
    // The child has no reservation of its own, but its root ancestor's
    // subtree total already contains the first thread's reservation.
    XCTAssertEqual(
      host.tasks.pointee.realtimeTerms(forThread: second),
      JobRealtimeTerms(usedPpb: 0, limitPpb: 375_000_000))
    XCTAssertTrue(
      host.tasks.pointee.replaceRealtimeReservation(
        forThread: first, replacing: 125_000_000, with: 0))
  }
}
