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

  /// Ownership evidence distinguishes the three composition outcomes instead
  /// of collapsing every unusable number into the unsupported answer dispatch
  /// rightly returns to user code.
  func testRecursiveOwnershipEvidence() {
    let disjoint = CallProviderRouter(
      first: RegisterOnlyProvider(), second: TailCopyProvider())
    XCTAssertEqual(disjoint.ownership(of: TarwinCall.handleClose), .unique)
    XCTAssertEqual(disjoint.ownership(of: TarwinCall.handleCloseMany), .unique)
    XCTAssertEqual(disjoint.ownership(of: TarwinCall.eventCreate), .absent)

    let duplicated = CallProviderRouter(
      first: RegisterOnlyProvider(), second: RegisterOnlyProvider())
    XCTAssertEqual(duplicated.ownership(of: TarwinCall.handleClose), .duplicated)

    // A duplicate inside one branch remains evidence even when the outer
    // branch beside it implements nothing. Hiding it at dispatch is correct;
    // forgetting it at composition validation is not.
    let nested = CallProviderRouter(first: duplicated, second: TailCopyProvider())
    XCTAssertEqual(nested.ownership(of: TarwinCall.handleClose), .duplicated)
    XCTAssertEqual(nested.ownership(of: TarwinCall.handleCloseMany), .unique)
  }

  /// An exact complementary composition validates every expected number and
  /// emits rows in the caller's expectation order.
  func testCompositionInventoryAcceptsAnExactComposition() {
    let provider = CallProviderRouter(
      first: RegisterOnlyProvider(), second: TailCopyProvider())
    let expected: [UInt64] = [TarwinCall.handleCloseMany, TarwinCall.handleClose]
    var bits = [UInt64](repeating: 0, count: 1)
    var rows: [CallProviderExpectation] = []
    let inventory = expected.withUnsafeBufferPointer { numbers in
      bits.withUnsafeMutableBufferPointer { scratch in
        CallProviderCompositionInventory.inspect(
          expected: numbers, provider: provider, uniquenessWords: scratch
        ) { rows.append($0) }
      }
    }

    XCTAssertTrue(inventory.exact)
    XCTAssertEqual(inventory.expectedCount, 2)
    XCTAssertEqual(inventory.uniqueProviderCount, 2)
    XCTAssertEqual(
      rows,
      [
        CallProviderExpectation(number: TarwinCall.handleCloseMany, state: .unique),
        CallProviderExpectation(number: TarwinCall.handleClose, state: .unique),
      ])
  }

  /// Missing support, ambiguous ownership, foreign numbers and repeated
  /// expectations are separate fail-closed evidence rows with first-number
  /// summaries for boot diagnostics.
  func testCompositionInventoryClassifiesEveryDefect() {
    let duplicated = CallProviderRouter(
      first: RegisterOnlyProvider(), second: RegisterOnlyProvider())
    let provider = CallProviderRouter(first: duplicated, second: TailCopyProvider())
    let unassigned = TarwinCall.watchRead + 1
    let expected: [UInt64] = [
      TarwinCall.handleClose, TarwinCall.eventCreate, unassigned,
      TarwinCall.handleCloseMany, unassigned,
    ]
    var bits = [UInt64](repeating: 0, count: 3)
    var rows: [CallProviderExpectation] = []
    let inventory = expected.withUnsafeBufferPointer { numbers in
      bits.withUnsafeMutableBufferPointer { scratch in
        CallProviderCompositionInventory.inspect(
          expected: numbers, provider: provider, uniquenessWords: scratch
        ) { rows.append($0) }
      }
    }

    XCTAssertFalse(inventory.exact)
    XCTAssertEqual(inventory.expectedCount, 5)
    XCTAssertEqual(inventory.uniqueProviderCount, 1)
    XCTAssertEqual(inventory.duplicatedProviderCount, 1)
    XCTAssertEqual(inventory.missingProviderCount, 1)
    XCTAssertEqual(inventory.unassignedExpectationCount, 1)
    XCTAssertEqual(inventory.repeatedExpectationCount, 1)
    XCTAssertEqual(inventory.firstDuplicatedNumber, TarwinCall.handleClose)
    XCTAssertEqual(inventory.firstMissingNumber, TarwinCall.eventCreate)
    XCTAssertEqual(inventory.firstUnassignedNumber, unassigned)
    XCTAssertEqual(inventory.firstRepeatedNumber, unassigned)
    XCTAssertEqual(rows.map(\.state), [
      .duplicatedProvider, .missingProvider, .unassignedExpectation, .unique,
      .repeatedExpectation,
    ])
  }

  /// Scratch too small for the largest expectation is no partial validation:
  /// no rows are emitted and the summary is inexact.
  func testCompositionInventoryFailsClosedWhenUniquenessScratchIsTooSmall() {
    let expected: [UInt64] = [TarwinCall.debugUnbindException]
    var bits = [UInt64](repeating: 0, count: 1)
    var rows: [CallProviderExpectation] = []
    let inventory = expected.withUnsafeBufferPointer { numbers in
      bits.withUnsafeMutableBufferPointer { scratch in
        CallProviderCompositionInventory.inspect(
          expected: numbers, provider: RegisterOnlyProvider(), uniquenessWords: scratch
        ) { rows.append($0) }
      }
    }

    XCTAssertFalse(inventory.scratchSufficient)
    XCTAssertFalse(inventory.exact)
    XCTAssertEqual(inventory.expectedCount, 0)
    XCTAssertTrue(rows.isEmpty)
  }
}
