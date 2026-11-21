import TarwinABI
import TarwinRandomCalls
import TarwinRandomCore
import TarwinSyscall
import XCTest

private final class RandomCallContext: KernelRandomCallContext {
  let userRange: Range<UInt64> = 0x1000..<0x2000
  var copySucceeds = true
  var seedCalls = 0
  var copyCalls = 0
  var copiedBytes: [UInt8] = []

  func freshSeed(into output: UnsafeMutableRawBufferPointer) -> RandomEpoch? {
    seedCalls += 1
    for index in 0..<output.count { output[index] = UInt8(truncatingIfNeeded: 0x40 + index) }
    return .virtualMachine(low: 9, high: 10)
  }

  func copyOut(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    copyCalls += 1
    copiedBytes = Array(bytes)
    return copySucceeds
  }
}

final class RandomCallTests: XCTestCase {
  private func invoke(
    _ context: RandomCallContext, address: UInt64
  ) -> CallResult {
    var calls = RandomCalls(context: context)
    let words = [address]
    return words.withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.randomFill, words: $0)
    }
  }

  func testSuccessfulRandomFillCopiesSeedAndReturnsItsEpoch() {
    let context = RandomCallContext()
    let result = invoke(context, address: 0x1000)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 9)
    XCTAssertEqual(result.second, 10)
    XCTAssertEqual(context.seedCalls, 1)
    XCTAssertEqual(context.copyCalls, 1)
    XCTAssertEqual(context.copiedBytes.count, 32)
  }

  func testCopyFailureIsAnErrorAndDoesNotReportTheEpochAsDelivered() {
    let context = RandomCallContext()
    context.copySucceeds = false
    let result = invoke(context, address: 0x1000)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(result.first, 0)
    XCTAssertEqual(result.second, 0)
    XCTAssertEqual(context.seedCalls, 1)
    XCTAssertEqual(context.copyCalls, 1)
  }

  func testInvalidUserRangeDoesNotEnterTheRandomGenerator() {
    let context = RandomCallContext()
    XCTAssertNotEqual(invoke(context, address: 0x0fff).status, 0)
    XCTAssertNotEqual(invoke(context, address: 0x2000 - 31).status, 0)
    XCTAssertEqual(context.seedCalls, 0)
    XCTAssertEqual(context.copyCalls, 0)
  }
}
