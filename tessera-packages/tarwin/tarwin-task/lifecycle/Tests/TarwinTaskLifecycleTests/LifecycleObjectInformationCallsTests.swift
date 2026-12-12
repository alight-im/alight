import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ObjectInformationBoundaryContext {
  struct Request: Equatable {
    var object: UInt64
    var topic: UInt32
    var version: UInt32
    var address: UInt64
    var bytesAvailable: UInt64
  }

  let userRange: Range<UInt64> = 0x1000..<0x1_0000_0000
  var requests: [Request] = []
  var lookup: ObjectLookup<ObjectInfoOutcome> = .value(.written(48))
}

extension ObjectInformationBoundaryContext: ObjectPropertyContext {
  func readBytes(from: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool { false }
  func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool { false }

  func checkObject(named: UInt64, need: UInt64) -> ObjectLookup<Void> {
    .invalidHandle
  }

  func withObject<R>(
    named: UInt64, need: UInt64, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    .invalidHandle
  }

  func objectInfo(
    named: UInt64, topic: UInt32, version: UInt32,
    address: UInt64, bytesAvailable: UInt64
  ) -> ObjectLookup<ObjectInfoOutcome> {
    requests.append(Request(
      object: named,
      topic: topic,
      version: version,
      address: address,
      bytesAvailable: bytesAvailable))
    return lookup
  }
}

final class LifecycleObjectInformationCallsTests: XCTestCase {
  private func makeCalls() -> (
    LifecycleObjectInformationCalls<ObjectInformationBoundaryContext>,
    ObjectInformationBoundaryContext
  ) {
    let context = ObjectInformationBoundaryContext()
    return (LifecycleObjectInformationCalls(context: context), context)
  }

  private func invoke(
    _ calls: inout LifecycleObjectInformationCalls<ObjectInformationBoundaryContext>,
    _ number: UInt64 = TarwinCall.objectInfo,
    _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { buffer in
      calls.invoke(number: number, words: buffer)
    }
  }

  func testObjectInfoScalarBoundaryIsExactFiveWords() {
    let (calls, _) = makeCalls()
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.objectInfo), 5)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.objectSetName))
  }

  func testValidScalarInputForwardsPreservedFieldsAfterCanonicalAssessment() {
    var (calls, context) = makeCalls()
    let result = invoke(&calls, [0, 6, UInt64(UInt32.max), 0x2001, 0])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 48)
    XCTAssertEqual(context.requests, [
      .init(object: 0, topic: 6, version: UInt32.max, address: 0x2001, bytesAvailable: 0)
    ])
  }

  func testMalformedScalarInputIsRefusedBeforeObjectAuthority() {
    var (calls, context) = makeCalls()
    let malformed: [[UInt64]] = [
      [],
      [1, 8, 1, 0x2000],
      [1, 8, 1, 0x2000, 48, 99],
      [1, UInt64(1) << 32, 1, 0x2000, 48],
      [1, 8, UInt64(1) << 32, 0x2000, 48],
      [1, 8, 1, 0x0fff, 1],
      [1, 8, 1, 0x1_0000_0000, 1],
      [1, 8, 1, 0x1_0000_0000 - 8, 9],
    ]
    for words in malformed {
      let result = invoke(&calls, words)
      XCTAssertEqual(result.status, syscallStatus(1, 1), "malformed input \(words)")
    }
    XCTAssertTrue(context.requests.isEmpty)
  }

  func testZeroCapacityNoAccessGeometryReachesObjectAuthority() {
    var (calls, context) = makeCalls()
    context.lookup = .value(.bufferTooSmall(96))
    let result = invoke(&calls, [17, 8, 1, UInt64.max, 0])
    XCTAssertEqual(result.status, syscallStatus(7, 1))
    XCTAssertEqual(result.detail, 96)
    XCTAssertEqual(context.requests, [
      .init(object: 17, topic: 8, version: 1, address: UInt64.max, bytesAvailable: 0)
    ])
  }

  func testContextOutcomesKeepTheirPublicMapping() {
    var (calls, context) = makeCalls()
    let cases: [(ObjectLookup<ObjectInfoOutcome>, UInt64, UInt64, UInt64)] = [
      (.value(.written(48)), 0, 48, 0),
      (.value(.bufferTooSmall(96)), syscallStatus(7, 1), 0, 96),
      (.value(.unsupported), syscallStatus(10, 1), 0, 0),
      (.value(.fault), syscallStatus(1, 1), 0, 0),
      (.invalidHandle, syscallStatus(2, 1), 0, 0),
      (.wrongType, syscallStatus(3, 1), 0, 0),
      (.accessDenied, syscallStatus(4, 1), 0, 0),
    ]
    for (lookup, status, first, detail) in cases {
      context.lookup = lookup
      context.requests.removeAll()
      let result = invoke(&calls, [17, 8, 1, 0x2000, 96])
      XCTAssertEqual(result.status, status)
      XCTAssertEqual(result.first, first)
      XCTAssertEqual(result.detail, detail)
      XCTAssertEqual(context.requests.count, 1)
    }
  }

  func testForeignObjectInfoNumberIsUnsupportedBeforeScalarAssessment() {
    var (calls, context) = makeCalls()
    let result = invoke(&calls, TarwinCall.objectSetName, [])
    XCTAssertEqual(result.status, syscallStatus(10, 1))
    XCTAssertTrue(context.requests.isEmpty)
  }
}
