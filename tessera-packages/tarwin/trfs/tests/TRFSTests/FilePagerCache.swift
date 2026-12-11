import TarwinMM
import XCTest

@testable import TRFS

/// A store that remembers which page each frame was loaded with, what was
/// written back, and how many frames are out.
private final class TrackingStore: TrfsPageStore {
  var loaded: [UInt64: (object: UInt64, offset: UInt64)] = [:]
  var stored: [(object: UInt64, offset: UInt64)] = []
  var nextFrame: UInt64 = 0x10_0000
  var loads = 0
  var writebackWorks = true
  func mayFault(object: UInt64, write: Bool) -> Bool { true }
  func acquireFrame(bytes: UInt64) -> UInt64? {
    nextFrame += 0x4000
    return nextFrame
  }
  func load(object: UInt64, offset: UInt64, valid: UInt64, into frame: UInt64) -> Bool {
    loads += 1
    loaded[frame] = (object, offset)
    return true
  }
  func clear(frame: UInt64, from: UInt64, to: UInt64) {}
  func store(object: UInt64, offset: UInt64, valid: UInt64, from frame: UInt64) -> Bool {
    guard writebackWorks, let page = loaded[frame], page.object == object, page.offset == offset
    else { return false }
    stored.append((object, offset))
    return true
  }
  func releaseFrame(_ frame: UInt64, bytes: UInt64) { loaded.removeValue(forKey: frame) }
}

private struct Generator {
  var state: UInt64
  mutating func next(_ bound: Int) -> Int {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((state >> 33) % UInt64(bound))
  }
}

private func withPager<R>(
  pages: Int, leases: Int, store: TrackingStore,
  _ body: (inout TrfsFilePager<TrackingStore>) -> R
) -> R {
  let pageSlab = UnsafeMutableBufferPointer<CachedFilePage>.allocate(capacity: pages)
  let leaseSlab = UnsafeMutableBufferPointer<FileLeaseRecord>.allocate(capacity: leases)
  pageSlab.initialize(repeating: CachedFilePage())
  leaseSlab.initialize(repeating: FileLeaseRecord())
  defer {
    pageSlab.deallocate()
    leaseSlab.deallocate()
  }
  var state = TrfsPagerState(store: store, pages: pageSlab, leases: leaseSlab)
  return withUnsafeMutablePointer(to: &state) { pointer in
    var pager = TrfsFilePager(state: pointer)
    return body(&pager)
  }
}

final class FilePagerCacheTests: XCTestCase {
  private struct Key: Hashable {
    var object: UInt64, offset: UInt64
  }
  private struct Held {
    var readers: [UInt64] = []
    var writer: UInt64? = nil
    var dirty = false
    var cached = false
  }

  /// Random faults, upgrades, releases and flushes over more pages than the
  /// cache holds, against what a cache must do: a lease names a frame loaded
  /// with its page, a writer is alone, a refusal has a reason, a flush
  /// writes exactly the dirty pages of its object, and nothing dirty is
  /// evicted.
  func testRandomOperationsAgreeWithTheCacheRules() {
    let store = TrackingStore()
    let slots = 24, leaseSlots = 40
    withPager(pages: slots, leases: leaseSlots, store: store) { pager in
      var random = Generator(state: 0x5eed)
      var model: [Key: Held] = [:]
      var outstanding = 0
      var served = 0
      for _ in 0..<60_000 {
        let key = Key(object: UInt64(1 + random.next(5)), offset: UInt64(random.next(12)) * 4096)
        var held = model[key] ?? Held()
        switch random.next(10) {
        case 0..<4:
          let write = random.next(4) == 0
          let lease = pager.pinFilePage(
            key.object, offset: key.offset, validBytes: 4096, pageSize: 4096, write: write)
          let excluded = held.writer != nil || (write && !held.readers.isEmpty)
          if lease.token == 0 {
            // Every page slot is held or dirty, the leases are out, or the
            // page has a writer.
            let reusable = model.values.contains {
              $0.cached && $0.readers.isEmpty && $0.writer == nil && !$0.dirty
            }
            let room = model.values.filter { $0.cached }.count < slots
            XCTAssertTrue(
              excluded || outstanding == leaseSlots || (!held.cached && !reusable && !room))
          } else {
            XCTAssertFalse(excluded)
            XCTAssertLessThan(outstanding, leaseSlots)
            let page = store.loaded[lease.physical]
            XCTAssertEqual(page?.object, key.object)
            XCTAssertEqual(page?.offset, key.offset)
            if !held.cached {
              // A new page may have taken the slot of a clean unused one.
              for (other, state) in model where state.cached && store.loaded.values.contains(where: {
                $0.object == other.object && $0.offset == other.offset
              }) == false {
                XCTAssertTrue(state.readers.isEmpty && state.writer == nil && !state.dirty)
                model[other]!.cached = false
              }
            }
            held.cached = true
            if write { held.writer = lease.token } else { held.readers.append(lease.token) }
            outstanding += 1
            served += 1
          }
        case 4..<8:
          if let writer = held.writer {
            let dirty = random.next(2) == 0
            pager.unpinFilePage(writer, dirty: dirty)
            held.writer = nil
            held.dirty = held.dirty || dirty
            outstanding -= 1
          } else if let reader = held.readers.popLast() {
            pager.unpinFilePage(reader, dirty: true)
            // A released token is dead: releasing it again changes nothing.
            pager.unpinFilePage(reader, dirty: true)
            outstanding -= 1
          }
        case 8:
          if let reader = held.readers.first, held.writer == nil {
            let upgraded = pager.upgradeFilePage(reader)
            if held.readers.count == 1 {
              XCTAssertEqual(upgraded.token, reader)
              held.readers = []
              held.writer = reader
            } else {
              XCTAssertEqual(upgraded.token, 0)
            }
          }
        default:
          model[key] = held
          let before = store.stored.count
          let flushed = pager.flush(object: key.object)
          let mine = model.filter { $0.key.object == key.object }
          let written = Set(store.stored[before...].map { Key(object: $0.object, offset: $0.offset) })
          XCTAssertEqual(store.stored.count - before, written.count)
          XCTAssertEqual(flushed, !mine.values.contains { $0.writer != nil })
          for (page, state) in mine where written.contains(page) {
            XCTAssertTrue(state.dirty && state.writer == nil)
            model[page]!.dirty = false
          }
          if flushed {
            XCTAssertFalse(model.contains { $0.key.object == key.object && $0.value.dirty })
          }
          XCTAssertTrue(written.allSatisfy { $0.object == key.object })
          held = model[key] ?? Held()
        }
        model[key] = held
      }
      XCTAssertGreaterThan(served, 5_000)
      // Everything given back, the cache writes what is dirty and returns
      // every frame.
      for (_, state) in model {
        for reader in state.readers { pager.unpinFilePage(reader, dirty: false) }
        if let writer = state.writer { pager.unpinFilePage(writer, dirty: true) }
      }
      XCTAssertTrue(pager.shutdown())
      XCTAssertTrue(store.loaded.isEmpty)
    }
  }

  func testACleanPageUnusedLongestMakesRoomAndADirtyOneNever() {
    let store = TrackingStore()
    withPager(pages: 3, leases: 8, store: store) { pager in
      func touch(_ page: UInt64, write: Bool = false, dirty: Bool = false) -> Bool {
        let lease = pager.pinFilePage(
          7, offset: page * 4096, validBytes: 4096, pageSize: 4096, write: write)
        guard lease.token != 0 else { return false }
        pager.unpinFilePage(lease.token, dirty: dirty)
        return true
      }
      XCTAssertTrue(touch(0))
      XCTAssertTrue(touch(1, write: true, dirty: true))
      XCTAssertTrue(touch(2))
      XCTAssertTrue(touch(0))
      XCTAssertEqual(store.loads, 3)
      // Page 2 is now the clean page unused longest; page 1 is dirty.
      XCTAssertTrue(touch(3))
      XCTAssertTrue(touch(0))
      XCTAssertEqual(store.loads, 4)
      XCTAssertTrue(touch(2))
      XCTAssertTrue(touch(3))
      XCTAssertTrue(touch(1))
      XCTAssertEqual(store.loads, 6)
      XCTAssertTrue(store.stored.isEmpty)
      XCTAssertTrue(pager.flush(object: 7))
      XCTAssertEqual(store.stored.count, 1)
      XCTAssertTrue(pager.shutdown())
    }
  }

  func testWriteProtectedFlushStoresDirtyAndWritablePagesExactlyOnce() {
    let store = TrackingStore()
    withPager(pages: 4, leases: 8, store: store) { pager in
      let dirty = pager.pinFilePage(
        7, offset: 0, validBytes: 4096, pageSize: 4096, write: true)
      XCTAssertNotEqual(dirty.token, 0)
      pager.unpinFilePage(dirty.token, dirty: true)
      var writers: [UInt64] = []
      for page in 1...2 {
        let lease = pager.pinFilePage(
          7, offset: UInt64(page) * 4096, validBytes: 4096, pageSize: 4096, write: true)
        XCTAssertNotEqual(lease.token, 0)
        writers.append(lease.token)
      }
      XCTAssertTrue(pager.flushWriteProtected(object: 7))
      XCTAssertEqual(store.stored.count, 3)
      XCTAssertEqual(
        Set(store.stored.map { $0.offset }), Set<UInt64>([0, 4096, 8192]),
        "a writable lease stays watched, so the pass must not store it forever")
      // The writer leases are still the same exclusive owners of their cache
      // frames: write-protected writeback did not release or downgrade them.
      XCTAssertEqual(
        pager.pinFilePage(7, offset: 4096, validBytes: 4096, pageSize: 4096, write: false).token,
        0)
      for writer in writers { pager.unpinFilePage(writer, dirty: false) }
      XCTAssertTrue(pager.flush(object: 7))
      XCTAssertEqual(store.stored.count, 3)
      XCTAssertTrue(pager.shutdown())
    }
  }

  func testDeferredFlushStoresUnownedDirtyPagesAndLeavesWriters() {
    let store = TrackingStore()
    withPager(pages: 3, leases: 4, store: store) { pager in
      let writer = pager.pinFilePage(
        9, offset: 0, validBytes: 4096, pageSize: 4096, write: true)
      XCTAssertNotEqual(writer.token, 0)
      // The writer is the object's watch-ring leader, so the ordinary flush
      // reaches no dirty page behind it.
      let dirty = pager.pinFilePage(
        9, offset: 4096, validBytes: 4096, pageSize: 4096, write: true)
      XCTAssertNotEqual(dirty.token, 0)
      pager.unpinFilePage(dirty.token, dirty: true)
      XCTAssertFalse(pager.flush(object: 9))
      XCTAssertTrue(store.stored.isEmpty)
      XCTAssertTrue(pager.flushDeferringWriters(object: 9))
      XCTAssertEqual(store.stored.map { $0.offset }, [4096])
      XCTAssertFalse(pager.flush(object: 9))
      pager.unpinFilePage(writer.token, dirty: true)
      XCTAssertTrue(pager.flush(object: 9))
      XCTAssertEqual(store.stored.map { $0.offset }, [4096, 0])
      XCTAssertTrue(pager.shutdown())
    }
  }

  func testAFailedWriteProtectedFlushCanBeRetried() {
    let store = TrackingStore()
    store.writebackWorks = false
    withPager(pages: 3, leases: 4, store: store) { pager in
      var writers: [UInt64] = []
      for page in 0...2 {
        let lease = pager.pinFilePage(
          8, offset: UInt64(page) * 4096, validBytes: 4096, pageSize: 4096, write: true)
        XCTAssertNotEqual(lease.token, 0)
        writers.append(lease.token)
      }
      XCTAssertFalse(pager.flushWriteProtected(object: 8))
      XCTAssertTrue(store.stored.isEmpty)
      store.writebackWorks = true
      XCTAssertTrue(pager.flushWriteProtected(object: 8))
      XCTAssertEqual(store.stored.count, 3)
      XCTAssertEqual(Set(store.stored.map { $0.offset }), Set<UInt64>([0, 4096, 8192]))
      for writer in writers { pager.unpinFilePage(writer, dirty: false) }
      XCTAssertTrue(pager.shutdown())
    }
  }

  func testAbandoningAnObjectFreesItsDirtyPagesButNotAHeldOne() {
    let store = TrackingStore()
    store.writebackWorks = false
    withPager(pages: 4, leases: 8, store: store) { pager in
      var tokens: [UInt64] = []
      for page in 0..<4 {
        let lease = pager.pinFilePage(
          UInt64(3 + page % 2), offset: UInt64(page) * 4096, validBytes: 4096, pageSize: 4096,
          write: true)
        XCTAssertNotEqual(lease.token, 0)
        tokens.append(lease.token)
      }
      pager.unpinFilePage(tokens[0], dirty: true)
      pager.unpinFilePage(tokens[1], dirty: true)
      pager.unpinFilePage(tokens[3], dirty: true)
      // Nothing can be written back and every slot is dirty or held.
      XCTAssertFalse(pager.flush(object: 3))
      XCTAssertEqual(
        pager.pinFilePage(9, offset: 0, validBytes: 4096, pageSize: 4096, write: false).token, 0)
      // Object 3 still has a writer on page 2: its other page goes.
      XCTAssertFalse(pager.abandon(object: 3))
      XCTAssertEqual(store.loaded.count, 3)
      XCTAssertTrue(pager.abandon(object: 4))
      XCTAssertEqual(store.loaded.count, 1)
      pager.unpinFilePage(tokens[2], dirty: true)
      XCTAssertTrue(pager.abandon(object: 3))
      XCTAssertTrue(store.loaded.isEmpty)
      let again = pager.pinFilePage(9, offset: 0, validBytes: 4096, pageSize: 4096, write: false)
      XCTAssertNotEqual(again.token, 0)
      pager.unpinFilePage(again.token, dirty: false)
      XCTAssertTrue(pager.shutdown())
    }
  }
}

/// The file cache is the machine's file memory: its operations must cost the
/// same with a handful of pages and with hundreds of thousands.
final class FilePagerScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Best of several rounds of `operations` calls, in nanoseconds per call.
  private func cost(_ operations: Int, _ body: (Int) -> Bool) -> Double {
    var best = UInt64.max
    for round in 0..<5 {
      let start = Self.nanoseconds()
      for step in 0..<operations { XCTAssertTrue(body(round * operations + step)) }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(operations)
  }

  private func measure(cached: Int) -> (hit: Double, miss: Double, flush: Double) {
    let store = TrackingStore()
    return withPager(pages: cached, leases: 64, store: store) { pager in
      // Fill the cache: `cached` pages over many objects, a dirty page of
      // another object among every sixteen.
      for page in 0..<cached {
        let dirty = page % 16 == 0
        let lease = pager.pinFilePage(
          UInt64(dirty ? 1_000_000 + page : 1 + page % 97), offset: UInt64(page) * 4096,
          validBytes: 4096, pageSize: 4096, write: dirty)
        XCTAssertNotEqual(lease.token, 0)
        pager.unpinFilePage(lease.token, dirty: dirty)
      }
      let operations = 20_000
      // A fault on a cached page, spread over the whole cache.
      let hit = cost(operations) { step in
        let page = (step &* 7919) % cached
        guard page % 16 != 0 else { return true }
        let lease = pager.pinFilePage(
          UInt64(1 + page % 97), offset: UInt64(page) * 4096, validBytes: 4096, pageSize: 4096,
          write: false)
        pager.unpinFilePage(lease.token, dirty: false)
        return lease.token != 0
      }
      // A fault on a page that is not cached: the oldest clean page goes.
      let miss = cost(operations) { step in
        let lease = pager.pinFilePage(
          500, offset: UInt64(cached + step) * 4096, validBytes: 4096, pageSize: 4096,
          write: false)
        pager.unpinFilePage(lease.token, dirty: false)
        return lease.token != 0
      }
      // A write fault, release and flush of one object's one dirty page.
      let flush = cost(operations) { step in
        let lease = pager.pinFilePage(
          600, offset: UInt64(step % 8) * 4096, validBytes: 4096, pageSize: 4096, write: true)
        pager.unpinFilePage(lease.token, dirty: true)
        return lease.token != 0 && pager.flush(object: 600)
      }
      return (hit, miss, flush)
    }
  }

  func testFaultEvictionAndFlushCostDoesNotGrowWithTheCache() {
    let small = measure(cached: 256)
    let large = measure(cached: 262_144)
    print("file cache, 256 pages: hit \(small.hit) miss \(small.miss) flush \(small.flush) ns")
    print("file cache, 262144 pages: hit \(large.hit) miss \(large.miss) flush \(large.flush) ns")
    // A cache a thousand times larger misses the processor's caches more
    // often; a scan would cost a thousand times more.
    XCTAssertLessThan(large.hit, small.hit * 12 + 200)
    XCTAssertLessThan(large.miss, small.miss * 12 + 200)
    XCTAssertLessThan(large.flush, small.flush * 12 + 200)
  }
}
