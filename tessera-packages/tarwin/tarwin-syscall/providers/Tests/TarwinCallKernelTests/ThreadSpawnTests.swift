import Foundation
import TarwinABI
@testable import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

typealias SpawnCalls = CallProviderRouter<ThreadSpawnCalls<Tasks>, ThreadManagementCalls<Tasks>>

func spawnCalls(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64 = 0, slot: Int = 0
) -> SpawnCalls {
  let context = host.taskContext(process, thread: thread, slot: slot)
  return CallProviderRouter(
    first: ThreadSpawnCalls(context: context), second: ThreadManagementCalls(context: context))
}

extension Host {
  /// Write a ThreadOptions record and its name into user memory at `slot`
  /// (records do not overlap) and answer Thread.spawn's argument words.
  func spawnWords(
    stack: UInt64 = 0, guardSize: UInt64 = 0, qos: UInt32 = 2, detached: Bool = false,
    name: String = "", slot: Int = 0
  ) -> [UInt64] {
    let at = slot * 16
    precondition(at + 16 <= wordCount)
    let nameAddress = Host.userBase + UInt64(at * 8) + 40
    words[at] = stack
    words[at + 1] = guardSize
    words[at + 2] = UInt64(qos) | (detached ? 1 << 32 : 0)
    words[at + 3] = nameAddress
    words[at + 4] = UInt64(name.utf8.count)
    let bytes = UnsafeMutableRawPointer(words + at + 5)
    for (index, byte) in name.utf8.enumerated() {
      bytes.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }
    return [0x40_0000, 7, Host.userBase + UInt64(at * 8)]
  }
}

final class ThreadSpawnTests: XCTestCase {
  /// LibTessera 7.3, Tarwin §11.3: the thread runs at once on a stack the
  /// kernel built, with the guard below it, a control block above it and a
  /// shadow stack sized from the stack; its handle cannot leave the process.
  func testASpawnedThreadRunsAtOnceOnAStackOfItsOwn() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = spawnCalls(host, process)
    var objects = calls(host, process)

    let made = kernel.call(
      TarwinCall.threadSpawn, host.spawnWords(stack: 1 << 20, guardSize: 1 << 17, qos: 3, name: "worker"))
    XCTAssertEqual(made.status, 0)
    let object = host.object(made.first, of: process)
    let thread = object.pointee.koid
    XCTAssertEqual(object.pointee.maximumRights, TarwinObjectRights.threadCreated)
    XCTAssertEqual(host.threadEvents().started, [thread])
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: process), .dispatch)
    // Started once: there is nothing left to start.
    var creation = threadCalls(host, process)
    XCTAssertEqual(code(creation.call(TarwinCall.threadStart, [made.first])), 23)

    let region = host.regionEvents().live[thread]
    XCTAssertEqual(region?.stack.count, 1 << 20)
    XCTAssertEqual(region?.guardBytes, 1 << 17)
    XCTAssertEqual(region?.control.lowerBound, region?.stack.upperBound)
    XCTAssertEqual(host.threadEvents().prepared.last?.thread, thread)
    XCTAssertEqual(host.threadEvents().prepared.last?.shadow, (1 << 20) / 8)

    var bytes = [UInt8](repeating: 0, count: 64)
    let count = bytes.withUnsafeMutableBytes { object.pointee.copyDiagnosticName(into: $0) }
    XCTAssertEqual(String(decoding: bytes[..<Int(count)], as: UTF8.self), "worker")

    // The class asked for is the thread's: lowering it is a change, and the
    // handle carries Manage for it.
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSetQos, [made.first, 1])), 0)
    XCTAssertNotEqual(
      objects.call(
        TarwinCall.handleDuplicate, [made.first, TarwinRights.wait | TarwinRights.transfer]
      ).status, 0)
    XCTAssertEqual(objects.call(TarwinCall.handleDuplicate, [made.first, TarwinRights.wait]).status, 0)
  }

  /// LibTessera 7.1: sizes left at zero select the default stack and the
  /// smallest guard, which Tarwin §11.3 puts at 64 KiB; sizes are whole pages.
  func testSizesDefaultAndRoundToPages() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = spawnCalls(host, process)
    let machine = host.machine(0)

    let plain = kernel.call(TarwinCall.threadSpawn, host.spawnWords())
    XCTAssertEqual(plain.status, 0)
    let first = host.regionEvents().live[host.object(plain.first, of: process).pointee.koid]
    XCTAssertEqual(first.map { UInt64($0.stack.count) }, machine.defaultStackBytes)
    XCTAssertEqual(first?.guardBytes, ThreadLaunch.minimumGuardBytes)

    let odd = kernel.call(
      TarwinCall.threadSpawn,
      host.spawnWords(stack: 3 * machine.pageBytes + 1, guardSize: ThreadLaunch.minimumGuardBytes + 1))
    XCTAssertEqual(odd.status, 0)
    let second = host.regionEvents().live[host.object(odd.first, of: process).pointee.koid]
    XCTAssertEqual(second.map { UInt64($0.stack.count) }, 4 * machine.pageBytes)
    XCTAssertEqual(second?.guardBytes, ThreadLaunch.minimumGuardBytes + machine.pageBytes)

    // Sizes no address space holds are refused before anything is made.
    for (stack, guardSize) in [(UInt64.max, UInt64(0)), (UInt64(1 << 20), UInt64.max), (1 << 40, 0)] {
      XCTAssertEqual(
        code(kernel.call(TarwinCall.threadSpawn, host.spawnWords(stack: stack, guardSize: guardSize))), 1)
    }
    XCTAssertEqual(host.regionEvents().live.count, 2)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 2)
  }

  /// LibTessera 7.1: a zero guard selector means one architectural page
  /// before Tarwin §11.3's architecture-independent 64 KiB floor is applied.
  func testAZeroGuardSelectsOnePageBeforeTheIndependentFloor() {
    let largePage: UInt64 = 1 << 20
    let large = ThreadRegionLayout(
      stackSize: 1 << 20, guardSize: 0, page: largePage, defaultStack: 512 * 1024,
      range: 0..<(8 << 20))
    XCTAssertEqual(large?.guardBytes, largePage)

    let small = ThreadRegionLayout(
      stackSize: 1 << 20, guardSize: 0, page: 4096, defaultStack: 512 * 1024,
      range: 0..<(8 << 20))
    XCTAssertEqual(small?.guardBytes, ThreadLaunch.minimumGuardBytes)
  }

  /// LibTessera 7.1: a detached thread has no handle; it is the process's
  /// until it stops, and the process ends with its last thread.
  func testADetachedThreadHasNoHandle() {
    let host = Host(events: 4)
    let process = host.process(handles: 2)
    var kernel = spawnCalls(host, process)
    var made: [UInt64] = []
    // More threads than the table has room for names.
    for _ in 0..<3 {
      let result = kernel.call(TarwinCall.threadSpawn, host.spawnWords(detached: true))
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.first, 0)
      made.append(host.threadEvents().started.last!)
    }
    XCTAssertEqual(Set(made).count, 3)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 3)
    for thread in made {
      XCTAssertFalse(host.terminated(process.pointee.header))
      XCTAssertTrue(
        host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: host.machine(0)))
    }
    XCTAssertTrue(host.terminated(process.pointee.header))
    host.settleEpoch()
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
  }

  /// A spawn that is refused leaves no thread, no reservation and no handle
  /// behind, whichever step refused it.
  func testARefusedSpawnLeavesNothingBehind() {
    var limits = Host.wide
    limits.threadsPerProcess = 1
    let host = Host(events: 4, rootLimits: limits)
    let process = host.process(handles: 8)
    var kernel = spawnCalls(host, process)

    host.regionRefusal = .outOfMemory
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, host.spawnWords())), 30)
    host.regionRefusal = .invalidArgument
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, host.spawnWords())), 1)
    host.regionRefusal = nil
    host.stacksExhausted = true
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, host.spawnWords())), 30)
    host.stacksExhausted = false
    XCTAssertEqual(host.regionEvents().released.count, 1)
    XCTAssertTrue(host.threadEvents().discarded.isEmpty)

    // The job's thread limit: one thread, then none.
    let only = kernel.call(TarwinCall.threadSpawn, host.spawnWords(detached: true))
    XCTAssertEqual(only.status, 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, host.spawnWords(detached: true))), 32)
    XCTAssertEqual(host.regionEvents().released.count, 2)
    XCTAssertEqual(host.threadEvents().discarded.count, 1)
    XCTAssertEqual(host.threadEvents().started.count, 1)
    XCTAssertEqual(host.regionEvents().live.count, 1)

    // A full handle table: the thread that cannot be named is not made.
    let full = host.process(handles: 1)
    var fullCalls = spawnCalls(host, full)
    XCTAssertNotEqual(host.install(host.tasks.pointee.rootJob, in: full), 0)
    XCTAssertEqual(code(fullCalls.call(TarwinCall.threadSpawn, host.spawnWords())), 32)
    XCTAssertEqual(host.threadEvents().started.count, 1)
    XCTAssertEqual(host.regionEvents().live.count, 1)

    // An exiting process takes no new thread.
    XCTAssertTrue(
      host.tasks.pointee.terminate(process, cause: TaskExit(.killed, code: 0), machine: host.machine(0)))
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, host.spawnWords(detached: true))), 23)
    XCTAssertEqual(host.regionEvents().live.count, 1)
    host.settleEpoch()
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 1)
  }

  /// Tarwin §11.1, §12.3: the job's ceiling bounds the class a thread is
  /// spawned in, and the realtime class needs the entitlement and then a
  /// reservation, which only Thread.setRealtime makes.
  func testTheClassIsCappedAndRealtimeIsEntitled() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var jobs = taskCalls(host, launcher)
    let capped = jobs.call(TarwinCall.jobCreate, [root, host.policy(maxQos: 3)])
    XCTAssertEqual(capped.status, 0)
    let low = host.process(
      handles: 8, in: host.object(capped.first, of: launcher),
      entitlements: TarwinEntitlement.schedulingRealtime)
    var lowCalls = spawnCalls(host, low)
    XCTAssertEqual(code(lowCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 4))), 4)
    XCTAssertEqual(code(lowCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 5))), 4)
    XCTAssertEqual(lowCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 3)).status, 0)

    let plain = host.process(handles: 8)
    var plainCalls = spawnCalls(host, plain)
    XCTAssertEqual(code(plainCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 5))), 5)
    XCTAssertEqual(code(plainCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 6))), 1)

    let entitled = host.process(handles: 8, entitlements: TarwinEntitlement.schedulingRealtime)
    var entitledCalls = spawnCalls(host, entitled)
    XCTAssertEqual(code(entitledCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 5))), 10)
    let urgent = entitledCalls.call(TarwinCall.threadSpawn, host.spawnWords(qos: 4))
    XCTAssertEqual(urgent.status, 0)
    XCTAssertEqual(
      code(entitledCalls.call(TarwinCall.threadSetRealtime, [urgent.first, 10_000, 1_000, 5_000])), 0)
    // Only the two that were spawned exist.
    XCTAssertEqual(host.threadEvents().started.count, 2)
    XCTAssertEqual(host.regionEvents().live.count, 2)
    XCTAssertTrue(host.regionEvents().released.isEmpty)
  }

  /// Tarwin §11.5: a job already told to terminate admits no new thread. Its
  /// memory charge is refused for the same lifecycle reason, so the answer
  /// remains BadState rather than becoming OutOfMemory before admission.
  func testSpawnInAKilledJobIsBadStateBeforeMemoryAccounting() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var jobs = taskCalls(host, launcher)
    let job = jobs.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(job.status, 0)
    let member = host.process(handles: 8, in: host.object(job.first, of: launcher))
    var kernel = spawnCalls(host, member)

    XCTAssertEqual(jobs.call(TarwinCall.jobKill, [job.first]).status, 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, host.spawnWords())), 23)
    XCTAssertTrue(host.regionEvents().live.isEmpty)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
  }

  /// Tarwin §10.3: options and a name the caller cannot read are refused.
  func testUnreadableOptionsAreRefused() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    var kernel = spawnCalls(host, process)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, [0x40_0000, 0, 0x5000_0000])), 1)
    var words = host.spawnWords(name: "n")
    host.words[3] = 0x5000_0000
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, words)), 1)
    host.words[3] = 0
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, words)), 1)
    words = host.spawnWords()
    words[0] = 0
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSpawn, words)), 1)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
    XCTAssertTrue(host.regionEvents().live.isEmpty)
  }

  /// Threads spawned, killed and closed from many CPUs at once leave no
  /// thread object and no reservation of a refused spawn behind.
  func testSpawnsFromManyThreadsLeaveNothingBehind() {
    let workers = 4
    let host = Host(events: 4, threads: workers + 1, cpus: workers + 1, threadObjects: 12)
    let process = host.process(handles: 64, threads: 6)
    _ = host.thread(in: process)
    let rounds = 2_000
    let running = (1...workers).map { worker in
      Running<Int> {
        let machine = host.machine(worker)
        var kernel = spawnCalls(host, process, slot: worker)
        var objects = calls(host, process, thread: worker)
        let words = host.spawnWords(slot: worker)
        var done = 0
        for _ in 0..<rounds {
          let made = kernel.call(TarwinCall.threadSpawn, words)
          guard made.status == 0 else {
            host.space.pointee.reclaim(limit: 4)
            continue
          }
          let thread = host.object(made.first, of: process).pointee.koid
          _ = kernel.call(TarwinCall.threadKill, [made.first])
          if host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: machine) {
            // The machine's side of a stopped thread.
            machine.releaseThreadRegion(for: thread, of: process)
            done += 1
          }
          _ = objects.call(TarwinCall.handleClose, [made.first])
          host.space.pointee.reclaim(limit: 4)
        }
        return done
      }
    }
    var finished = 0
    for worker in running { finished += worker.result() ?? 0 }
    XCTAssertGreaterThan(finished, rounds)
    host.settleEpoch()
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
    XCTAssertTrue(host.regionEvents().live.isEmpty)
  }
}

/// Thread.spawn at scale: a spawn must not cost more as the number of other
/// threads in the kernel grows.
final class ThreadSpawnBenchmarks: XCTestCase {
  func testSpawnLifeBesideManyThreadsBenchmark() {
    var costs: [Double] = []
    for live in [100, 20_000] {
      let host = Host(events: 4, threads: 2, processes: live / 100 + 16, threadObjects: live + 16)
      for _ in 0..<live / 100 {
        let other = host.process(handles: 128, threads: 100)
        var calls = spawnCalls(host, other)
        let words = host.spawnWords(detached: true)
        for _ in 0..<100 { XCTAssertEqual(calls.call(TarwinCall.threadSpawn, words).status, 0) }
      }
      let process = host.process(handles: 16, threads: 8)
      _ = host.thread(in: process)
      var kernel = spawnCalls(host, process)
      var objects = calls(host, process)
      let words = host.spawnWords(name: "bench")
      let machine = host.machine(0)
      let rounds = 10_000
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<rounds {
        let made = kernel.call(TarwinCall.threadSpawn, words)
        let thread = host.object(made.first, of: process).pointee.koid
        _ = kernel.call(TarwinCall.threadKill, [made.first])
        host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: machine)
        machine.releaseThreadRegion(for: thread, of: process)
        _ = objects.call(TarwinCall.handleClose, [made.first])
        host.space.pointee.reclaim(limit: 2)
      }
      costs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds))
      print("ThreadSpawnBenchmarks.spawnLife beside \(live) threads: \(costs.last!) ns per cycle")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
