import TarwinIPCRoundTrip
import XCTest

/// A kernel that hands each call straight to the workload's own server, with
/// a clock that advances a fixed step per call, so a trial's figures are
/// known exactly.
private struct LoopKernel: RoundTripKernel {
  var clock: UInt64 = 1_000
  var step: UInt64
  var calls: UInt64 = 0
  /// Calls numbered from this one on come back unanswered.
  var silentFrom: UInt64 = .max
  /// Calls numbered from this one on come back as the request itself.
  var echoFrom: UInt64 = .max
  var pending: [UInt8]? = nil
  var answered: [UInt8] = []

  mutating func call(
    request: UnsafeMutableRawBufferPointer, response: UnsafeMutableRawBufferPointer
  ) -> Int? {
    calls += 1
    clock += step
    if calls >= silentFrom { return nil }
    request.storeBytes(of: calls.littleEndian, as: UInt64.self)
    if calls >= echoFrom {
      response.copyMemory(from: UnsafeRawBufferPointer(request))
      return request.count
    }
    pending = Array(request)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer { scratch.deallocate() }
    _ = RoundTripServer.serve(&self, scratch: scratch)
    response.copyBytes(from: answered)
    return answered.count
  }

  mutating func receive(request: UnsafeMutableRawBufferPointer)
    -> (transaction: UInt64, bytes: Int)?
  {
    guard let message = pending else { return nil }
    pending = nil
    request.copyBytes(from: message)
    return (calls, message.count)
  }

  mutating func replyAndReceive(
    transaction: UInt64, message: UnsafeMutableRawBufferPointer, responseBytes: Int
  ) -> RoundTripNext {
    guard transaction == calls,
      message.loadUnaligned(as: UInt64.self) == calls.littleEndian
    else { return .failed }
    answered = Array(message[..<responseBytes])
    // The one caller is waiting for this answer: no request follows it.
    return .replied
  }

  mutating func now() -> UInt64 { clock }
}

final class RoundTripWorkloadTests: XCTestCase {
  private func run(_ kernel: inout LoopKernel, warmup: UInt64, rounds: UInt64) -> RoundTripResult {
    let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer {
      request.deallocate()
      response.deallocate()
    }
    return RoundTripClient.run(
      &kernel, request: request, response: response, warmup: warmup, rounds: rounds)
  }

  private func text(_ result: RoundTripResult) -> String {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 40, alignment: 1)
    defer { bytes.deallocate() }
    let count = result.microseconds(into: bytes)
    return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[..<count]), as: UTF8.self)
  }

  func testATrialTimesOnlyTheRoundsAfterTheWarmUpAndEveryCallIsServed() {
    var kernel = LoopKernel(step: 437)
    let result = run(&kernel, warmup: 25, rounds: 300)
    XCTAssertEqual(kernel.calls, 325)
    XCTAssertEqual(result, RoundTripResult(rounds: 300, nanoseconds: 300 * 437, failures: 0))
    XCTAssertEqual(result.picosecondsEach, 437_000)
    XCTAssertEqual(text(result), "0.437000")
  }

  func testACallThatFailsMakesTheTrialNoMeasurement() {
    var kernel = LoopKernel(step: 500, silentFrom: 40)
    let result = run(&kernel, warmup: 10, rounds: 50)
    XCTAssertEqual(result.failures, 21)
    XCTAssertNil(result.picosecondsEach)
    XCTAssertEqual(text(result), "")
  }

  func testARequestHandedBackIsNotAReplyEvenDuringTheWarmUp() {
    var kernel = LoopKernel(step: 500, echoFrom: 3)
    let result = run(&kernel, warmup: 5, rounds: 5)
    XCTAssertEqual(result.failures, 8)
    XCTAssertNil(result.picosecondsEach)
  }

  func testTheValueIsWrittenToThePicosecondWhateverItsSize() {
    // 1 ns over 3 rounds: a third of a nanosecond each, rounded down.
    XCTAssertEqual(text(RoundTripResult(rounds: 3, nanoseconds: 1, failures: 0)), "0.000333")
    XCTAssertEqual(
      text(RoundTripResult(rounds: 7, nanoseconds: 86_415_000, failures: 0)), "12345.000000")
    // The product is taken at full width: an interval whose picoseconds
    // overflow 64 bits still divides when the quotient fits.
    let long = RoundTripResult(rounds: 1 << 12, nanoseconds: 1 << 60, failures: 0)
    XCTAssertEqual(text(long), "281474976710.656000")
    XCTAssertNil(RoundTripResult(rounds: 1, nanoseconds: 1 << 60, failures: 0).picosecondsEach)
    XCTAssertNil(RoundTripResult(rounds: 0, nanoseconds: 9, failures: 0).picosecondsEach)
    // Too little room writes nothing rather than a cut value.
    let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 7, alignment: 1)
    defer { small.deallocate() }
    XCTAssertEqual(
      RoundTripResult(rounds: 1, nanoseconds: 1_000, failures: 0).microseconds(into: small), 0)
  }

  private func capture(
    _ result: RoundTripResult, system: String = "tarwin", workload: String = "pipe",
    capacity: Int = 512
  ) -> (count: Int, text: String, untouchedTail: Bool) {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 1)
    bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    defer { bytes.deallocate() }
    var count = 0
    system.utf8.withContiguousStorageIfAvailable { systemBytes in
      workload.utf8.withContiguousStorageIfAvailable { workloadBytes in
        count = RoundTripCapture.write(
          result: result,
          system: UnsafeRawBufferPointer(systemBytes),
          workload: UnsafeRawBufferPointer(workloadBytes),
          cpu: 2, warmup: 10_000, into: bytes)
      }
    }
    return (
      count,
      String(decoding: UnsafeRawBufferPointer(rebasing: bytes[..<count]), as: UTF8.self),
      count == capacity || bytes[count] == 0xa5
    )
  }

  func testCaptureMatchesTheLinuxRoundTripLogShapeExactly() {
    let result = RoundTripResult(rounds: 200_000, nanoseconds: 87_400_000, failures: 0)
    let made = capture(result)
    XCTAssertTrue(made.untouchedTail)
    XCTAssertEqual(
      made.text,
      "tarwin-ipc-round-trip\tv1\n"
        + "system\ttarwin\n"
        + "workload\tpipe\n"
        + "cpu\t2\n"
        + "bytes\t64\n"
        + "warmup\t10000\n"
        + "rounds\t200000\n"
        + "nanoseconds\t87400000\n"
        + "failures\t0\n"
        + "microseconds\t0.437000\n")
    XCTAssertEqual(made.count, made.text.utf8.count)

    // The preflight size is exact, not merely conservative: exactly the
    // capture's length is enough and one byte less is not.
    let exact = capture(result, capacity: made.count)
    XCTAssertEqual(exact.count, made.count)
    XCTAssertEqual(exact.text, made.text)
    let short = capture(result, capacity: made.count - 1)
    XCTAssertEqual(short.count, 0)
    XCTAssertTrue(short.untouchedTail)
  }

  func testCapturePreservesTheWriteNothingBoundary() {
    let valid = RoundTripResult(rounds: 3, nanoseconds: 1, failures: 0)
    var made = capture(valid, capacity: 1)
    XCTAssertEqual(made.count, 0)
    XCTAssertTrue(made.untouchedTail)
    made = capture(RoundTripResult(rounds: 1, nanoseconds: 1, failures: 1))
    XCTAssertEqual(made.count, 0)
    XCTAssertTrue(made.untouchedTail)
    made = capture(valid, system: "bad\tsystem")
    XCTAssertEqual(made.count, 0)
    XCTAssertTrue(made.untouchedTail)
    made = capture(valid, workload: "bad\nworkload")
    XCTAssertEqual(made.count, 0)
    XCTAssertTrue(made.untouchedTail)
    made = capture(valid, workload: "bad workload")
    XCTAssertEqual(made.count, 0)
    XCTAssertTrue(made.untouchedTail)
  }

  func testCaptureWritesOnlyTheCanonicalSystemAndWorkloadTokens() {
    let valid = RoundTripResult(rounds: 3, nanoseconds: 1, failures: 0)
    for system in ["tarwin", "linux"] {
      for workload in ["pipe", "unix-socket", "futex"] {
        XCTAssertNotEqual(capture(valid, system: system, workload: workload).count, 0)
      }
    }
    for system in ["", "darwin", "Tarwin", "linux\0"] {
      let made = capture(valid, system: system)
      XCTAssertEqual(made.count, 0)
      XCTAssertTrue(made.untouchedTail)
    }
    for workload in ["", "unix", "pipe-pair", "futex\0"] {
      let made = capture(valid, workload: workload)
      XCTAssertEqual(made.count, 0)
      XCTAssertTrue(made.untouchedTail)
    }
  }
}
