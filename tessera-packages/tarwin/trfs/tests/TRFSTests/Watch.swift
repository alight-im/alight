import XCTest

@testable import TRFS

final class WatchTests: XCTestCase {
  private func storage(_ bytes: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  }

  func testEventsUseCanonicalPackedWireFormatAndDrainInOrder() {
    let backing = storage(256)
    defer { backing.deallocate() }
    var queue = TrfsWatchQueue(storage: backing.bindMemory(to: UInt8.self))
    let abc: [UInt8] = [97, 98, 99]
    XCTAssertTrue(abc.withUnsafeBufferPointer {
      queue.post(mask: TrfsWatchMask.created, node: 42, cookie: 0, name: $0)
    })
    let xy: [UInt8] = [120, 121]
    XCTAssertTrue(xy.withUnsafeBufferPointer {
      queue.post(mask: TrfsWatchMask.renamed | TrfsWatchMask.deleted, node: 43, cookie: 17, name: $0)
    })
    XCTAssertTrue(queue.readable)
    XCTAssertEqual(queue.queuedBytes, 48)

    let out = storage(64)
    defer { out.deallocate() }
    XCTAssertEqual(queue.read(into: out), .bytes(48))
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 0, as: UInt16.self), 24)
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 2, as: UInt16.self), UInt16(TrfsWatchMask.created))
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 4, as: UInt16.self), 3)
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 6, as: UInt16.self), 0)
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 8, as: UInt64.self), 42)
    XCTAssertEqual(Array(UnsafeBufferPointer(start: out.baseAddress!.advanced(by: 16).assumingMemoryBound(to: UInt8.self), count: 3)), abc)
    for i in 19..<24 { XCTAssertEqual(out[i], 0) }

    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 24, as: UInt16.self), 24)
    XCTAssertEqual(
      out.loadUnaligned(fromByteOffset: 26, as: UInt16.self),
      UInt16(TrfsWatchMask.renamed | TrfsWatchMask.deleted))
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 30, as: UInt16.self), 17)
    XCTAssertEqual(out.loadUnaligned(fromByteOffset: 32, as: UInt64.self), 43)
    XCTAssertFalse(queue.readable)
    XCTAssertEqual(queue.read(into: out), .empty)
  }

  func testShortReadLeavesWholeEventsAndNeverSplitsARecord() {
    let backing = storage(64)
    defer { backing.deallocate() }
    var queue = TrfsWatchQueue(storage: backing.bindMemory(to: UInt8.self))
    let name: [UInt8] = [65, 66, 67]
    XCTAssertTrue(name.withUnsafeBufferPointer {
      queue.post(mask: TrfsWatchMask.modified, node: 7, cookie: 0, name: $0)
    })
    let small = storage(16)
    defer { small.deallocate() }
    XCTAssertEqual(queue.read(into: small), .empty)
    XCTAssertTrue(queue.readable)
    XCTAssertEqual(queue.queuedBytes, 24)
    let exact = storage(24)
    defer { exact.deallocate() }
    XCTAssertEqual(queue.read(into: exact), .bytes(24))
    XCTAssertFalse(queue.readable)
  }

  func testCapacityDropRaisesOneOverrunAndThenAllowsNewEvents() {
    let backing = storage(32)
    defer { backing.deallocate() }
    var queue = TrfsWatchQueue(storage: backing.bindMemory(to: UInt8.self))
    let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    XCTAssertTrue(queue.post(mask: TrfsWatchMask.created, node: 1, cookie: 0, name: empty))
    XCTAssertTrue(queue.post(mask: TrfsWatchMask.deleted, node: 2, cookie: 0, name: empty))
    XCTAssertFalse(queue.post(mask: TrfsWatchMask.modified, node: 3, cookie: 0, name: empty))
    XCTAssertTrue(queue.overrun)
    XCTAssertTrue(queue.readable)

    let out = storage(64)
    defer { out.deallocate() }
    XCTAssertEqual(queue.read(into: out), .overrun)
    XCTAssertFalse(queue.overrun)
    XCTAssertEqual(queue.read(into: out), .empty)
    XCTAssertTrue(queue.post(mask: TrfsWatchMask.modified, node: 3, cookie: 0, name: empty))
    XCTAssertEqual(queue.read(into: out), .bytes(16))
  }

  func testMalformedEventFactsAreRejectedWithoutArmingOverrun() {
    let backing = storage(64)
    defer { backing.deallocate() }
    var queue = TrfsWatchQueue(storage: backing.bindMemory(to: UInt8.self))
    let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    XCTAssertFalse(queue.post(mask: 0, node: 1, cookie: 0, name: empty))
    XCTAssertFalse(queue.post(mask: TrfsWatchMask.recursive, node: 1, cookie: 0, name: empty))
    XCTAssertFalse(queue.post(mask: TrfsWatchMask.created, node: 0, cookie: 0, name: empty))
    XCTAssertFalse(queue.post(mask: TrfsWatchMask.renamed, node: 1, cookie: 0, name: empty))
    XCTAssertFalse(queue.post(mask: TrfsWatchMask.created, node: 1, cookie: 9, name: empty))
    XCTAssertFalse(queue.overrun)
    XCTAssertEqual(queue.queuedBytes, 0)
  }

  func testNamespaceMintsWatchOnlyWithNodeKindRightsAndRecursiveTraverse() throws {
    final class Disk: TrfsMedia {
      let blocks: UInt64 = 64
      var data = Array(repeating: [UInt8](repeating: 0, count: 4096), count: 64)
      func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
        guard block < blocks, dst.count == 4096 else { return false }
        data[Int(block)].withUnsafeBytes { dst.copyMemory(from: $0) }
        return true
      }
      func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
        guard block < blocks, src.count == 4096 else { return false }
        data[Int(block)] = Array(src)
        return true
      }
      func flush() -> Bool { true }
    }
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    var volume = TrfsVolume(media: Disk(), scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())
    let namespace = TrfsNamespace(volume: 0x5150, mount: 9)!
    let full = try namespace.root(in: volume, rights: TrfsRights.namespaceMask).get()
    let file = try namespace.create(
      in: &volume, directory: full, name: Array("file".utf8), kind: .file,
      rights: TrfsRights.namespaceMask
    ).get()

    let backing = storage(256)
    defer { backing.deallocate() }
    let bytes = backing.bindMemory(to: UInt8.self)
    if case .failure(let error) = namespace.watch(
      in: volume,
      node: TrfsNodeCapability(
        volume: full.volume, mount: full.mount, object: full.object,
        rights: full.rights & ~TrfsRights.enumerate),
      mask: TrfsWatchMask.created, storage: bytes)
    {
      XCTAssertEqual(error, .accessDenied)
    } else {
      XCTFail("directory watch without Enumerate succeeded")
    }
    if case .failure(let error) = namespace.watch(
      in: volume,
      node: TrfsNodeCapability(
        volume: full.volume, mount: full.mount, object: full.object,
        rights: full.rights & ~TrfsRights.traverse),
      mask: TrfsWatchMask.created | TrfsWatchMask.recursive, storage: bytes)
    {
      XCTAssertEqual(error, .accessDenied)
    } else {
      XCTFail("recursive watch without Traverse succeeded")
    }
    if case .failure(let error) = namespace.watch(
      in: volume, node: file, mask: TrfsWatchMask.modified | TrfsWatchMask.recursive,
      storage: bytes)
    {
      XCTAssertEqual(error, .invalidArgument)
    } else {
      XCTFail("recursive file watch succeeded")
    }

    switch namespace.watch(
      in: volume, node: file, mask: TrfsWatchMask.modified, storage: bytes)
    {
    case .success(var watch):
      XCTAssertEqual(watch.volume, full.volume)
      XCTAssertEqual(watch.mount, full.mount)
      XCTAssertEqual(watch.object, file.object)
      XCTAssertEqual(watch.mask, TrfsWatchMask.modified)
      XCTAssertFalse(watch.readable)
      let empty = UnsafeBufferPointer<UInt8>(start: nil, count: 0)
      XCTAssertTrue(watch.post(event: TrfsWatchMask.created, node: file.object, cookie: 0, name: empty))
      XCTAssertFalse(watch.readable)
      XCTAssertTrue(watch.post(event: TrfsWatchMask.modified, node: file.object, cookie: 0, name: empty))
      XCTAssertTrue(watch.readable)
      XCTAssertEqual(watch.read(into: backing), .bytes(16))
    case .failure(let error):
      XCTFail("watch failed: \(error)")
    }
  }

  func testEventsLostOutsideTheQueueAreReportedOnceBeforeQueuedEvents() {
    let backing = storage(256)
    defer { backing.deallocate() }
    var watch = TrfsWatch(
      volume: 1, mount: 1, object: 9, mask: TrfsWatchMask.created,
      storage: backing.bindMemory(to: UInt8.self))!
    XCTAssertFalse(watch.readable)
    let name: [UInt8] = [97]
    XCTAssertTrue(name.withUnsafeBufferPointer {
      watch.post(event: TrfsWatchMask.created, node: 4, cookie: 0, name: $0)
    })
    watch.overflow()
    XCTAssertTrue(watch.readable)
    XCTAssertTrue(watch.overrun)
    let out = storage(64)
    defer { out.deallocate() }
    XCTAssertEqual(watch.read(into: out), .overrun)
    XCTAssertFalse(watch.overrun)
    // The report stands for everything before it; later events flow again.
    XCTAssertEqual(watch.read(into: out), .empty)
    XCTAssertFalse(watch.readable)
    XCTAssertTrue(name.withUnsafeBufferPointer {
      watch.post(event: TrfsWatchMask.created, node: 5, cookie: 0, name: $0)
    })
    guard case .bytes = watch.read(into: out) else { return XCTFail("later event lost") }
  }
}
