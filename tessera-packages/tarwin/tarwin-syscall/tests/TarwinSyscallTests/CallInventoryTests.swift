import TarwinABI
import TarwinSyscall
import XCTest

private struct HandleCloseOnlyProvider: CallProvider {
  func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.handleClose ? 1 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    CallResult()
  }
}

private struct GeneratedCatalogueProvider: CallProvider {
  func argumentCount(for number: UInt64) -> UInt32? {
    TarwinCall.isAssigned(number) ? 1 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    CallResult()
  }
}

/// The generated indexed catalogue is composition input, not a second call
/// table: every row must name exactly one number the generated predicate
/// accepts, in ascending order, with no runtime array.
final class CallInventoryTests: XCTestCase {
  func testGeneratedInventoryEnumeratesExactlyTheAssignedCalls() {
    var previous: UInt64 = 0
    for index in 0..<TarwinCallInventory.count {
      guard let number = TarwinCallInventory.number(at: index) else {
        XCTFail("missing catalogue row \(index)")
        return
      }
      XCTAssertTrue(TarwinCall.isAssigned(number))
      XCTAssertGreaterThan(number, previous)
      previous = number
    }
    // The rows are distinct, ascending and assigned. Equality of cardinality
    // with the generated predicate's whole domain is therefore exactly
    // completeness, not a duplicate or accidental partial catalogue.
    var assignedCount = 0
    for number in 1...TarwinCallInventory.maximumNumber where TarwinCall.isAssigned(number) {
      assignedCount += 1
    }
    XCTAssertEqual(assignedCount, TarwinCallInventory.count)
    XCTAssertEqual(
      TarwinCallInventory.number(at: TarwinCallInventory.count - 1),
      TarwinCallInventory.maximumNumber)
    XCTAssertEqual(
      TarwinCallInventory.uniquenessWords, Int(TarwinCallInventory.maximumNumber / 64) + 1)
    XCTAssertNil(TarwinCallInventory.number(at: TarwinCallInventory.count))
    XCTAssertNil(TarwinCallInventory.number(at: -1))
  }

  /// The generated enumeration plugs directly into composition validation.
  /// The complete catalogue covers every assigned public and private bank
  /// without materializing a mutable array or dropping the sparse high banks.
  func testGeneratedInventoryDrivesCompositionInventory() {
    var scratch = [UInt64](repeating: 0, count: TarwinCallInventory.uniquenessWords)
    var rows = 0
    let inventory = scratch.withUnsafeMutableBufferPointer { bits in
      CallProviderCompositionInventory.inspectGenerated(
        provider: HandleCloseOnlyProvider(), uniquenessWords: bits
      ) { _ in rows += 1 }
    }

    XCTAssertEqual(rows, TarwinCallInventory.count)
    XCTAssertEqual(inventory.expectedCount, UInt64(TarwinCallInventory.count))
    XCTAssertEqual(inventory.uniqueProviderCount, 1)
    XCTAssertEqual(
      inventory.missingProviderCount, UInt64(TarwinCallInventory.count - 1))
    XCTAssertEqual(inventory.unassignedExpectationCount, 0)
    XCTAssertEqual(inventory.repeatedExpectationCount, 0)
    XCTAssertEqual(inventory.duplicatedProviderCount, 0)
    XCTAssertEqual(inventory.firstMissingNumber, TarwinCall.authorizationRequest)
    XCTAssertFalse(inventory.exact)
  }

  /// A provider whose ownership covers the generated predicate is exact for
  /// the canonical generated-catalogue boot validation, with no rows needing
  /// a separate expectation array.
  func testGeneratedCatalogueValidationAcceptsCompleteOwnership() {
    var scratch = [UInt64](repeating: 0, count: TarwinCallInventory.uniquenessWords)
    let inventory = scratch.withUnsafeMutableBufferPointer { bits in
      CallProviderCompositionInventory.inspectGenerated(
        provider: GeneratedCatalogueProvider(), uniquenessWords: bits)
    }

    XCTAssertTrue(inventory.scratchSufficient)
    XCTAssertTrue(inventory.exact)
    XCTAssertEqual(inventory.expectedCount, UInt64(TarwinCallInventory.count))
    XCTAssertEqual(inventory.uniqueProviderCount, UInt64(TarwinCallInventory.count))
    XCTAssertEqual(inventory.missingProviderCount, 0)
    XCTAssertEqual(inventory.duplicatedProviderCount, 0)
    XCTAssertEqual(inventory.unassignedExpectationCount, 0)
    XCTAssertEqual(inventory.repeatedExpectationCount, 0)
  }
}
