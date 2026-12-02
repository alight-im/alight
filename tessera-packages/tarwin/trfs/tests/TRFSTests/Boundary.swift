import XCTest

@testable import TRFS

final class BoundaryTests: XCTestCase {
  private let walkBytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  private lazy var walk = TrfsWalkStorage(bytes: walkBytes)!
  deinit { walkBytes.deallocate() }

  func testFollowsConfinedLinksButNotAboveTheCapability() {
    let lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry = {
      dir, name, targetOut in
      func link(_ id: UInt64, _ target: [UInt8]) -> Entry {
        for index in target.indices { targetOut[index] = target[index] }
        return .symlink(id, target.count)
      }
      if name.count != 1 { return .missing }
      if dir == 5 && name[0] == 97 { return .directory(6) }
      if dir == 5 && name[0] == 98 { return .file(9) }
      if dir == 6 && name[0] == 99 { return link(10, [46, 46, 47, 98]) }
      if dir == 5 && name[0] == 100 { return link(11, [46, 46, 47, 98]) }
      if dir == 5 && name[0] == 101 { return link(12, [101]) }
      return .missing
    }
    XCTAssertTrue(scopedLookup(5, [97, 47, 99], true, storage: walk, lookup: lookup) == Walk.found(9))
    let rawPath = [UInt8]("a/c".utf8)
    XCTAssertTrue(
      rawPath.withUnsafeBytes { bytes in
        scopedLookupBytes(5, relative: bytes, followLinks: true, storage: walk, lookup: lookup)
      } == Walk.found(9))
    XCTAssertTrue(scopedLookup(5, [97, 47, 99], false, storage: walk, lookup: lookup) == Walk.found(10))
    XCTAssertTrue(scopedLookup(5, [100, 47, 98], false, storage: walk, lookup: lookup) == Walk.notDirectory)
    XCTAssertTrue(scopedLookup(5, [100], false, storage: walk, lookup: lookup) == Walk.found(11))
    XCTAssertTrue(scopedLookup(5, [100], true, storage: walk, lookup: lookup) == Walk.escape)
    XCTAssertTrue(scopedLookup(5, [101], true, storage: walk, lookup: lookup) == Walk.loop)
    XCTAssertTrue(scopedLookup(5, [46, 46], true, storage: walk, lookup: lookup) == Walk.invalid)
    XCTAssertTrue(scopedLookup(5, [98, 47, 98], true, storage: walk, lookup: lookup) == Walk.notDirectory)
  }

  func testSymlinkExpansionPreservesAnOverlappingRemainder() {
    let linkName = [UInt8]("ln".utf8)
    let shortTarget = [UInt8]("a".utf8)
    let remainder = [UInt8]("abcdef".utf8)
    var seenRemainders: [[UInt8]] = []
    let lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry = {
      dir, name, targetOut in
      let bytes = Array(name)
      if dir == 5 && bytes == linkName {
        for index in shortTarget.indices { targetOut[index] = shortTarget[index] }
        return .symlink(20, shortTarget.count)
      }
      if dir == 5 && bytes == shortTarget { return .directory(6) }
      if dir == 6 {
        seenRemainders.append(bytes)
        return bytes == remainder ? .file(42) : .missing
      }
      return .missing
    }
    XCTAssertEqual(
      scopedLookup(5, [UInt8]("ln/abcdef".utf8), true, storage: walk, lookup: lookup),
      .found(42))
    XCTAssertEqual(seenRemainders, [remainder])
  }

  func testSymlinkExpansionPreservesARemainderCopiedBackward() {
    let linkName = [UInt8]("l".utf8)
    let longTarget = [UInt8]("abcdefghij".utf8)
    let remainder = [UInt8]("xyz".utf8)
    var seenRemainders: [[UInt8]] = []
    let lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry = {
      dir, name, targetOut in
      let bytes = Array(name)
      if dir == 5 && bytes == linkName {
        for index in longTarget.indices { targetOut[index] = longTarget[index] }
        return .symlink(21, longTarget.count)
      }
      if dir == 5 && bytes == longTarget { return .directory(6) }
      if dir == 6 {
        seenRemainders.append(bytes)
        return bytes == remainder ? .file(43) : .missing
      }
      return .missing
    }
    XCTAssertEqual(
      scopedLookup(5, [UInt8]("l/xyz".utf8), true, storage: walk, lookup: lookup),
      .found(43))
    XCTAssertEqual(seenRemainders, [remainder])
  }

  func testExactDeepestPublicPathFitsTheWalkStorage() {
    var path: [UInt8] = []
    for _ in 0..<2047 { path.append(contentsOf: [97, 47]) }
    path.append(97)
    let lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry = {
      dir, _, _ in
      if dir < 2052 { return .directory(dir + 1) }
      if dir == 2052 { return .file(9000) }
      return .missing
    }
    XCTAssertEqual(
      scopedLookup(5, path, true, storage: walk, lookup: lookup), .found(9000))
  }

  func testNeverSubmitsPlaintextOnEncryptionFailure() {
    let u = EncryptedUnit(block: 11, tweak: 99, keyObject: 1)
    var sent: Int = 0
    var cleared: UInt64 = 0
    let io: (UInt64, UInt64) -> Bool = { block, page in
      sent += 1
      return block == 11 && page == 3
    }
    let clear: (UInt64) -> Void = { page in cleared = page }
    XCTAssertTrue(!encryptedWriteback(u, 2, 3, { k, t, p, c in return false }, io, clear))
    XCTAssertTrue(sent == 0 && cleared == 3)
    XCTAssertTrue(
      encryptedWriteback(
        u, 2, 3, { k, t, p, c in return k == 1 && t == 99 && p == 2 && c == 3 }, io, clear))
    XCTAssertTrue(sent == 1)
    XCTAssertTrue(!encryptedPageIn(u, 2, 2, io, { k, t, c, p in return true }, clear))
    XCTAssertTrue(!encryptedPageIn(u, 2, 3, io, { k, t, c, p in return false }, clear))
    XCTAssertTrue(cleared == 2)
  }
}
