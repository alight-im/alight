import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class LifecycleTaskContext {
  var yields = 0
  var exitedCodes: [Int64] = []
  var crashReporters: [UInt64] = []
}

extension LifecycleTaskContext: CurrentProcessContext {
  func withCaller<R>(_ body: (inout ProcessExecution, borrowing JobTree) -> R) -> R? { nil }
}

extension LifecycleTaskContext: ExitingProcessContext {
  func withExitingCaller(
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> Bool
  ) -> Bool? { nil }
}

extension LifecycleTaskContext: ProcessControlContext {
  func withProcess<R>(
    named: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
}

extension LifecycleTaskContext: ProcessCreationContext {
  var userRange: Range<UInt64> { 0..<UInt64.max }
  func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { true }
  func preflight(launch: UInt64, job: UInt64) -> ProcessCreateOutcome? { nil }
  func createProcess(_ request: ProcessCreateRequest) -> ProcessCreateOutcome { .outOfMemory }
  func startProcess(named: UInt64) -> ProcessStartOutcome { .badState }
}

extension LifecycleTaskContext: JobControlContext {
  func withJob<R>(
    named: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
  func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? { nil }
  func unmint(_ header: UnsafePointer<ObjectHeader>) {}
}

extension LifecycleTaskContext: CurrentThreadContext {
  func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> R? { nil }
}

extension LifecycleTaskContext: ThreadExitContext {
  func exitCurrentThread(code: Int64) { exitedCodes.append(code) }
}

extension LifecycleTaskContext: CrashReporterContext {
  func registerCrashReporter(named: UInt64) -> CrashReporterLookup {
    crashReporters.append(named)
    return .registered
  }
}

extension LifecycleTaskContext: ThreadCreationContext {
  func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome { .badState }
  func startThread(named: UInt64) -> ThreadStartOutcome { .badState }
}

extension LifecycleTaskContext: ThreadManagementContext {
  func applyThread(named: UInt64, need: UInt64, operation: ThreadOperation) -> ThreadApplyLookup {
    .invalidHandle
  }
}

extension LifecycleTaskContext: ThreadControlContext {
  func yieldNow() { yields += 1 }
  func sleep(until deadline: UInt64) -> Bool { false }
  func tlsBase() -> UInt64 { 0 }
  func setTlsBase(_ base: UInt64) {}
}

extension LifecycleTaskContext: ThreadSpawnContext {
  func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { true }
  func spawn(
    entry: UInt64, argument: UInt64, stackSize: UInt64, guardSize: UInt64,
    qos: UInt32, detached: Bool, name: UnsafeRawBufferPointer
  ) -> ThreadSpawnOutcome { .badState }
}

private struct LifecycleThreadObjects: ThreadObjectContext {
  func withThread<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> { .invalidHandle }
}

private final class LifecycleLaunchContext {
  var preflights: [(executable: UInt64, job: UInt64, port: UInt64)] = []
  var launches = 0
}

extension LifecycleLaunchContext: ProcessLaunchContext {
  var userRange: Range<UInt64> { 0..<UInt64.max }
  func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { true }
  func preflight(executable: UInt64, job: UInt64, port: UInt64) -> ProcessLaunchOutcome? {
    preflights.append((executable, job, port))
    return nil
  }
  func launch(
    executable: UInt64, name: UnsafeRawBufferPointer, arguments: UInt64,
    initialEntries: UnsafeRawBufferPointer, initialCount: UInt32, flags: UInt32, job: UInt64,
    stackSize: UInt64, port: UInt64, key: UInt64
  ) -> ProcessLaunchOutcome {
    launches += 1
    return .submitted
  }
}

final class LifecycleCallRoutingTests: XCTestCase {
  private func makeCalls() -> (
    LifecycleCalls<LifecycleTaskContext, LifecycleThreadObjects, LifecycleLaunchContext>,
    LifecycleTaskContext, LifecycleLaunchContext
  ) {
    let task = LifecycleTaskContext()
    let launch = LifecycleLaunchContext()
    return (
      LifecycleCalls(
        task: task,
        object: LifecycleThreadObjects(),
        launch: launch,
        processDefaultStackSize: 1024 * 1024,
        threadSpawnISA: .aarch64), task, launch)
  }

  func testThreadYieldReachesTheTaskContext() {
    var (calls, task, _) = makeCalls()
    let words: [UInt64] = []
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.threadYield, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(task.yields, 1)
  }

  func testProcessLaunchIsPartOfTheLifecycleSurface() {
    var (calls, _, launch) = makeCalls()
    let words: [UInt64] = [11, 0, 22, 33]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.processLaunch, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(launch.launches, 1)
    XCTAssertEqual(launch.preflights.count, 2)
    XCTAssertEqual(launch.preflights.first?.executable, 11)
    XCTAssertEqual(launch.preflights.first?.port, 22)
  }


  func testEveryLifecycleCallNumberHasExactlyOneRoutedProvider() {
    let (calls, _, _) = makeCalls()
    let numbers: [UInt64] = [
      TarwinCall.crashSetReporter,
      TarwinCall.jobCreate, TarwinCall.jobKill, TarwinCall.jobSetPolicy,
      TarwinCall.jobFreeze, TarwinCall.jobThaw,
      TarwinCall.processCurrent, TarwinCall.processExit, TarwinCall.processKill,
      TarwinCall.processLaunch, TarwinCall.processResume, TarwinCall.processSuspend,
      TarwinCall.processCreate, TarwinCall.processStart,
      TarwinCall.threadCurrent, TarwinCall.threadExit, TarwinCall.threadId,
      TarwinCall.threadKill, TarwinCall.threadSetQos, TarwinCall.threadSetRealtime,
      TarwinCall.threadSetTlsBase, TarwinCall.threadSleep, TarwinCall.threadSpawn,
      TarwinCall.threadTlsBase, TarwinCall.threadYield,
      TarwinCall.threadCreate, TarwinCall.threadStart,
    ]
    for number in numbers {
      XCTAssertNotNil(calls.argumentCount(for: number), "unrouted lifecycle call \(number)")
    }
  }

  func testCrashReporterIsPartOfTheLifecycleSurface() {
    var (calls, task, _) = makeCalls()
    let words: [UInt64] = [77]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.crashSetReporter, words: buffer)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(task.crashReporters, [77])
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.crashSetReporter), 1)
  }

  func testUnownedNumberFailsClosedWithoutTouchingContexts() {
    var (calls, task, launch) = makeCalls()
    let words: [UInt64] = [1, 2, 3, 4]
    let result = words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.memoryCreate, words: buffer)
    }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(task.yields, 0)
    XCTAssertEqual(launch.launches, 0)
    XCTAssertTrue(launch.preflights.isEmpty)
    XCTAssertTrue(task.crashReporters.isEmpty)
  }
}
