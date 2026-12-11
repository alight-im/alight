import XCTest

@testable import TRFS

final class ServerRingTests: XCTestCase {
  func testRecordsAreScopedAndReleaseSharesBeforeCompleting() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 2)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var c = FsChannel(volume: 10, epoch: 2, slots: slots)!
    let root = VolumeNode(volume: 10, node: 0xfe)
    let none = VolumeNode(volume: 0, node: 0)
    let outside = VolumeNode(volume: 9, node: 0xfe)
    let valid: (UInt64) -> FsShare? = { id in
      return id == 11
        ? FsShare(volume: 10, id: id, backing: 88, offset: 0, length: 256, writable: true) : nil
    }
    var sent: Int = 0
    let post: (FsRecord) -> Bool = { r in
      let wire = fsRequestBytes(r)
      var fixed = [UInt8](repeating: 0, count: 64)
      XCTAssertTrue(fixed.withUnsafeMutableBufferPointer { fsEncodeRequest(r, into: $0) })
      XCTAssertEqual(fixed, wire)
      sent += 1
      return wire.count == 64 && wire[0] == 1 && wire[2] == 4 && wire[8] == 1 && wire[16] == 0xfe
        && wire[48] == 11 && wire[60] == 0 && wire[61] == 1
    }
    XCTAssertTrue(!c.begin(.rename, root, outside, 0, 0, 0, 0, 0, valid, post))
    XCTAssertTrue(!c.begin(.read, outside, none, 0, 0, 0, 11, 256, valid, post))
    XCTAssertTrue(!c.begin(.write, root, none, 0, 11, 256, 0, 0, valid, post))
    XCTAssertTrue(c.begin(.read, root, none, 0, 0, 0, 11, 256, valid, post))
    XCTAssertTrue(!c.begin(.read, root, none, 0, 0, 0, 11, 256, valid, post))
    XCTAssertTrue(sent == 1)
    let yes: (FsRecord) -> Bool = { r in return r.output == 11 }
    XCTAssertTrue(!c.finish(1, 1, 20, yes))
    XCTAssertTrue(!c.finish(2, 1, 257, yes))
    XCTAssertTrue(!c.finish(2, 1, 256, { r in return false }))
    XCTAssertTrue(c.live == 1)
    XCTAssertTrue(c.finish(2, 1, 256, yes))
    XCTAssertTrue(!c.finish(2, 1, 0, yes))
  }

  func testOperationShareShapesAreEnforcedBeforePublication() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 1)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var c = FsChannel(volume: 10, epoch: 2, slots: slots)!
    let root = VolumeNode(volume: 10, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    let inputShare = FsShare(volume: 10, id: 7, backing: 88, offset: 0, length: 64, writable: false)
    let outputShare = FsShare(volume: 10, id: 8, backing: 99, offset: 0, length: 64, writable: true)
    let allocationShare = FsShare(volume: 10, id: 9, backing: 77, offset: 0, length: 12, writable: false)
    let shares: (UInt64) -> FsShare? = {
      $0 == 7 ? inputShare : $0 == 8 ? outputShare : $0 == 9 ? allocationShare : nil
    }
    var publications = 0
    let post: (FsRecord) -> Bool = { _ in
      publications += 1
      return true
    }
    XCTAssertFalse(c.begin(.flush, root, none, 0, 0, 0, 8, 64, shares, post))
    XCTAssertFalse(c.begin(.read, root, none, 0, 7, 64, 8, 64, shares, post))
    XCTAssertFalse(c.begin(.write, root, none, 0, 7, 64, 8, 64, shares, post))
    XCTAssertFalse(c.begin(.lookup, root, none, 0, 0, 0, 8, 64, shares, post))
    XCTAssertFalse(c.begin(.rename, root, root, 0, 7, 64, 0, 0, shares, post))
    XCTAssertFalse(c.begin(.allocate, root, none, 0, 7, 64, 0, 0, shares, post))
    XCTAssertEqual(publications, 0)
    XCTAssertEqual(c.live, 0)
    XCTAssertTrue(c.begin(.allocate, root, none, 0, 9, 12, 0, 0, shares, post))
    XCTAssertEqual(publications, 1)
    XCTAssertTrue(c.finish(2, 1, 0, { _ in true }))
    XCTAssertTrue(c.begin(.read, root, none, 0, 0, 0, 8, 64, shares, post))
    XCTAssertEqual(publications, 2)
    XCTAssertTrue(c.finish(2, 2, 3, { _ in true }))
  }

  func testWriteCompletionCountIsBoundedByInputShare() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 1)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var c = FsChannel(volume: 10, epoch: 2, slots: slots)!
    let root = VolumeNode(volume: 10, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    let input: (UInt64) -> FsShare? = { id in
      id == 7 ? FsShare(volume: 10, id: id, backing: 88, offset: 0, length: 64, writable: false) : nil
    }
    XCTAssertTrue(c.begin(.write, root, none, 0, 7, 64, 0, 0, input, { _ in true }))
    XCTAssertFalse(c.finish(2, 1, 65, { _ in true }), "write count is not bounded by absent output")
    XCTAssertEqual(c.live, 1, "a protocol-invalid count must not consume or revoke the request")
    XCTAssertTrue(c.finish(2, 1, 17, { r in r.input == 7 && r.output == 0 }))
    XCTAssertEqual(c.live, 0)
  }

  func testDeadServerCannotSubmitWhileRevocationIsPending() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 1)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var c = FsChannel(volume: 10, epoch: 2, slots: slots)!
    let root = VolumeNode(volume: 10, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    let valid: (UInt64) -> FsShare? = { _ in nil }
    let post: (FsRecord) -> Bool = { r in return true }
    var failed: UInt64 = 0
    let fail: (UInt64) -> Void = { id in failed = id }
    XCTAssertTrue(c.begin(.sync, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertTrue(!c.disconnect({ r in return false }, fail))
    XCTAssertTrue(failed == 0 && c.live == 1)
    XCTAssertTrue(!c.begin(.sync, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertTrue(c.disconnect({ r in return true }, fail))
    XCTAssertTrue(failed == 1 && c.live == 0)
  }

  func testCompletionCompactsFixedSlotsAndReusesThemWithoutGrowth() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 2)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var c = FsChannel(volume: 10, epoch: 1, slots: slots)!
    let root = VolumeNode(volume: 10, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    let valid: (UInt64) -> FsShare? = { _ in nil }
    let post: (FsRecord) -> Bool = { _ in true }
    let yes: (FsRecord) -> Bool = { _ in true }
    XCTAssertTrue(c.begin(.sync, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertTrue(c.begin(.flush, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertFalse(c.begin(.sync, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertEqual(c.live, 2)

    // Finish the older first slot. Compaction moves the newer live record
    // rather than leaving a hole or growing replacement storage.
    XCTAssertTrue(c.finish(1, 1, 0, yes))
    XCTAssertEqual(c.live, 1)
    XCTAssertTrue(c.finish(1, 2, 0, yes))
    XCTAssertEqual(c.live, 0)
    XCTAssertTrue(c.begin(.sync, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertTrue(c.begin(.flush, root, none, 0, 0, 0, 0, 0, valid, post))
    XCTAssertTrue(c.finish(1, 4, 0, yes))
    XCTAssertTrue(c.finish(1, 3, 0, yes))
  }

  func testGrantAliasesStayExcludedAcrossFailedRevocation() {
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 3)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var c = FsChannel(volume: 10, epoch: 1, slots: slots)!
    let root = VolumeNode(volume: 10, node: 1)
    let none = VolumeNode(volume: 0, node: 0)
    func grant(_ id: UInt64) -> FsShare? {
      let offsets: [UInt64] = [0, 32, 63, 64, .max, 0]
      return FsShare(
        volume: id == 6 ? 11 : 10, id: id, backing: 34, offset: offsets[Int(id - 1)], length: 64,
        writable: id != 2)
    }
    func read(_ id: UInt64) -> Bool {
      c.begin(.read, root, none, 0, 0, 0, id, 64, grant, { _ in true })
    }
    XCTAssertFalse(
      c.begin(
        .lookup, root, none, 0, 2, 64, 3, 64, grant,
        { _ in
          XCTFail()
          return true
        }))
    XCTAssertTrue(read(1))
    XCTAssertFalse(read(3))
    XCTAssertTrue(read(4))
    XCTAssertFalse(c.finish(1, 1, 0, { _ in false }))
    XCTAssertFalse(read(3))
    XCTAssertTrue(c.finish(1, 1, 0, { _ in true }))
    XCTAssertFalse(read(3))
    XCTAssertTrue(c.finish(1, 2, 0, { _ in true }))
    XCTAssertTrue(read(3))
    XCTAssertFalse(read(5))
    XCTAssertFalse(read(6))
  }
}
