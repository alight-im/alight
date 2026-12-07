import TarwinTaskCore
import XCTest

final class ProcessStopWatchTests: XCTestCase {
  private func withTable<T>(
    processes processCapacity: Int,
    watches watchCapacity: Int,
    _ body: (inout ProcessStopWatchTable) throws -> T
  ) rethrows -> T {
    var processStorage = [ProcessStopProcessSlot](
      repeating: ProcessStopProcessSlot(), count: processCapacity)
    var watchStorage = [ProcessStopWatchSlot](
      repeating: ProcessStopWatchSlot(), count: watchCapacity)
    return try processStorage.withUnsafeMutableBufferPointer { processBuffer in
      try watchStorage.withUnsafeMutableBufferPointer { watchBuffer in
        var table = ProcessStopWatchTable(
          processStorage: processBuffer, watchStorage: watchBuffer)
        return try body(&table)
      }
    }
  }

  private func admit(_ table: inout ProcessStopWatchTable, _ id: UInt64) -> ProcessStopProcessToken {
    guard case .admitted(let token) = table.admitProcess(id) else {
      fatalError("process admission failed")
    }
    return token
  }

  @discardableResult
  private func register(
    _ table: inout ProcessStopWatchTable,
    _ process: ProcessStopProcessToken,
    port: UInt64,
    key: UInt64
  ) -> ProcessStopWatchToken {
    guard case .registered(let token) = table.registerWatch(
      process: process, port: port, key: key)
    else {
      fatalError("watch registration failed")
    }
    return token
  }

  func testStopRequestPostsEveryArmedWatchExactlyOnce() {
    withTable(processes: 2, watches: 4) { table in
      let process = admit(&table, 10)
      let first = register(&table, process, port: 100, key: 1)
      let second = register(&table, process, port: 100, key: 2)
      var posts: [ProcessStopWatchCompletion] = []
      let outcome = table.askToStop(process) { completion in
        posts.append(completion)
        return true
      }
      XCTAssertEqual(outcome, .requested(posted: 2, withdrawn: 0))
      XCTAssertEqual(
        Set(posts.map { "\($0.port):\($0.key)" }), ["100:1", "100:2"])
      XCTAssertEqual(table.askToStop(process) { _ in true }, .alreadyRequested)
      XCTAssertEqual(table.cancelWatch(first), .invalidWatchToken)
      XCTAssertEqual(table.cancelWatch(second), .invalidWatchToken)
    }
  }

  func testStopRequestIsLevelStateForLaterRegistrations() {
    withTable(processes: 1, watches: 1) { table in
      let process = admit(&table, 10)
      XCTAssertEqual(table.askToStop(process) { _ in true }, .requested(posted: 0, withdrawn: 0))
      XCTAssertEqual(
        table.registerWatch(process: process, port: 100, key: 7),
        .completeNow(ProcessStopWatchCompletion(port: 100, key: 7)))
      XCTAssertEqual(
        table.terminateProcess(process), .retired(withdrawnWatches: 0))
    }
  }

  func testCancellationWithdrawsOnlyTheExactPairBeforeRequest() {
    withTable(processes: 2, watches: 3) { table in
      let process = admit(&table, 10)
      let other = admit(&table, 11)
      let cancelled = register(&table, process, port: 100, key: 1)
      _ = register(&table, process, port: 100, key: 2)
      _ = register(&table, other, port: 100, key: 3)
      XCTAssertEqual(
        table.cancelWatch(cancelled),
        .cancelled(ProcessStopWatchCompletion(port: 100, key: 1)))
      XCTAssertEqual(table.cancelWatch(port: 100, key: 1), .notFound)
      XCTAssertEqual(
        table.cancelWatch(port: 100, key: 3),
        .cancelled(ProcessStopWatchCompletion(port: 100, key: 3)))
      var posts: [ProcessStopWatchCompletion] = []
      XCTAssertEqual(
        table.askToStop(process) { completion in
          posts.append(completion)
          return true
        },
        .requested(posted: 1, withdrawn: 0))
      XCTAssertEqual(posts, [ProcessStopWatchCompletion(port: 100, key: 2)])
    }
  }

  func testUndeliverableCompletionWithdrawsItsRegistration() {
    withTable(processes: 1, watches: 2) { table in
      let process = admit(&table, 10)
      let failing = register(&table, process, port: 50, key: 1)
      _ = register(&table, process, port: 51, key: 1)
      var attempted: [UInt64] = []
      XCTAssertEqual(
        table.askToStop(process) { completion in
          attempted.append(completion.port)
          return completion.port != 50
        },
        .requested(posted: 1, withdrawn: 1))
      XCTAssertEqual(Set(attempted), [50, 51])
      XCTAssertEqual(table.cancelWatch(failing), .invalidWatchToken)
      XCTAssertEqual(table.cancelWatch(port: 50, key: 1), .notFound)
    }
  }

  func testTerminationWithdrawsArmedWatchesAndStaleTokensNeverRevalidate() {
    withTable(processes: 1, watches: 2) { table in
      let old = admit(&table, 10)
      let oldWatch = register(&table, old, port: 100, key: 1)
      XCTAssertEqual(table.terminateProcess(old), .retired(withdrawnWatches: 1))
      XCTAssertEqual(table.registerWatch(process: old, port: 101, key: 1), .invalidProcessToken)
      XCTAssertEqual(table.cancelWatch(oldWatch), .invalidWatchToken)
      let replacement = admit(&table, 10)
      XCTAssertEqual(table.registerWatch(process: old, port: 101, key: 1), .invalidProcessToken)
      XCTAssertEqual(table.terminateProcess(replacement), .retired(withdrawnWatches: 0))
    }
  }

  func testDuplicateAndInvalidRegistrationRefuseBeforeMutation() {
    withTable(processes: 1, watches: 1) { table in
      let process = admit(&table, 10)
      XCTAssertEqual(table.admitProcess(10), .duplicateProcess)
      XCTAssertEqual(table.admitProcess(0), .invalidProcess)
      _ = register(&table, process, port: 100, key: 1)
      XCTAssertEqual(
        table.registerWatch(process: process, port: 100, key: 1), .duplicateWatch)
      XCTAssertEqual(table.registerWatch(process: process, port: 0, key: 2), .invalidWatch)
      XCTAssertEqual(table.registerWatch(process: process, port: 101, key: 2), .capacityExhausted)
      XCTAssertEqual(
        table.askToStop(process) { _ in true }, .requested(posted: 1, withdrawn: 0))
    }
  }

  /// Lookup, cancellation and request fanout use intrusive indexes and the
  /// target process's chain. A large unrelated population must not become
  /// part of the work needed to cancel one pair or stop one process.
  func testStopWatchLookupCancellationAndFanoutBenchmarkAtScale() {
    withTable(processes: 1024, watches: 2176) { table in
      var tokens: [UInt64: ProcessStopProcessToken] = [:]
      for id in 1...UInt64(1024) {
        tokens[id] = admit(&table, id)
      }
      for id in 1...UInt64(1024) {
        _ = register(&table, tokens[id]!, port: 10_000 + id, key: 1)
        _ = register(&table, tokens[id]!, port: 20_000 + id, key: id)
      }
      let target = tokens[512]!
      for key in 2...UInt64(65) {
        _ = register(&table, target, port: 90_000, key: key)
      }
      var random: UInt64 = 0x9E37_79B9_7F4A_7C15
      var failed = false
      measureKernelOperations {
        for _ in 0..<512 {
          random ^= random << 13
          random ^= random >> 7
          random ^= random << 17
          let id = 1 + random % 1024
          if table.token(forProcess: id) == nil { failed = true }
        }
      }
      XCTAssertFalse(failed)
      var posts = 0
      XCTAssertEqual(
        table.askToStop(target) { completion in
          if completion.port == 90_000 || completion.port == 10_512 || completion.port == 20_512 {
            posts += 1
          }
          return true
        },
        .requested(posted: 66, withdrawn: 0))
      XCTAssertEqual(posts, 66)
      XCTAssertEqual(table.askToStop(target) { _ in true }, .alreadyRequested)
      for id in 1...UInt64(1024) where id != 512 {
        if table.cancelWatch(port: 10_000 + id, key: 1) == .notFound { failed = true }
      }
      XCTAssertFalse(failed)
    }
  }
}
