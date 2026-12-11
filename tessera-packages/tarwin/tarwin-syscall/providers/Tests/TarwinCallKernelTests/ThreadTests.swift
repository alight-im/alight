import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

typealias ThreadTaskCalls = CallProviderRouter<ThreadCreationCalls<Tasks>, ThreadManagementCalls<Tasks>>

/// The thread providers composed over the kernel task context, for one call.
func threadCalls(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64 = 0, slot: Int = 0
) -> ThreadTaskCalls {
  let context = host.taskContext(process, thread: thread, slot: slot)
  return CallProviderRouter(
    first: ThreadCreationCalls(context: context), second: ThreadManagementCalls(context: context))
}

/// Thread.create arguments for a stack inside the host's writable mapping,
/// with the inaccessible guard below it.
func launchWords(stack: UInt64 = 0x7400_0000, size: UInt64 = 1 << 20, block: UInt64 = 0x6000_0100)
  -> [UInt64]
{
  [0x40_0000, 7, stack, size, block]
}

/// The error code of a call's status; 0 when it succeeded.
func code(_ result: CallResult) -> UInt64 { result.status & 0xffff_ffff }

final class ThreadTests: XCTestCase {
  private func koid(_ host: Host, _ name: UInt64, _ process: UnsafeMutablePointer<ProcessCallState>)
    -> UInt64
  {
    host.object(name, of: process).pointee.koid
  }

  /// LibTessera's Thread.spawn grant is the exact type-specific rights
  /// vocabulary, not the generic object default. The production creation
  /// path uses that mask both as the object ceiling and as the installed
  /// handle's rights, so no thread capability can carry Transfer, Read,
  /// Write or Signal even before duplication is considered.
  func testCreatedThreadUsesTheExactThreadRightsVocabulary() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)

    let made = kernel.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(made.status, 0)
    let object = host.object(made.first, of: process)
    XCTAssertEqual(object.pointee.maximumRights, TarwinObjectRights.threadCreated)

    var context = host.context(process, thread: 0)
    guard case .value = context.checkObject(
      named: made.first, need: TarwinObjectRights.threadCreated)
    else {
      return XCTFail("the created handle does not carry the complete thread grant")
    }
    for right in [TarwinRights.transfer, TarwinRights.read, TarwinRights.write, TarwinRights.signal] {
      guard case .accessDenied = context.checkObject(named: made.first, need: right) else {
        return XCTFail("the created thread handle carried a right outside its vocabulary")
      }
    }
  }

  /// Tarwin §11.3: Thread.create makes a suspended thread with a shadow
  /// stack of an eighth of its stack and never less than the minimum;
  /// Thread.start runs it, once.
  func testACreatedThreadRunsOnlyAfterStart() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)

    let made = kernel.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(made.status, 0)
    let thread = koid(host, made.first, process)
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: process), .hold)
    XCTAssertTrue(host.threadEvents().started.isEmpty)
    XCTAssertEqual(host.threadEvents().prepared.last?.thread, thread)
    XCTAssertEqual(host.threadEvents().prepared.last?.shadow, (1 << 20) / 8)

    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [made.first])), 0)
    XCTAssertEqual(host.threadEvents().started, [thread])
    XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: process), .dispatch)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [made.first])), 23)
    XCTAssertEqual(host.threadEvents().started, [thread])

    host.writable.append(0x7900_0000..<0x7900_8000)
    let small = kernel.call(TarwinCall.threadCreate, launchWords(stack: 0x7900_0000, size: 32 * 1024))
    XCTAssertEqual(small.status, 0)
    XCTAssertEqual(host.threadEvents().prepared.last?.shadow, ThreadLaunch.minimumShadowBytes)
  }

  /// Tarwin §11.3: a stack without its guard, a stack that is not mapped
  /// and a control block that is not mapped are refused, and a refusal
  /// leaves no thread behind.
  func testAThreadWithoutAProperStackIsRefused() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)
    // The mapping continues right below the stack: no guard.
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords(stack: 0x7400_1000))), 1)
    // Only part of the guard is inaccessible.
    host.writable.append(0x7fff_0000..<0x7fff_8000)
    host.writable.append(0x7fff_9000..<0x8000_0000)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords(stack: 0x7fff_9000, size: 0x1000))), 1)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords(stack: 0x5000_0000))), 1)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords(block: 0x100_0000))), 1)
    // The stack runs past the end of its mapping.
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords(size: 1 << 27))), 1)
    host.stacksExhausted = true
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 30)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
    XCTAssertTrue(host.threadEvents().prepared.isEmpty)

    host.stacksExhausted = false
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 0)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 1)
  }

  /// TVISA §19: the machine's memory proof covers the whole 64-byte control
  /// block, while exact adjacency to the stack remains valid input.
  func testControlBlockMemoryProofCoversItsWholeSpan() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)

    let adjacent = kernel.call(TarwinCall.threadCreate, launchWords(block: 0x7410_0000))
    let exactEnd = kernel.call(TarwinCall.threadCreate, launchWords(block: 0x6000_ffc0))
    host.writable.append(0x6100_0000..<0x6100_0020)
    let partial = kernel.call(TarwinCall.threadCreate, launchWords(block: 0x6100_0000))
    XCTAssertEqual([adjacent.status, exactEnd.status, code(partial)], [0, 0, 1])
  }

  /// Tarwin §11.5: a killed job's lifecycle refusal precedes thread machine
  /// preparation and is BadState, never the memory charge's OutOfMemory.
  func testCreateInAKilledJobIsBadStateBeforeMemoryAccounting() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var jobs = taskCalls(host, launcher)
    let job = jobs.call(TarwinCall.jobCreate, [root, host.policy()])
    XCTAssertEqual(job.status, 0)
    let member = host.process(handles: 8, in: host.object(job.first, of: launcher))
    var kernel = threadCalls(host, member)

    XCTAssertEqual(jobs.call(TarwinCall.jobKill, [job.first]).status, 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 23)
    XCTAssertTrue(host.threadEvents().prepared.isEmpty)
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
  }

  /// Tarwin §11.1: the job's thread limit and the process's handle limit
  /// bound Thread.create, and a thread refused after its stacks were made
  /// gives them back.
  func testLimitsBoundThreadCreation() {
    var limits = Host.wide
    limits.threadsPerProcess = 2
    let host = Host(events: 4, rootLimits: limits)
    let process = host.process(handles: 16, threads: 8)
    var kernel = threadCalls(host, process)
    let first = kernel.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 32)
    XCTAssertEqual(host.threadEvents().discarded.count, 1)
    XCTAssertEqual(host.threadEvents().discarded.first, host.threadEvents().prepared.last?.thread)
    host.settleEpoch()
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 2)

    // A thread that has stopped no longer counts.
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [first.first])), 0)
    XCTAssertTrue(
      host.tasks.pointee.threadStopped(
        koid(host, first.first, process), of: process, code: 0, machine: host.machine(0)))
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 0)

    // A full handle table.
    let wide = Host(events: 4, threadObjects: 64)
    let narrow = wide.process(handles: 16, threads: 64)
    var other = threadCalls(wide, narrow)
    var made = 0
    var refusal: UInt64 = 0
    for _ in 0..<64 {
      let result = other.call(TarwinCall.threadCreate, launchWords())
      if result.status != 0 {
        refusal = code(result)
        break
      }
      made += 1
    }
    XCTAssertGreaterThan(made, 0)
    XCTAssertEqual(refusal, 32)
    XCTAssertEqual(wide.threadEvents().discarded.count, 1)
    wide.settleEpoch()
    XCTAssertEqual(wide.threadSpace.pointee.threadCount, made)
  }

  /// Tarwin §11.3: Thread.kill stops a started thread at its next safe
  /// point, once; a thread that never started or has stopped is badState.
  /// When the thread has stopped and its handle is closed, the object is
  /// destroyed and its storage reused.
  func testKillStopsAThreadOnce() {
    let host = Host(events: 4, threadObjects: 2)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)
    var objects = calls(host, process)
    let keeper = kernel.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [keeper.first])), 0)

    for _ in 0..<6 {
      let made = kernel.call(TarwinCall.threadCreate, launchWords())
      XCTAssertEqual(made.status, 0)
      let thread = koid(host, made.first, process)
      XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [made.first])), 23)
      XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [made.first])), 0)
      XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [made.first])), 0)
      XCTAssertEqual(host.taskEvents().stops.last?.thread, thread)
      XCTAssertEqual(host.tasks.pointee.gate(thread: thread, of: process), .stop)
      let stops = host.taskEvents().stops.count
      XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [made.first])), 23)
      XCTAssertEqual(code(kernel.call(TarwinCall.threadSetQos, [made.first, 1])), 23)
      XCTAssertEqual(host.taskEvents().stops.count, stops)

      let object = host.object(made.first, of: process)
      XCTAssertFalse(host.terminated(object))
      XCTAssertTrue(
        host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: host.machine(0)))
      XCTAssertTrue(host.terminated(object))
      XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [made.first])), 23)
      XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [made.first])), 23)
      XCTAssertEqual(code(objects.call(TarwinCall.handleClose, [made.first])), 0)
      XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [made.first])), 2)
    }
    // The other thread was never touched and the process lives on.
    XCTAssertEqual(
      host.tasks.pointee.gate(thread: koid(host, keeper.first, process), of: process), .dispatch)
    XCTAssertFalse(host.terminated(process.pointee.header))
    host.settleEpoch()
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 1)
  }

  /// Tarwin §11.1, §12.3: the job caps a thread's QoS; the realtime class
  /// needs the entitlement and a reservation the scheduler admitted.
  func testQosIsCappedAndRealtimeIsEntitled() {
    let host = Host(events: 4)
    let launcher = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: launcher)
    var jobs = taskCalls(host, launcher)
    let capped = jobs.call(TarwinCall.jobCreate, [root, host.policy(maxQos: 3)])
    XCTAssertEqual(capped.status, 0)

    let low = host.process(
      handles: 8, in: host.object(capped.first, of: launcher),
      entitlements: TarwinEntitlement.schedulingRealtime)
    var lowCalls = threadCalls(host, low)
    let held = lowCalls.call(TarwinCall.threadCreate, launchWords())
    let heldThread = koid(host, held.first, low)
    // A thread that has not started can already be given its class.
    XCTAssertEqual(code(lowCalls.call(TarwinCall.threadSetQos, [held.first, 3])), 0)
    XCTAssertEqual(code(lowCalls.call(TarwinCall.threadSetQos, [held.first, 4])), 4)
    XCTAssertEqual(code(lowCalls.call(TarwinCall.threadSetRealtime, [held.first, 10_000, 1_000, 5_000])), 4)
    XCTAssertEqual(host.threadEvents().policies.map(\.thread), [heldThread])
    XCTAssertEqual(host.threadEvents().policies.last?.policy, .qos(3))

    let plain = host.process(handles: 8)
    var plainCalls = threadCalls(host, plain)
    let ordinary = plainCalls.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(plainCalls.call(TarwinCall.threadSetQos, [ordinary.first, 4])), 0)
    XCTAssertEqual(code(plainCalls.call(TarwinCall.threadSetQos, [ordinary.first, 5])), 5)
    XCTAssertEqual(code(plainCalls.call(TarwinCall.threadSetRealtime, [ordinary.first, 10_000, 1_000, 5_000])), 5)

    let entitled = host.process(handles: 8, entitlements: TarwinEntitlement.schedulingRealtime)
    var entitledCalls = threadCalls(host, entitled)
    let urgent = entitledCalls.call(TarwinCall.threadCreate, launchWords())
    let urgentThread = koid(host, urgent.first, entitled)
    // No reservation yet: the scheduler has nothing to run it under.
    XCTAssertEqual(code(entitledCalls.call(TarwinCall.threadSetQos, [urgent.first, 5])), 10)
    XCTAssertEqual(code(entitledCalls.call(TarwinCall.threadSetRealtime, [urgent.first, 10_000, 1_000, 5_000])), 0)
    XCTAssertEqual(
      host.threadEvents().policies.last?.policy,
      .realtime(period: 10_000, computation: 1_000, constraint: 5_000))
    XCTAssertEqual(code(entitledCalls.call(TarwinCall.threadSetQos, [urgent.first, 2])), 0)
    XCTAssertEqual(code(entitledCalls.call(TarwinCall.threadSetQos, [urgent.first, 5])), 0)
    XCTAssertEqual(host.threadEvents().policies.last?.thread, urgentThread)
  }

  /// Tarwin §9.2: a thread handle is checked for its type and for Manage.
  func testThreadCallsCheckTheHandle() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)
    var objects = calls(host, process)
    let job = host.install(host.tasks.pointee.rootJob, in: process)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [job])), 3)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [job])), 3)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [0xdead_0000])), 2)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSetQos, [0xdead_0000, 1])), 2)

    let made = kernel.call(TarwinCall.threadCreate, launchWords())
    let weak = objects.call(TarwinCall.handleDuplicate, [made.first, TarwinRights.wait])
    XCTAssertEqual(weak.status, 0)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [weak.first])), 4)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadKill, [weak.first])), 4)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadSetQos, [weak.first, 1])), 4)
    XCTAssertTrue(host.threadEvents().started.isEmpty)
    // The thread's handle cannot be given the right to leave the process.
    XCTAssertNotEqual(
      objects.call(
        TarwinCall.handleDuplicate, [made.first, TarwinRights.wait | TarwinRights.transfer]
      ).status, 0)
  }

  /// Tarwin §11.5: an exiting process stops the threads it created, started
  /// or not, takes no new thread, and terminates when they have stopped.
  func testAnExitingProcessStopsItsCreatedThreads() {
    let host = Host(events: 4)
    let process = host.process(handles: 16)
    var kernel = threadCalls(host, process)
    let waiting = kernel.call(TarwinCall.threadCreate, launchWords())
    let running = kernel.call(TarwinCall.threadCreate, launchWords())
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [running.first])), 0)
    let threads = [koid(host, waiting.first, process), koid(host, running.first, process)]

    XCTAssertTrue(
      host.tasks.pointee.terminate(process, cause: TaskExit(.killed, code: 0), machine: host.machine(0)))
    XCTAssertEqual(Set(host.taskEvents().stops.map(\.thread)), Set(threads))
    XCTAssertEqual(code(kernel.call(TarwinCall.threadCreate, launchWords())), 23)
    XCTAssertEqual(code(kernel.call(TarwinCall.threadStart, [waiting.first])), 23)
    for thread in threads {
      XCTAssertFalse(host.terminated(process.pointee.header))
      XCTAssertTrue(
        host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: host.machine(0)))
    }
    XCTAssertTrue(host.terminated(process.pointee.header))
    host.settleEpoch()
    XCTAssertEqual(host.threadSpace.pointee.threadCount, 0)
  }

  /// Threads created, started, killed and closed from many CPUs at once, in
  /// one process and beside each other, leave no thread object behind.
  func testThreadCallsFromManyThreadsLeaveNothingBehind() {
    let workers = 4
    let host = Host(events: 4, threads: workers + 1, cpus: workers + 1, threadObjects: 12)
    let process = host.process(handles: 64, threads: 64)
    // One thread that stays, so the process does not end between rounds.
    _ = host.thread(in: process)
    let rounds = 2_000
    let running = (1...workers).map { worker in
      Running<Int> {
        let machine = host.machine(worker)
        var kernel = threadCalls(host, process, slot: worker)
        var objects = calls(host, process, thread: worker)
        var done = 0
        for round in 0..<rounds {
          let made = kernel.call(TarwinCall.threadCreate, launchWords())
          guard made.status == 0 else {
            host.space.pointee.reclaim(limit: 4)
            continue
          }
          let thread = host.object(made.first, of: process).pointee.koid
          if round & 1 == 0 {
            _ = kernel.call(TarwinCall.threadStart, [made.first])
            _ = kernel.call(TarwinCall.threadSetQos, [made.first, UInt64(round % 5)])
            _ = kernel.call(TarwinCall.threadKill, [made.first])
            if host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: machine) {
              done += 1
            }
            _ = objects.call(TarwinCall.handleClose, [made.first])
          } else {
            // Closed first: the process alone keeps the thread until it stops.
            _ = objects.call(TarwinCall.handleClose, [made.first])
            if host.tasks.pointee.threadStopped(thread, of: process, code: 0, machine: machine) {
              done += 1
            }
          }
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
    XCTAssertEqual(host.threadEvents().discarded.count, 0)
  }
}
