import TarwinABI
import TarwinIPCLarge
import TarwinSyscall
import XCTest

private final class SerializationWitness: LargeMessageSerialization {
  var depth = 0
  var entries = 0
  var refuses = false

  func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R? {
    guard !refuses else { return nil }
    entries += 1
    depth += 1
    let result = body()
    depth -= 1
    return result
  }
}

private struct ProbeProvider: CallProvider {
  let witness: SerializationWitness
  var invocations = 0
  var sawSerialized = false

  func argumentCount(for number: UInt64) -> UInt32? { number == 7 ? 0 : nil }
  func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { true }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invocations += 1
    sawSerialized = witness.depth == 1
    return CallResult(first: 11, second: 22)
  }
}

final class SerializationAndPlanTests: XCTestCase {
  func testProviderRunsInsideMemorySerialization() {
    let witness = SerializationWitness()
    var provider = SerializedLargeMessageProvider(
      provider: ProbeProvider(witness: witness), serialization: witness)
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let result = provider.invoke(number: 7, words: empty)
    XCTAssertEqual(result.first, 11)
    XCTAssertEqual(result.second, 22)
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)
    XCTAssertTrue(provider.provider.sawSerialized)
  }

  func testSerializationRefusalDoesNotInvokeProvider() {
    let witness = SerializationWitness()
    witness.refuses = true
    var provider = SerializedLargeMessageProvider(
      provider: ProbeProvider(witness: witness), serialization: witness)
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let result = provider.invoke(number: 7, words: empty)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(provider.provider.invocations, 0)
  }

  func testPayloadPathChoosesChannelCopySnapshotAndMemoryObject() {
    XCTAssertEqual(
      largeMessagePayloadPath(address: 4096, byteCount: 16 * 1024 - 1, pageSize: 4096),
      .channelCopy)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 8192, byteCount: 16 * 1024, pageSize: 4096),
      .channelCopyOnWrite)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 8193, byteCount: 16 * 1024, pageSize: 4096),
      .channelCopy)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 4096, byteCount: 65_536, pageSize: 4096),
      .channelCopyOnWrite)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 4096, byteCount: 65_537, pageSize: 4096),
      .memoryObject)
  }

  func testMemoryObjectPageCountRoundsOnlyTheFinalPageUp() {
    XCTAssertEqual(largeMessageMemoryObjectPages(byteCount: 65_537, pageSize: 4096), 17)
    XCTAssertEqual(largeMessageMemoryObjectPages(byteCount: 65_536, pageSize: 4096), 16)
    XCTAssertNil(largeMessageMemoryObjectPages(byteCount: 1, pageSize: 0))
    XCTAssertEqual(
      largeMessageMemoryObjectPages(byteCount: UInt64.max, pageSize: 4096),
      Int((UInt64.max / 4096) + 1))
  }

  func testPayloadPlanningCostDoesNotGrowWithSize() {
    var checksum: UInt64 = 0
    for index in 0..<4096 {
      let size = UInt64(index) &+ (1 << 30)
      if largeMessagePayloadPath(address: 4096, byteCount: size, pageSize: 4096) == .memoryObject {
        checksum &+= 1
      }
    }
    XCTAssertEqual(checksum, 4096)
  }
}
