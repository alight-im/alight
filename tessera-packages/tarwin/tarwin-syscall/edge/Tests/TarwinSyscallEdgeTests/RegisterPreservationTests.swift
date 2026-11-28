import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import XCTest

final class RegisterPreservationTests: XCTestCase {
  func testArm64AcceptsExactResultPlacementAndPreservesEverythingElse() {
    let before = (0..<31).map { UInt64(0x1000 + $0) }
    var after = before
    let result = CallResult(status: 1, detail: 2, first: 3, second: 4)
    after[0] = result.status
    after[1] = result.detail
    after[2] = result.first
    after[3] = result.second
    XCTAssertNil(arm64RegisterConformanceIssue(before: before, after: after, result: result))
  }

  func testArm64ReportsCallNumberRegisterMutationAsPreservationViolation() {
    let before = [UInt64](repeating: 0x44, count: 31)
    var after = before
    after[16] ^= 1
    let issue = arm64RegisterConformanceIssue(before: before, after: after, result: CallResult())
    XCTAssertEqual(
      issue,
      .nonResultRegisterMutated(
        bank: .aarch64, register: 16, before: before[16], after: after[16]))
  }

  func testArm64ReportsFirstWrongResultWord() {
    let before = [UInt64](repeating: 0, count: 31)
    var after = before
    after[0] = 9
    after[1] = 8
    after[2] = 7
    after[3] = 6
    let issue = arm64RegisterConformanceIssue(
      before: before, after: after,
      result: CallResult(status: 9, detail: 8, first: 7, second: 5))
    XCTAssertEqual(
      issue,
      .resultRegisterMismatch(
        bank: .aarch64, register: 3, word: .secondValue, expected: 5, actual: 6))
  }

  func testX64PreservesNonResultArgumentRegistersAndPlacesResults() {
    var before = X64SyscallFrame()
    before.rbx = 1
    before.rsp = 2
    before.rbp = 3
    before.r8 = 8
    before.r9 = 9
    before.r10 = 10
    before.r12 = 12
    before.r13 = 13
    before.r14 = 14
    before.r15 = 15
    var after = before
    let result = CallResult(status: 90, detail: 91, first: 92, second: 93)
    after.rax = result.status
    after.rdx = result.detail
    after.rsi = result.first
    after.rdi = result.second
    XCTAssertNil(x64RegisterConformanceIssue(before: before, after: after, result: result))

    after.r10 ^= 1
    XCTAssertEqual(
      x64RegisterConformanceIssue(before: before, after: after, result: result),
      .nonResultRegisterMutated(
        bank: .x64, register: X64ArchitecturalRegister.r10.rawValue,
        before: before.r10, after: after.r10))
  }

  func testX64RcxAndR11AreArchitecturalControlNotGeneralPreservationEvidence() {
    var before = X64SyscallFrame()
    before.rcx = 0x1234
    before.r11 = 0x202
    var after = before
    after.rcx = 0x1236
    after.r11 = 0x206
    XCTAssertNil(x64RegisterConformanceIssue(before: before, after: after, result: CallResult()))
  }

  func testRv64AcceptsOnlyA0ThroughA3AsResultWrites() {
    var before = [UInt64](repeating: 0x55, count: 32)
    before[0] = 0
    let afterStart = before
    var after = afterStart
    let result = CallResult(status: 10, detail: 11, first: 12, second: 13)
    after[10] = result.status
    after[11] = result.detail
    after[12] = result.first
    after[13] = result.second
    XCTAssertNil(rv64RegisterConformanceIssue(before: before, after: after, result: result))

    after[17] ^= 1
    XCTAssertEqual(
      rv64RegisterConformanceIssue(before: before, after: after, result: result),
      .nonResultRegisterMutated(
        bank: .rv64, register: 17, before: before[17], after: after[17]))
  }

  func testMalformedFrameShapeIsReportedBeforeRegisterContent() {
    XCTAssertEqual(
      arm64RegisterConformanceIssue(before: [], after: [], result: CallResult()),
      .wrongRegisterCount(bank: .aarch64, expected: 31, actual: 0))
    XCTAssertEqual(
      rv64RegisterConformanceIssue(
        before: [UInt64](repeating: 0, count: 31),
        after: [UInt64](repeating: 0, count: 32), result: CallResult()),
      .wrongRegisterCount(bank: .rv64, expected: 32, actual: 31))
  }

  func testResultRegisterIndexesMatchTheArchitectureABIs() {
    XCTAssertEqual(syscallResultRegisterIndexes(isa: .aarch64), [0, 1, 2, 3])
    XCTAssertEqual(syscallResultRegisterIndexes(isa: .x64), [0, 2, 6, 7])
    XCTAssertEqual(syscallResultRegisterIndexes(isa: .rv64), [10, 11, 12, 13])
  }
}
