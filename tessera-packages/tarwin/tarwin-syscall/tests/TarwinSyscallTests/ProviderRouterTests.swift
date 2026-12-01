import TarwinABI
import TarwinSyscall
import XCTest

private struct RegisterOnlyProvider: CallProvider {
  var invoked = 0

  func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.handleClose ? 1 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return CallResult(first: words[0])
  }
}

private struct TailCopyProvider: CallProvider {
  var copiedFrom: UInt64 = 0
  var invoked = 0

  func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.handleCloseMany ? 7 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false
  }

  mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard number == TarwinCall.handleCloseMany, destination.count == 2 else { return false }
    copiedFrom = address
    destination[0] = 101
    destination[1] = 102
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked += 1
    return CallResult(first: words[5], second: words[6])
  }
}

final class ProviderRouterTests: XCTestCase {
  func testRouterSelectsOwningProviderAndItsTailCopyHook() {
    var router = CallProviderRouter(
      first: RegisterOnlyProvider(), second: TailCopyProvider())
    var scratch = [UInt64](repeating: 0, count: 7)
    let registers = CallRegisters(1, 2, 3, 4, 5, 0x2000)

    let outcome = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x1002,
        userRange: 0x1000..<0x3000, number: TarwinCall.handleCloseMany,
        registers: registers, scratch: buffer, provider: &router)
    }

    guard case .returned(let result) = outcome else {
      XCTFail("tail call did not return normally")
      return
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 101)
    XCTAssertEqual(result.second, 102)
    XCTAssertEqual(router.second.copiedFrom, 0x2000)
    XCTAssertEqual(router.second.invoked, 1)
    XCTAssertEqual(router.first.invoked, 0)
  }

  func testRouterDispatchesRegisterOnlyCallToFirstProvider() {
    var router = CallProviderRouter(
      first: RegisterOnlyProvider(), second: TailCopyProvider())
    var scratch = [UInt64](repeating: 0, count: 1)

    let outcome = scratch.withUnsafeMutableBufferPointer { buffer in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x1002,
        userRange: 0x1000..<0x3000, number: TarwinCall.handleClose,
        registers: CallRegisters(77), scratch: buffer, provider: &router)
    }

    guard case .returned(let result) = outcome else {
      XCTFail("register-only call did not return normally")
      return
    }
    XCTAssertEqual(result.first, 77)
    XCTAssertEqual(router.first.invoked, 1)
    XCTAssertEqual(router.second.invoked, 0)
  }

  func testDuplicateOwnershipIsHiddenInsteadOfRoutedArbitrarily() {
    var router = CallProviderRouter(
      first: RegisterOnlyProvider(), second: RegisterOnlyProvider())

    XCTAssertNil(router.argumentCount(for: TarwinCall.handleClose))
    let result = router.invoke(
      number: TarwinCall.handleClose,
      words: UnsafeBufferPointer(start: nil, count: 0))
    XCTAssertEqual(result.code, 10)
    XCTAssertEqual(result.subsystem, 1)
    XCTAssertEqual(router.first.invoked, 0)
    XCTAssertEqual(router.second.invoked, 0)
  }
}
