import XCTest
@testable import TarwinLoaderMemory
import TarwinLoader
import TarwinSecurity

// The per-train image cache of Tarwin.md section 7.2's last paragraph: one
// instance for every image and train pair, shared by every process that
// loads the pair, evicted only when its last hold is given back with nothing
// of it left. These tests hold the cache itself, not a process load: the
// identity, separation, saturation and ownership behavior of `acquire` and
// `release` exactly.

/// One signed image with one AArch64 code page, as the attachment ownership
/// tests build it: the cache keys on the build identifier the signature
/// structure carries, so one fixture is one image and every distinct train
/// is a distinct cache entry for it.
private func cacheImageSegment() throws -> NativeExecutableSegment {
  var file = [UInt8](repeating: 0, count: 0x9000)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.aarch64), 18, 2)
  put(1, 20, 4)
  put(0x4000, 24, 8)
  put(64, 32, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(2, 56, 2)
  func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: UInt64,
    _ address: UInt64, _ bytes: UInt64)
  {
    let at = 64 + index * 56
    put(type, at, 4)
    put(flags, at + 4, 4)
    put(offset, at + 8, 8)
    put(address, at + 16, 8)
    put(bytes, at + 32, 8)
    put(bytes, at + 40, 8)
    put(type == 1 ? 0x4000 : 1, at + 48, 8)
  }
  program(0, 1, 5, 0x4000, 0x4000, 0x100)
  let noteStart = 0x8000
  var notePosition = noteStart
  func note(_ type: UInt64, _ desc: [UInt8], _ patch: ((Int) -> Void)? = nil) {
    let at = notePosition
    put(8, at, 4)
    put(UInt64(desc.count), at + 4, 4)
    put(type, at + 8, 4)
    file[at + 12..<at + 20] = Array("Tessera\0".utf8)[...]
    file[at + 20..<at + 20 + desc.count] = desc[...]
    patch?(at + 20)
    notePosition += 20 + ((desc.count + 3) & ~3)
  }
  var buildIDAt = 0
  note(1, [UInt8](repeating: 0, count: 32)) { buildIDAt = $0 }
  let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
  var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
  signature[0] = 0x54; signature[1] = 0x53; signature[2] = 0x47; signature[3] = 0x31
  for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
  signature[8..<8 + chain.count] = chain[...]
  note(2, signature)
  note(3, Array("[]".utf8))
  note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
  func field(_ name: String) -> [UInt8] { [UInt8(name.utf8.count), 0] + Array(name.utf8) }
  let features =
    "crc lse lse2 rdm rcpc rcpc2 jscvt fcma dotprod frintts flagm flagm2 sb ssbs bti pauth fp16"
    .split(separator: " ").map(String.init).sorted()
  note(5, field("aarch64.base") + [UInt8(features.count), 0] + features.flatMap(field) + [1, 1])
  note(7, [0, 0])
  program(1, 4, 4, UInt64(noteStart), 0, UInt64(notePosition - noteStart))
  for i in 0x100..<0x180 { file[0x4000 + i] = UInt8(truncatingIfNeeded: i) }

  let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
  let root = try file.withUnsafeBytes { bytes in
    let image = try XCTUnwrap(inspectELF(
      bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
      finalized: false, requiresEntry: true))
    var stack = [BlakeCv](repeating: zero, count: 54)
    return try stack.withUnsafeMutableBufferPointer {
      try XCTUnwrap(nativeSigningID(bytes, image: image, scratch: $0))
    }
  }
  let words = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
  for word in 0..<8 {
    for byte in 0..<4 {
      file[buildIDAt + word * 4 + byte] = UInt8(truncatingIfNeeded: words[word] >> (byte * 8))
    }
  }
  return try file.withUnsafeBytes { fileBytes in
    let image = try XCTUnwrap(
      inspectELF(
        fileBytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
    var nodes = [BlakeCv](
      repeating: zero, count: try XCTUnwrap(NativePageIndex.capacity(fileBytes: file.count)))
    let index = try nodes.withUnsafeMutableBufferPointer {
      try XCTUnwrap(NativePageIndex(file: fileBytes, image: image, storage: $0))
    }
    return try XCTUnwrap(
      NativeExecutableSegment(file: fileBytes, image: image, programHeader: 64, index: index))
  }
}

/// Pinned cache storage of `slots` instance slots and `attachments`
/// attachments, in memory the test owns for the cache's whole lifetime.
private final class CacheStorage {
  let nodes: UnsafeMutableBufferPointer<ImageSharingCacheNode>
  let codes: UnsafeMutableBufferPointer<ImageCodeState>
  let datas: UnsafeMutableBufferPointer<ImageDataState>
  let records: UnsafeMutableBufferPointer<ImageInstanceRecord>
  let attachments: UnsafeMutableBufferPointer<ImageAttachment>

  init(slots: Int, attachments: Int) {
    nodes = .allocate(capacity: slots)
    nodes.initialize(repeating: ImageSharingCacheNode())
    codes = .allocate(capacity: slots)
    codes.initialize(repeating: ImageCodeState())
    datas = .allocate(capacity: slots)
    datas.initialize(repeating: ImageDataState())
    records = .allocate(capacity: slots)
    records.initialize(repeating: ImageInstanceRecord())
    self.attachments = .allocate(capacity: attachments)
    self.attachments.initialize(repeating: ImageAttachment())
  }

  deinit {
    attachments.deallocate()
    records.deallocate()
    datas.deallocate()
    codes.deallocate()
    nodes.deallocate()
  }

  func cache() throws -> ImageInstanceCache {
    guard
      let made = ImageInstanceCache(
        nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments)
    else { throw CancellationError() }
    return made
  }
}

private func cacheTrain(_ year: UInt8, _ month: UInt8) throws -> LoaderTrainVersion {
  try XCTUnwrap(LoaderTrainVersion(year: year, month: month, week: 1))
}

final class ImageInstanceCacheTests: XCTestCase {
  private func acquire(
    _ cache: inout ImageInstanceCache, _ segment: NativeExecutableSegment,
    year: UInt8, month: UInt8
  ) throws -> ImageInstanceHold {
    guard case .held(let hold) = cache.acquire(
      segment, runningTrain: try cacheTrain(year, month))
    else {
      XCTFail("the cache refused an instance it has storage for")
      throw CancellationError()
    }
    return hold
  }

  // Section 7.2's last paragraph: two loads of one image under the running
  // train are one instance — one slot, one backing identity — and the cache
  // holds exactly one entry for them however many holds there are.
  func testTwoLoadsOfOneImageUnderOneTrainShareOneInstance() throws {
    let segment = try cacheImageSegment()
    let storage = CacheStorage(slots: 2, attachments: 4)
    var cache = try storage.cache()
    let first = try acquire(&cache, segment, year: 26, month: 11)
    let second = try acquire(&cache, segment, year: 26, month: 11)
    XCTAssertEqual(first.slot, second.slot)
    XCTAssertEqual(first.instance, second.instance)
    XCTAssertEqual(cache.count, 1)
    XCTAssertEqual(cache.release(first), .released)
    XCTAssertEqual(cache.count, 1)
    XCTAssertEqual(cache.release(second), .evicted)
    XCTAssertEqual(cache.count, 0)
    XCTAssertTrue(cache.validate())
  }

  // The same image under another train is another instance: trains never
  // share pages, so the cache keys on the train as much as on the image.
  func testTheSameImageUnderAnotherTrainIsAnotherInstance() throws {
    let segment = try cacheImageSegment()
    let storage = CacheStorage(slots: 2, attachments: 4)
    var cache = try storage.cache()
    let first = try acquire(&cache, segment, year: 26, month: 11)
    let second = try acquire(&cache, segment, year: 27, month: 1)
    XCTAssertNotEqual(first.slot, second.slot)
    XCTAssertEqual(cache.count, 2)
    XCTAssertEqual(cache.release(first), .evicted)
    XCTAssertEqual(cache.release(second), .evicted)
    XCTAssertEqual(cache.count, 0)
    XCTAssertTrue(cache.validate())
  }

  // Eviction is exact: the first release of two holds is never an eviction,
  // and a slot the cache evicted is free for a later instance of any train.
  func testAnEvictedSlotIsReusableByAnotherInstance() throws {
    let segment = try cacheImageSegment()
    let storage = CacheStorage(slots: 1, attachments: 4)
    var cache = try storage.cache()
    let first = try acquire(&cache, segment, year: 26, month: 11)
    XCTAssertEqual(cache.release(first), .evicted)
    let second = try acquire(&cache, segment, year: 27, month: 3)
    XCTAssertEqual(second.slot, first.slot)
    XCTAssertNotEqual(second.instance, first.instance)
    XCTAssertEqual(cache.release(second), .evicted)
    XCTAssertTrue(cache.validate())
  }

  // A hold is exactly once: giving back the same hold twice touches nothing
  // the second time, and giving back a hold of an evicted instance touches
  // the newer instance of its recycled attachment never.
  func testAStaleOrRepeatedReleaseIsRefused() throws {
    let segment = try cacheImageSegment()
    let storage = CacheStorage(slots: 1, attachments: 2)
    var cache = try storage.cache()
    let first = try acquire(&cache, segment, year: 26, month: 11)
    XCTAssertEqual(cache.release(first), .evicted)
    XCTAssertEqual(cache.release(first), .refused)
    let second = try acquire(&cache, segment, year: 27, month: 1)
    XCTAssertEqual(cache.release(first), .refused)
    XCTAssertEqual(cache.count, 1)
    XCTAssertEqual(cache.holds, 1)
    XCTAssertEqual(cache.release(second), .evicted)
    XCTAssertTrue(cache.validate())
  }

  // Saturation is reported, never corruption: instance slots and attachment
  // slots are independent bounds, and a refused acquire leaves the cache
  // exactly as it was.
  func testInstanceAndAttachmentSaturationAreReportedExactly() throws {
    let segment = try cacheImageSegment()
    let storage = CacheStorage(slots: 1, attachments: 2)
    var cache = try storage.cache()
    let first = try acquire(&cache, segment, year: 26, month: 11)
    let second = try acquire(&cache, segment, year: 26, month: 11)
    // Both attachments are held: a third load even of this same cached
    // instance still needs an attachment of its own.
    guard case .noAttachment = cache.acquire(segment, runningTrain: try cacheTrain(26, 11))
    else {
      XCTFail("a load without a free attachment was not refused")
      return
    }
    XCTAssertEqual(cache.count, 1)
    XCTAssertEqual(cache.holds, 2)
    XCTAssertEqual(cache.release(first), .released)
    XCTAssertEqual(cache.release(second), .evicted)
    // With attachments free again the one instance slot is the bound: a
    // different train cannot enter while its instance is held.
    let held = try acquire(&cache, segment, year: 26, month: 11)
    guard case .noInstance = cache.acquire(segment, runningTrain: try cacheTrain(27, 1)) else {
      XCTFail("a second instance without a free slot was not refused")
      return
    }
    XCTAssertEqual(cache.count, 1)
    XCTAssertEqual(cache.holds, 1)
    XCTAssertEqual(cache.release(held), .evicted)
    XCTAssertTrue(cache.validate())
  }

  // Acquire and release are logarithmic in the instances cached and exact in
  // their ownership: cycling one instance in and out of a populated cache
  // never costs more in later rounds, and the cache after every round is
  // byte-for-byte the cache before it — every attachment back on the free
  // list, every instance but the population evicted.
  func testAcquireReleaseCostDoesNotGrowWithCachePopulation() throws {
    let segment = try cacheImageSegment()
    let population = 128
    let storage = CacheStorage(slots: population + 1, attachments: population + 2)
    var cache = try storage.cache()
    // One instance per (year, month) pair of the population: month varies
    // fastest inside the train word's low bytes.
    var populationHolds: [ImageInstanceHold] = []
    for index in 0..<population {
      populationHolds.append(try acquire(
        &cache, segment, year: UInt8(1 + index / 12), month: UInt8(1 + index % 12)))
    }
    XCTAssertEqual(cache.count, population)
    // The cycling instance's train is outside the population's range.
    let cyclingTrain = try cacheTrain(99, 12)
    func cycle() -> Bool {
      guard case .held(let hold) = cache.acquire(segment, runningTrain: cyclingTrain) else {
        XCTFail("a cycling acquire did not hold its instance")
        return false
      }
      guard cache.count == population + 1, cache.release(hold) == .evicted,
        cache.count == population
      else {
        XCTFail("a cycling acquire/release did not keep the population exact")
        return false
      }
      return true
    }
    func round(_ repetitions: Int) -> Duration {
      ContinuousClock().measure {
        for _ in 0..<repetitions {
          guard cycle() else { return }
        }
      }
    }
    let early = round(20)
    for _ in 0..<8 { _ = round(20) }
    let late = round(20)
    XCTAssertTrue(cache.validate())
    XCTAssertLessThan(late, early * 4 + .milliseconds(50))
    for hold in populationHolds {
      XCTAssertEqual(cache.release(hold), .evicted)
    }
    XCTAssertEqual(cache.count, 0)
    XCTAssertEqual(cache.holds, 0)
    XCTAssertTrue(cache.validate())
  }

  // The cache's pinned backing storage is one ownership contract whether it
  // is independently allocated or carved out of one pinned block. Overlap of
  // any two typed extents is refused before the cache writes either one.
  func testOverlappingPinnedCacheStorageIsRefused() {
    func align(_ value: Int, _ alignment: Int) -> Int {
      (value + alignment - 1) & ~(alignment - 1)
    }
    func buffer<T>(
      _ type: T.Type, in raw: UnsafeMutableRawBufferPointer, at offset: Int, count: Int
    ) -> UnsafeMutableBufferPointer<T> {
      UnsafeMutableBufferPointer(
        start: (raw.baseAddress! + offset).assumingMemoryBound(to: T.self), count: count)
    }

    let nodeBytes = MemoryLayout<ImageSharingCacheNode>.stride
    let codeBytes = MemoryLayout<ImageCodeState>.stride
    var end = max(nodeBytes, codeBytes)
    let dataAt = align(end, MemoryLayout<ImageDataState>.alignment)
    end = dataAt + MemoryLayout<ImageDataState>.stride
    let recordAt = align(end, MemoryLayout<ImageInstanceRecord>.alignment)
    end = recordAt + MemoryLayout<ImageInstanceRecord>.stride
    let attachmentAt = align(end, MemoryLayout<ImageAttachment>.alignment)
    end = attachmentAt + MemoryLayout<ImageAttachment>.stride

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: end, alignment: 64)
    defer { raw.deallocate() }
    // Nodes and code deliberately start at the same byte; the remaining
    // extents are disjoint, so only that overlap can be the refusal.
    let nodes = buffer(ImageSharingCacheNode.self, in: raw, at: 0, count: 1)
    let codes = buffer(ImageCodeState.self, in: raw, at: 0, count: 1)
    let datas = buffer(ImageDataState.self, in: raw, at: dataAt, count: 1)
    let records = buffer(ImageInstanceRecord.self, in: raw, at: recordAt, count: 1)
    let attachments = buffer(ImageAttachment.self, in: raw, at: attachmentAt, count: 1)

    XCTAssertFalse(imageCachePinnedMemoryOwnership(
      nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments))
    if let invalidCache = ImageInstanceCache(
      nodes: nodes, codes: codes, datas: datas, records: records, attachments: attachments)
    {
      XCTFail("overlapping pinned cache storage made a cache")
      _ = invalidCache.validate()
    }
  }

}
