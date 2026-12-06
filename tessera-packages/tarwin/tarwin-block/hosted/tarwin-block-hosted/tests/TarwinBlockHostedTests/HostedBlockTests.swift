#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TarwinBlockWire
import XCTest

@testable import TarwinBlockHosted

final class HostedBlockTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4blk.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  func page(_ b: UInt8) -> UnsafeMutableRawBufferPointer {
    let p = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    p.initializeMemory(as: UInt8.self, repeating: b)
    return p
  }

  func testCreateIsSparseZeroAndExclusive() throws {
    let path = dir + "/d.img"
    let d = try HostedBlockDevice.create(path: path, blocks: 1 << 18)  // 1 GiB
    XCTAssertEqual(d.blocks, 1 << 18)
    var st = stat()
    stat(path, &st)
    XCTAssertEqual(st.st_size, 1 << 30)
    XCTAssertLessThan(Int(st.st_blocks) * 512, 1 << 20, "image must be sparse")
    let p = page(7)
    defer { p.deallocate() }
    XCTAssertTrue(d.read(1000, into: p))
    XCTAssertTrue(p.allSatisfy { $0 == 0 })
    XCTAssertThrowsError(try HostedBlockDevice.create(path: path, blocks: 8)) {
      XCTAssertEqual($0 as? HostedDiskError, .exists)
    }
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) {
      XCTAssertEqual($0 as? HostedDiskError, .locked)
    }
  }

  func testCreateFailsClosedWhenImageDirectoryCannotBeSynced() throws {
    let closed = dir + "/unsyncable"
    XCTAssertEqual(mkdir(closed, 0o300), 0)
    defer { chmod(closed, 0o700) }
    let path = closed + "/d.img"
    XCTAssertThrowsError(try HostedBlockDevice.create(path: path, blocks: 8)) {
      XCTAssertEqual($0 as? HostedDiskError, .io(EACCES))
    }
    XCTAssertEqual(access(path, F_OK), -1, "a failed create must not leave its image behind")
  }

  func testWriteFlushReopen() throws {
    let path = dir + "/d.img"
    do {
      let d = try HostedBlockDevice.create(path: path, blocks: 16)
      let p = page(0xA5)
      defer { p.deallocate() }
      XCTAssertTrue(d.write(15, from: .init(p)))
      XCTAssertFalse(d.write(16, from: .init(p)), "past end")
      XCTAssertFalse(d.write(3, from: .init(rebasing: p[0..<512])), "partial block")
      XCTAssertTrue(d.flush())
    }
    let d = try HostedBlockDevice.open(path: path)
    let p = page(0)
    defer { p.deallocate() }
    XCTAssertTrue(d.read(15, into: p))
    XCTAssertTrue(p.allSatisfy { $0 == 0xA5 })
    XCTAssertTrue(d.discard(15, count: 1))
    XCTAssertTrue(d.read(15, into: p))
    XCTAssertTrue(p.allSatisfy { $0 == 0 })
  }

  func testOpenRejectsBadGeometryAndSymlink() throws {
    let path = dir + "/odd.img"
    let fd = open(path, O_RDWR | O_CREAT, 0o600)
    ftruncate(fd, 4096 * 4 + 1)
    close(fd)
    XCTAssertThrowsError(try HostedBlockDevice.open(path: path)) {
      XCTAssertEqual($0 as? HostedDiskError, .badGeometry)
    }
    symlink(path, dir + "/link.img")
    XCTAssertThrowsError(try HostedBlockDevice.open(path: dir + "/link.img"))
    XCTAssertThrowsError(try HostedBlockDevice.open(path: dir + "/none.img")) {
      XCTAssertEqual($0 as? HostedDiskError, .notFound)
    }
  }

  func testReadOnlyRefusesWrites() throws {
    let path = dir + "/d.img"
    _ = try HostedBlockDevice.create(path: path, blocks: 8)
    let d = try HostedBlockDevice.open(path: path, readOnly: true)
    let p = page(1)
    defer { p.deallocate() }
    XCTAssertFalse(d.write(0, from: .init(p)))
    XCTAssertTrue(d.flush(), "a read-only image has no dirty write to commit")
    XCTAssertTrue(d.read(0, into: p))
    let flush = BlockRequest(
      id: 1, epoch: 1, lba: 0, blocks: 0, queue: 0, op: .flush,
      qos: .standard, payload: .init())!
    XCTAssertEqual(
      HostedBlockDriver(device: d).serve(
        flush, vectors: .init(start: nil, count: 0), map: { _, _, _ in nil }
      ).status, .ok)
  }

  func testDisksDirectory() throws {
    let d = try HostedBlockDevice.disksDirectory(home: dir)
    XCTAssertEqual(d, dir + "/Library/Application Support/Tessera/Disks")
    var st = stat()
    XCTAssertEqual(stat(d, &st), 0)
  }

  func testDriverServesProtocol() throws {
    let dev = try HostedBlockDevice.create(path: dir + "/d.img", blocks: 64)
    let drv = HostedBlockDriver(device: dev)
    let mem = UnsafeMutableRawBufferPointer.allocate(byteCount: 3 * 4096, alignment: 16)
    defer { mem.deallocate() }
    for i in 0..<mem.count { mem[i] = UInt8(truncatingIfNeeded: i / 4096 + 1) }
    let vecs = [BlockDmaVector(address: 0x10000, bytes: 4096),
                BlockDmaVector(address: 0x20000, bytes: 8192)]
    var mapped: [(UInt64, Bool)] = []
    let map: HostedBlockDriver.Map = { a, n, w in
      mapped.append((a, w))
      let off = a == 0x10000 ? 0 : 4096
      return UnsafeMutableRawBufferPointer(rebasing: mem[off..<(off + Int(n))])
    }
    let pay = BlockPayload(list: 0x8000, vectors: 2)
    let w = BlockRequest(id: 1, epoch: 1, lba: 10, blocks: 3, queue: 0, op: .fua,
      qos: .standard, payload: pay)!
    XCTAssertEqual(vecs.withUnsafeBufferPointer { drv.serve(w, vectors: $0, map: map) }.status, .ok)
    XCTAssertTrue(mapped.contains { $0.0 == 0x8000 && !$0.1 }, "the vector list is a read grant")
    XCTAssertFalse(mapped.contains { $0.0 != 0x8000 && $0.1 }, "device reads memory on write")
    mem.initializeMemory(as: UInt8.self, repeating: 0)
    mapped = []
    let r = BlockRequest(id: 2, epoch: 1, lba: 10, blocks: 3, queue: 0, op: .read,
      qos: .standard, payload: pay)!
    XCTAssertEqual(vecs.withUnsafeBufferPointer { drv.serve(r, vectors: $0, map: map) }.status, .ok)
    XCTAssertTrue(mapped.contains { $0.0 == 0x8000 && !$0.1 }, "the vector list remains device-read")
    XCTAssertFalse(mapped.contains { $0.0 != 0x8000 && !$0.1 }, "device writes memory on read")
    XCTAssertEqual([mem[0], mem[4096], mem[8192]], [1, 2, 3])
    let big = BlockRequest(id: 3, epoch: 1, lba: 62, blocks: 3, queue: 0, op: .read,
      qos: .standard, payload: pay)!
    XCTAssertEqual(
      vecs.withUnsafeBufferPointer { drv.serve(big, vectors: $0, map: map) }.status, .unsupported)
    let refused: HostedBlockDriver.Map = { _, _, _ in nil }
    XCTAssertEqual(
      vecs.withUnsafeBufferPointer { drv.serve(r, vectors: $0, map: refused) }.status, .unsupported)
    let f = BlockRequest(id: 4, epoch: 1, lba: 0, blocks: 0, queue: 0, op: .flush,
      qos: .standard, payload: .init())!
    XCTAssertEqual(drv.serve(f, vectors: .init(start: nil, count: 0), map: map).status, .ok)
  }

  func testDriverPreservesByteOrderAcrossVectorsSplitInsideBlocks() throws {
    let dev = try HostedBlockDevice.create(path: dir + "/split.img", blocks: 64)
    let drv = HostedBlockDriver(device: dev)
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 4096, alignment: 16)
    let expected = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 4096, alignment: 16)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 16, alignment: 16)
    defer {
      backing.deallocate()
      expected.deallocate()
      list.deallocate()
    }
    for i in 0..<backing.count {
      backing[i] = UInt8(truncatingIfNeeded: i &* 33 &+ i / 17)
      expected[i] = backing[i]
    }
    let base = UInt64(UInt(bitPattern: backing.baseAddress!))
    let sizes: [UInt32] = [1500, 3000, 500, 3192]
    var vectors: [BlockDmaVector] = []
    var offset: UInt64 = 0
    for size in sizes {
      vectors.append(BlockDmaVector(address: base + offset, bytes: size))
      offset += UInt64(size)
    }
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress {
        return bytes == UInt64(list.count) ? list : nil
      }
      var position: UInt64 = 0
      for vector in vectors {
        if address == vector.address, bytes == UInt64(vector.bytes) {
          return UnsafeMutableRawBufferPointer(
            start: backing.baseAddress! + Int(position), count: Int(bytes))
        }
        position += UInt64(vector.bytes)
      }
      return nil
    }
    let payload = BlockPayload(list: listAddress, vectors: UInt32(vectors.count))
    let write = BlockRequest(
      id: 1, epoch: 1, lba: 20, blocks: 2, queue: 0, op: .write,
      qos: .standard, payload: payload)!
    XCTAssertEqual(
      vectors.withUnsafeBufferPointer { drv.serve(write, vectors: $0, map: map) }.status, .ok)
    let direct = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 4096, alignment: 16)
    defer { direct.deallocate() }
    XCTAssertTrue(dev.read(20, into: direct))
    XCTAssertEqual(Array(direct), Array(expected), "the image itself holds vector-order bytes")
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    let read = BlockRequest(
      id: 2, epoch: 1, lba: 20, blocks: 2, queue: 0, op: .read,
      qos: .standard, payload: payload)!
    XCTAssertEqual(
      vectors.withUnsafeBufferPointer { drv.serve(read, vectors: $0, map: map) }.status, .ok)
    XCTAssertEqual(Array(backing), Array(expected))
  }

  func testDriverRefusesOverlappingVectors() throws {
    let dev = try HostedBlockDevice.create(path: dir + "/overlap.img", blocks: 64)
    let drv = HostedBlockDriver(device: dev)
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 4096, alignment: 16)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 16, alignment: 16)
    defer {
      backing.deallocate()
      list.deallocate()
    }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    let base = UInt64(UInt(bitPattern: backing.baseAddress!))
    let vectors = [
      BlockDmaVector(address: base, bytes: 4096),
      BlockDmaVector(address: base + 2048, bytes: 4096),
    ]
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress { return bytes == UInt64(list.count) ? list : nil }
      guard address >= base, bytes <= UInt64(backing.count),
        address - base <= UInt64(backing.count) - bytes
      else { return nil }
      return UnsafeMutableRawBufferPointer(
        start: backing.baseAddress! + Int(address - base), count: Int(bytes))
    }
    let write = BlockRequest(
      id: 1, epoch: 1, lba: 20, blocks: 2, queue: 0, op: .write, qos: .standard,
      payload: BlockPayload(list: listAddress, vectors: UInt32(vectors.count)))!
    XCTAssertEqual(
      vectors.withUnsafeBufferPointer { drv.serve(write, vectors: $0, map: map) }.status,
      .unsupported)
  }
  func testDriverWriteZeroesAndDiscard() throws {
    let dev = try HostedBlockDevice.create(path: dir + "/zd.img", blocks: 32)
    let drv = HostedBlockDriver(device: dev)
    let p = page(0x5A)
    defer { p.deallocate() }
    for block in 4..<8 { XCTAssertTrue(dev.write(UInt64(block), from: .init(p))) }
    let noVectors = UnsafeBufferPointer<BlockDmaVector>(start: nil, count: 0)
    let refused: HostedBlockDriver.Map = { _, _, _ in nil }
    let zero = BlockRequest(
      id: 1, epoch: 1, lba: 4, blocks: 2, queue: 0, op: .zero,
      qos: .standard, payload: .init())!
    XCTAssertEqual(drv.serve(zero, vectors: noVectors, map: refused).status, .ok)
    let check = page(0xFF)
    defer { check.deallocate() }
    XCTAssertTrue(dev.read(4, into: check))
    XCTAssertTrue(check.allSatisfy { $0 == 0 }, "write-zeroes reads back as zeros")
    XCTAssertTrue(dev.read(6, into: check))
    XCTAssertTrue(check.allSatisfy { $0 == 0x5A }, "zeroing stops at its own range")
    let discard = BlockRequest(
      id: 2, epoch: 1, lba: 6, blocks: 2, queue: 0, op: .discard,
      qos: .standard, payload: .init())!
    XCTAssertEqual(drv.serve(discard, vectors: noVectors, map: refused).status, .ok)
    XCTAssertTrue(dev.read(7, into: check))
    XCTAssertTrue(check.allSatisfy { $0 == 0 }, "discarded blocks read back as zeros")
    let pastEnd = BlockRequest(
      id: 3, epoch: 1, lba: 30, blocks: 3, queue: 0, op: .zero,
      qos: .standard, payload: .init())!
    XCTAssertEqual(
      drv.serve(pastEnd, vectors: noVectors, map: refused).status, .unsupported)
  }

  func testReadOnlyMediaRefusesZeroAndDiscard() throws {
    let path = dir + "/ro.img"
    _ = try HostedBlockDevice.create(path: path, blocks: 16)
    let dev = try HostedBlockDevice.open(path: path, readOnly: true)
    let drv = HostedBlockDriver(device: dev)
    XCTAssertFalse(drv.limits.discard)
    XCTAssertFalse(drv.limits.zero)
    let noVectors = UnsafeBufferPointer<BlockDmaVector>(start: nil, count: 0)
    let refused: HostedBlockDriver.Map = { _, _, _ in nil }
    let zero = BlockRequest(
      id: 1, epoch: 1, lba: 0, blocks: 1, queue: 0, op: .zero,
      qos: .standard, payload: .init())!
    XCTAssertEqual(drv.serve(zero, vectors: noVectors, map: refused).status, .unsupported)
    let discard = BlockRequest(
      id: 2, epoch: 1, lba: 0, blocks: 1, queue: 0, op: .discard,
      qos: .standard, payload: .init())!
    XCTAssertEqual(drv.serve(discard, vectors: noVectors, map: refused).status, .unsupported)
    let write = BlockRequest(
      id: 3, epoch: 1, lba: 0, blocks: 1, queue: 0, op: .write,
      qos: .standard, payload: BlockPayload(list: 0x1000, vectors: 1))!
    XCTAssertEqual(drv.serve(write, vectors: noVectors, map: refused).status, .unsupported)
  }

  func testDriverRegistrationAndHealthExposeHostedEvidenceWithoutInventingMediaFacts() throws {
    let dev = try HostedBlockDevice.create(path: dir + "/control.img", blocks: 32)
    let drv = HostedBlockDriver(device: dev)
    let registration = drv.registration(queueCount: 2, queueDepth: 8)!
    let health = drv.health(generation: 3)!
    XCTAssertTrue(
      registration.limits.physicalBlockBytes == UInt32(HostedBlockDevice.blockBytes)
        && registration.limits.optimalTransferBlocks == min(128, dev.blocks)
        && registration.limits.writeCache == .writeBack
        && registration.limits.inlineEncryption == .none
        && health.wearMilliPercent == .max && health.temperatureMilliKelvin == 0
        && health.mediaErrors == .max && health.selfTest == .unknown)
  }
}

func removeTree(_ path: String) {
  if let d = opendir(path) {
    while let e = readdir(d) {
      let name = withUnsafeBytes(of: e.pointee.d_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
      if name == "." || name == ".." { continue }
      removeTree(path + "/" + name)
    }
    closedir(d)
    rmdir(path)
  } else {
    unlink(path)
  }
}
