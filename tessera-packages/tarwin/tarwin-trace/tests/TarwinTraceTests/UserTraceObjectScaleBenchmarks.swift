import Synchronization
import TarwinObject
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinTrace

private func userTraceObjectBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class BenchmarkRingAllocation {
  let object: UnsafeMutablePointer<ObjectHeader>
  let storage: RingStorage
  let allocation: UserTraceRingObjectAllocation

  init?() {
    let source = KoidSource()
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: 64),
      let header = ObjectHeader(
        source: source, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: UserTraceMemoryRights.ringMaximum)
    else { return nil }
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(to: header)
    let storage = RingStorage(bytes: bytes)
    guard let allocation = UserTraceRingObjectAllocation(
      header: UnsafePointer(object), region: storage.buffer, capacity: 64)
    else {
      _ = object.pointee.release()
      object.deinitialize(count: 1)
      object.deallocate()
      return nil
    }
    self.object = object
    self.storage = storage
    self.allocation = allocation
  }

  deinit {
    _ = object.pointee.release()
    object.deinitialize(count: 1)
    object.deallocate()
  }
}

private func withBenchmarkObjectSpace<R>(
  entries: Int, _ body: (borrowing UserTraceRingObjectSpace) throws -> R
) rethrows -> R? {
  let storage = UnsafeMutableBufferPointer<UserTraceRingObjectEntry>.allocate(
    capacity: entries)
  defer {
    if let base = storage.baseAddress {
      base.deinitialize(count: storage.count)
    }
    storage.deallocate()
  }
  guard let space = UserTraceRingObjectSpace(entries: storage) else { return nil }
  return try body(space)
}

private func withBenchmarkEnableReader<R>(
  bytes: Int, _ body: (UserTraceEnableReader) throws -> R
) rethrows -> R? {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: bytes, alignment: 8)
  defer {
    if let base = storage.baseAddress {
      base.assumingMemoryBound(to: Atomic<UInt64>.self)
        .deinitialize(count: bytes / 8)
    }
    storage.deallocate()
  }
  guard UserTraceEnableMemory(
    region: storage, bitmapBytes: UInt64(bytes)) != nil,
    let reader = UserTraceEnableReader(bitmap: UnsafeRawBufferPointer(storage))
  else { return nil }
  return try body(reader)
}

/// Scale benchmark for the kernel's thread-to-ring object association.
/// Publication, indexed lookup and withdrawal must be constant in the number
/// of machine thread slots and in association history: a thread creation or
/// exit cannot scan every thread merely because the machine is large or has
/// run for years.
@Test func userTraceRingObjectAssociationCostDoesNotGrowWithThreadSlotsOrHistory() throws {
  func cost(entries: Int, history: Int) throws -> Double {
    guard let measured = withBenchmarkObjectSpace(entries: entries, { space -> Double in
      var thread: UInt64 = 100
      func operation(space: borrowing UserTraceRingObjectSpace) -> Bool {
        guard let allocation = BenchmarkRingAllocation() else { return false }
        thread &+= 1
        guard let token = space.publish(
          thread: UserTraceThreadKey(slot: 0, koid: thread), process: 7,
          allocation: allocation.allocation),
          space.association(thread: UserTraceThreadKey(slot: 0, koid: thread)) != nil,
          space.withdraw(token) != nil
        else { return false }
        return true
      }
      for _ in 0..<history {
        guard operation(space: space) else { return .infinity }
      }
      let batch = 256
      var best = UInt64.max
      for _ in 0..<4 {
        let start = userTraceObjectBenchmarkNanoseconds()
        for _ in 0..<batch {
          guard operation(space: space) else { return .infinity }
        }
        best = min(best, userTraceObjectBenchmarkNanoseconds() - start)
      }
      return Double(best) / Double(batch)
    }) else {
      Issue.record("association space was refused")
      return .infinity
    }
    return measured
  }

  let small = try cost(entries: 4, history: 0)
  let large = try cost(entries: 65_536, history: 4_096)
  print("user trace ring object association: 4 slots \(small) ns/operation; 65,536 slots after 4,096 replacements \(large) ns/operation")
  // Each operation canonicalizes the same fixed ring and performs the same
  // indexed publication, lookup and withdrawal. The allowance separates a
  // table scan or history scan from shared-machine noise in an unoptimized
  // test build.
  #expect(large <= small * 8 + 20_000)
}

/// Scale benchmark for LibTessera's no-system-call enable probe. Bitmap byte
/// length changes only which word index is calculated; probing a category can
/// never walk the bitmap or proportional category bytes beyond the record's
/// fixed 64-byte bound. History likewise cannot change the cost.
@Test func userTraceEnableReadCostDoesNotGrowWithBitmapSizeOrHistory() throws {
  func cost(bytes: Int, history: Int) throws -> Double {
    guard let measured = withBenchmarkEnableReader(bytes: bytes, { reader -> Double in
      let category = Array("network".utf8)
      let probe: () -> Bool = {
        reader.categoryEnabled(bytes: UInt64(category.count)) { category[Int($0)] }
      }
      var observed = 0
      for _ in 0..<history {
        if probe() { observed += 1 }
      }
      let batch = 20_000
      var best = UInt64.max
      for _ in 0..<4 {
        let start = userTraceObjectBenchmarkNanoseconds()
        for _ in 0..<batch {
          if probe() { observed += 1 }
        }
        best = min(best, userTraceObjectBenchmarkNanoseconds() - start)
      }
      #expect(observed == 0)
      return Double(best) / Double(batch)
    }) else {
      Issue.record("canonical enable bitmap was refused")
      return .infinity
    }
    return measured
  }

  let small = try cost(bytes: 8, history: 0)
  let large = try cost(bytes: 16_384, history: 160_000)
  print("user trace enable read: 8-byte bitmap \(small) ns/probe; 16,384-byte bitmap after history \(large) ns/probe")
  #expect(large <= small * 8 + 1_000)
}
