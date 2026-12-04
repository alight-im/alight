import TarwinFsWire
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

  private func serverEventBytes(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16 = 0, name: [UInt8] = []
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 24 + name.count + 8)
    let produced = bytes.withUnsafeMutableBufferPointer { output in
      name.withUnsafeBufferPointer { name in
        FsWatchEvent.encode(
          into: output, mask: mask, node: node, object: object, cookie: cookie, name: name)
      }
    }
    guard let produced else {
      XCTFail("valid event did not encode")
      return []
    }
    return Array(bytes[..<produced])
  }

  func testServerWatchEventCodecRoundTripsAStreamAndOverflow() {
    let first = serverEventBytes(
      mask: FsWatchEventMask.created, object: 8, node: 42, name: Array("new".utf8))
    let second = serverEventBytes(
      mask: FsWatchEventMask.renamed | FsWatchEventMask.deleted, object: 8, node: 43,
      cookie: 19, name: Array("old".utf8))
    var overflow = [UInt8](repeating: 0, count: 24)
    let overflowCount = overflow.withUnsafeMutableBufferPointer {
      FsWatchEvent.encodeOverflow(into: $0)
    }
    XCTAssertEqual(overflowCount, 24)
    let stream = first + second + overflow

    struct Fact {
      var mask: UInt16
      var object: UInt64
      var node: UInt64
      var cookie: UInt16
      var name: [UInt8]
      var overflow: Bool
    }
    var facts: [Fact] = []
    let walked = stream.withUnsafeBufferPointer { bytes in
      fsForEachWatchEvent(in: bytes) { event in
        facts.append(
          Fact(
            mask: event.mask, object: event.object, node: event.node, cookie: event.cookie,
            name: Array(event.name), overflow: event.overflow))
        return true
      }
    }
    XCTAssertEqual(walked, true)
    XCTAssertEqual(facts.count, 3)
    XCTAssertEqual(facts[0].mask, FsWatchEventMask.created)
    XCTAssertEqual(facts[0].object, 8)
    XCTAssertEqual(facts[0].node, 42)
    XCTAssertEqual(facts[0].name, Array("new".utf8))
    XCTAssertFalse(facts[0].overflow)
    XCTAssertEqual(facts[1].mask, FsWatchEventMask.renamed | FsWatchEventMask.deleted)
    XCTAssertEqual(facts[1].cookie, 19)
    XCTAssertEqual(facts[2].mask, 0)
    XCTAssertTrue(facts[2].overflow)
  }

  func testServerWatchEventCodecRejectsMalformedRecords() {
    let valid = serverEventBytes(
      mask: FsWatchEventMask.created, object: 8, node: 42, name: Array("new".utf8))
    func decode(_ bytes: [UInt8]) -> FsWatchEvent? {
      bytes.withUnsafeBufferPointer { FsWatchEvent(bytes: $0) }
    }
    XCTAssertNotNil(decode(valid))
    XCTAssertNil(decode(Array(valid.dropLast())), "a truncated record is not a shorter event")

    var reserved = valid
    reserved[2] = 0x20
    XCTAssertNil(decode(reserved), "undefined mask bits are malformed")
    var padding = valid
    padding[24 + 3] = 1
    XCTAssertNil(decode(padding), "padding is part of the wire contract")
    var zeroNode = valid
    for index in 8..<16 { zeroNode[index] = 0 }
    XCTAssertNil(decode(zeroNode))
    var zeroObject = valid
    for index in 16..<24 { zeroObject[index] = 0 }
    XCTAssertNil(decode(zeroObject))
    var renamed = serverEventBytes(
      mask: FsWatchEventMask.renamed, object: 8, node: 42, cookie: 3)
    XCTAssertNotNil(decode(renamed))
    renamed[6] = 0
    renamed[7] = 0
    XCTAssertNil(decode(renamed), "a rename needs its pairing cookie")
    var created = valid
    created[6] = 1
    XCTAssertNil(decode(created), "no other event carries a cookie")

    for bad in [[UInt8(0)], [UInt8(ascii: "/")], [UInt8(ascii: ".")], [UInt8(ascii: "."), UInt8(ascii: ".")]] {
      var bytes = serverEventBytes(mask: FsWatchEventMask.created, object: 8, node: 42, name: [65])
      bytes[4] = UInt8(bad.count)
      bytes[5] = 0
      for index in 0..<bad.count { bytes[24 + index] = bad[index] }
      XCTAssertNil(decode(bytes), "a server event name is one component")
    }

    // The count field is sixteen bits wide for alignment, but the format's
    // name-count domain is the same 0...255 as every other name record.
    var long = [UInt8](repeating: 0, count: 280)
    long[0] = 24
    long[1] = 1
    long[2] = UInt8(FsWatchEventMask.created)
    long[4] = 0
    long[5] = 1
    long[8] = 42
    long[16] = 8
    for index in 24..<280 { long[index] = 65 }
    XCTAssertNil(decode(long))

    var overflow = [UInt8](repeating: 0, count: 24)
    _ = overflow.withUnsafeMutableBufferPointer { FsWatchEvent.encodeOverflow(into: $0) }
    XCTAssertNotNil(decode(overflow))
    overflow[8] = 1
    XCTAssertNil(decode(overflow), "the overflow record has no event facts")

    let trailing = valid + [0]
    let walked = trailing.withUnsafeBufferPointer { bytes in
      fsForEachWatchEvent(in: bytes) { _ in true }
    }
    XCTAssertNil(walked, "a partial record is stream damage, not a shorter stream")
  }
}
