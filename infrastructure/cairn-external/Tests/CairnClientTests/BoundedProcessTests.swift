//! Mount lifecycle subprocesses answer their caller in bounded time, even
//! when the subprocess itself has to be killed.

import Foundation
import Testing

@testable import CairnExternalFramework

struct BoundedProcessTests {
  /// Output is captured without the pipe-capacity deadlock a synchronous
  /// `readDataToEndOfFile` after `waitUntilExit` would have.
  @Test func testAProcessOutputIsCaptured() async throws {
    let result = try await runBoundedProcess(
      "/bin/sh", ["-c", "printf out; printf err >&2"], limit: .seconds(5))
    #expect(
      result.status == 0
        && String(decoding: result.stdout, as: UTF8.self) == "out"
        && String(decoding: result.stderr, as: UTF8.self) == "err")
  }

  /// More output than a pipe can hold still completes: the output goes to
  /// files, so the child never blocks filling a pipe nobody is draining.
  @Test func testOutputBeyondPipeCapacityDoesNotDeadlock() async throws {
    let result = try await runBoundedProcess(
      "/bin/dd", ["if=/dev/zero", "bs=1024", "count=256"], limit: .seconds(5))
    #expect(result.status == 0 && result.stdout.count == 256 * 1024)
  }

  /// A quiet nonzero exit still explains itself through its status; a
  /// killed mount tool often leaves no stderr at all.
  @Test func testAQuietFailureKeepsItsStatus() {
    let failure = boundedProcessFailure(
      BoundedProcessResult(status: 127, stdout: Data(), stderr: Data()))

    #expect(failure.description.contains("127"))
  }

  /// A process past its limit is killed and the caller returns at once,
  /// rather than waiting for the process's own full duration.
  @Test func testAProcessPastItsLimitIsKilled() async throws {
    let started = ContinuousClock.now
    let result = try await runBoundedProcess(
      "/bin/sleep", ["30"], limit: .milliseconds(100), terminationGrace: .seconds(1))
    #expect(result.status != 0 && ContinuousClock.now - started < .seconds(2))
  }
}
