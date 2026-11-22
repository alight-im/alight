import TarwinABI
import TarwinSyscall
import XCTest

@testable import TarwinKernelCalls

/// Files 11 (Write only) and 12 (Read only), port 22.
private struct Files: FileIoContext {
  var controls: [(UInt64, [UInt64])] = []
  var controlOutcome: FileIoOutcome = .submitted
  let userRange: Range<UInt64> = 0x1000..<0x10000

  mutating func preflight(file: UInt64, need: UInt64, port: UInt64) -> FileIoOutcome? {
    let rights: UInt64
    switch file {
    case 11: rights = 8
    case 12: rights = 4
    case 22: return .wrongType
    default: return .invalidHandle
    }
    guard rights & need == need else { return .accessDenied }
    return port == 22 ? nil : .invalidHandle
  }
  mutating func io(
    file: UInt64, offset: UInt64, buffers: UInt64, bufferCount: UInt32,
    write: Bool, port: UInt64, key: UInt64
  ) -> FileIoOutcome { .internalError }
  mutating func ioMemory(
    file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64,
    length: UInt64, write: Bool, port: UInt64, key: UInt64
  ) -> FileIoOutcome { .internalError }
  mutating func control(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> FileIoOutcome {
    controls.append((number, Array(words)))
    return controlOutcome
  }
  mutating func info(file: UInt64, into address: UInt64) -> FileIoOutcome { .internalError }
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool { false }
}

final class FileCloneTests: XCTestCase {
  private var calls = FileIoCalls(context: Files())
  override func setUp() { calls = FileIoCalls(context: Files()) }

  private func clone(_ words: [UInt64]) -> CallResult {
    words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.fileClone, words: $0) }
  }

  func testCloneIsSubmittedWithWriteOnTheFileAndReadOnTheSource() {
    XCTAssertEqual(clone([11, 12, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.controls.count, 1)
    XCTAssertEqual(calls.context.controls.first?.0, TarwinCall.fileClone)
    XCTAssertEqual(calls.context.controls.first?.1, [11, 12, 22, 33])
  }

  /// LibTessera.md §13: "Requires Write on file and Read on source."
  func testCloneIsRefusedWithoutTheRightOnEitherSide() {
    // Swapped: the destination is read-only and the source write-only.
    XCTAssertEqual(clone([12, 11, 22, 33]).code, 4)
    // Source lacks Read.
    calls = FileIoCalls(context: Files())
    XCTAssertEqual(clone([11, 11 + 100, 22, 33]).code, 2)
    XCTAssertEqual(clone([11, 22, 22, 33]).code, 3)
    XCTAssertEqual(clone([0, 12, 22, 33]).code, 2)
    XCTAssertEqual(clone([11, 12, 23, 33]).code, 2)
    XCTAssertTrue(calls.context.controls.isEmpty)
  }

  func testCloneOfAFileOntoItselfAndWrongArityAreMalformed() {
    XCTAssertEqual(clone([11, 11, 22, 33]).code, 1)
    XCTAssertEqual(clone([11, 12, 22]).code, 1)
    XCTAssertEqual(clone([11, 12, 22, 33, 0]).code, 1)
    XCTAssertTrue(calls.context.controls.isEmpty)
  }

  func testTheFileSystemsAnswerIsTheCallsStatus() {
    // Not one volume, or a file system that does not share blocks.
    calls.context.controlOutcome = .unsupported
    XCTAssertEqual(clone([11, 12, 22, 33]).code, 10)
    calls.context.controlOutcome = .noSpace
    XCTAssertEqual(clone([11, 12, 22, 33]).code, 31)
  }
}
