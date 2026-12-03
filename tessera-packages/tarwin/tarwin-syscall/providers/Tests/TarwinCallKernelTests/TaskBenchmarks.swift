import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private func perOperation(_ operations: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = cpuNanoseconds()
    body()
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(operations)
}

/// The task space at scale: a call on one job or process must not cost more
/// as the number of other jobs and processes in the kernel grows.
final class TaskBenchmarks: XCTestCase {
  /// A host with `live` jobs under the root, each holding one process with
  /// one thread, and a launcher that holds a handle to the root job.
  private func populated(_ live: Int) -> (Host, UnsafeMutablePointer<ProcessCallState>, UInt64) {
    let host = Host(events: 4, threads: 2, jobs: live + 16, processes: live + 16)
    let launcher = host.process(handles: live + 64)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var kernel = taskCalls(host, launcher)
    for _ in 0..<live {
      let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      XCTAssertEqual(job.status, 0)
      let member = host.process(handles: 2, in: host.object(job.first, of: launcher), threads: 1)
      _ = host.thread(in: member)
    }
    return (host, launcher, root)
  }

  /// Job.create and the close that destroys the job.
  func testJobCreateAndCloseBesideManyJobsBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let (host, launcher, root) = populated(live)
      var kernel = taskCalls(host, launcher)
      var objects = calls(host, launcher)
      let policy = host.policy()
      let rounds = 10_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            let job = kernel.call(TarwinCall.jobCreate, [root, policy])
            _ = objects.call(TarwinCall.handleClose, [job.first])
            host.space.pointee.reclaim(limit: 2)
          }
        })
      print("TaskBenchmarks.jobCreateAndClose beside \(live) jobs: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// A process is created, given a thread, killed through the kernel,
  /// stopped, cleaned up and its storage taken back.
  func testProcessLifeBesideManyProcessesBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let (host, _, _) = populated(live)
      let machine = host.machine(0)
      let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 2)
      slots.initialize(repeating: ThreadSlot())
      let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
      let rounds = 5_000
      costs.append(
        perOperation(rounds) {
          for round in 0..<rounds {
            let process = host.tasks.pointee.createProcess(
              in: host.tasks.pointee.rootJob, threads: slots, cells: cells, salt: UInt8(truncatingIfNeeded: round),
              machine: machine)!
            host.tasks.pointee.terminate(process, cause: TaskExit(.killed, code: 0), machine: machine)
            while host.tasks.pointee.takeReleased() == nil { host.space.pointee.reclaim(limit: 2) }
          }
        })
      print("TaskBenchmarks.processLife beside \(live) processes: \(costs.last!) ns per process")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// Process.suspend and Process.resume on one process, Process.current and
  /// the gate its thread takes on the way back to user mode.
  func testProcessControlBesideManyProcessesBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let (host, launcher, _) = populated(live)
      let target = host.process(handles: 4)
      let thread = host.thread(in: target)
      let name = host.install(target.pointee.header, in: launcher)
      var kernel = taskCalls(host, launcher)
      var own = taskCalls(host, target, thread: thread)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            _ = kernel.call(TarwinCall.processSuspend, [name])
            _ = host.tasks.pointee.gate(thread: thread, of: target)
            _ = kernel.call(TarwinCall.processResume, [name])
            _ = own.call(TarwinCall.processCurrent, [])
          }
        })
      print("TaskBenchmarks.processControl beside \(live) processes: \(costs.last!) ns per round")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// Job.freeze and Job.thaw on a job with one process: the work is that
  /// job's subtree, not the tree.
  /// The standing a kicked process is read under, and the Job.setPolicy
  /// that narrows one job with one process.
  func testStandingAndSetPolicyBesideManyJobsBenchmark() {
    var reads: [Double] = []
    var sets: [Double] = []
    for live in [100, 20_000] {
      let (host, launcher, root) = populated(live)
      var kernel = taskCalls(host, launcher)
      let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      let member = host.process(handles: 2, in: host.object(job.first, of: launcher), threads: 1)
      let tasks = host.tasks
      let rounds = 20_000
      var running = 0
      reads.append(
        perOperation(rounds) {
          for _ in 0..<rounds where tasks.pointee.standing(of: member)?.gate == .run { running += 1 }
        })
      XCTAssertEqual(running, rounds * 5)
      // Each call narrows the footprint limit by one page, so each changes
      // the member's standing and kicks it.
      var limit: UInt64 = 1 << 40
      sets.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            limit -= 4096
            _ = kernel.call(TarwinCall.jobSetPolicy, [job.first, host.policy(footprint: limit)])
          }
        })
      XCTAssertEqual(tasks.pointee.standing(of: member)?.footprint, limit)
      print(
        "TaskBenchmarks.standing beside \(live) jobs: \(reads.last!) ns; "
          + "jobSetPolicy: \(sets.last!) ns")
    }
    XCTAssertLessThan(reads[1], reads[0] * 4)
    XCTAssertLessThan(sets[1], sets[0] * 4)
  }

  func testJobFreezeBesideManyJobsBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let (host, launcher, root) = populated(live)
      var kernel = taskCalls(host, launcher)
      let job = kernel.call(TarwinCall.jobCreate, [root, host.policy()])
      let member = host.process(handles: 2, in: host.object(job.first, of: launcher), threads: 1)
      _ = host.thread(in: member)
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            _ = kernel.call(TarwinCall.jobFreeze, [job.first])
            _ = kernel.call(TarwinCall.jobThaw, [job.first])
          }
        })
      print("TaskBenchmarks.jobFreezeThaw beside \(live) jobs: \(costs.last!) ns per pair")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}

/// The thread space at scale: a call on one thread must not cost more as
/// the number of other threads in the kernel grows.
final class ThreadBenchmarks: XCTestCase {
  /// A host with `live` threads, a hundred to a process, and one more
  /// process with one thread to work in.
  private func populated(_ live: Int) -> (Host, UnsafeMutablePointer<ProcessCallState>) {
    let host = Host(events: 4, threads: 2, processes: live / 100 + 16, threadObjects: live + 16)
    for _ in 0..<live / 100 {
      let process = host.process(handles: 128, threads: 100)
      var kernel = threadCalls(host, process)
      for _ in 0..<100 {
        let made = kernel.call(TarwinCall.threadCreate, launchWords())
        XCTAssertEqual(made.status, 0)
        XCTAssertEqual(kernel.call(TarwinCall.threadStart, [made.first]).status, 0)
      }
    }
    let process = host.process(handles: 16, threads: 8)
    // One thread that stays, so the process does not end between rounds.
    _ = host.thread(in: process)
    return (host, process)
  }

  /// Thread.create, Thread.start, Thread.kill, the stop and the close that
  /// destroys the thread.
  func testThreadLifeBesideManyThreadsBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let (host, process) = populated(live)
      var kernel = threadCalls(host, process)
      var objects = calls(host, process)
      let words = launchWords()
      let machine = host.machine(0)
      let rounds = 10_000
      costs.append(
        perOperation(rounds) {
          for _ in 0..<rounds {
            let made = kernel.call(TarwinCall.threadCreate, words)
            let thread = host.object(made.first, of: process).pointee.koid
            _ = kernel.call(TarwinCall.threadStart, [made.first])
            _ = kernel.call(TarwinCall.threadKill, [made.first])
            host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: machine)
            _ = objects.call(TarwinCall.handleClose, [made.first])
            host.space.pointee.reclaim(limit: 2)
          }
        })
      print("ThreadBenchmarks.threadLife beside \(live) threads: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }

  /// Thread.setQos on one thread.
  func testThreadSetQosBesideManyThreadsBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let (host, process) = populated(live)
      var kernel = threadCalls(host, process)
      let made = kernel.call(TarwinCall.threadCreate, launchWords())
      let rounds = 20_000
      costs.append(
        perOperation(rounds) {
          for round in 0..<rounds {
            _ = kernel.call(TarwinCall.threadSetQos, [made.first, UInt64(round & 3)])
          }
        })
      print("ThreadBenchmarks.setQos beside \(live) threads: \(costs.last!) ns per call")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
