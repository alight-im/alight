import Foundation
import KCore
@testable import TarwinMM
import Testing

// Section 14.4, "Allocations larger than 64 KiB are mapped individually with
// guard pages" (MM-218): with a `LargeMappingPlatform` the only reachable
// pages of the large range are live payloads. The first tests hold the
// allocator to that against a recording platform; the last ones use the
// host's own page protection and take the fault.

/// A platform that records which pages are reachable.
private final class MappingRecord {
  let base: UInt
  let pageSize: Int
  var reachable: [Bool]
  var exposes = 0
  var withdrawals = 0
  var settles = 0
  var malformed = 0

  init(base: UInt, bytes: Int, pageSize: Int) {
    self.base = base
    self.pageSize = pageSize
    // Mapped until the allocator withdraws it.
    reachable = Array(repeating: true, count: bytes / pageSize)
  }

  func change(_ address: UInt, _ length: UInt, to state: Bool) {
    let page = UInt(pageSize)
    guard length != 0, address >= base, address % page == 0, length % page == 0,
      Int((address - base + length) / page) <= reachable.count
    else {
      malformed += 1
      return
    }
    let first = Int((address - base) / page)
    for index in first..<(first + Int(length / page)) { reachable[index] = state }
  }

  var platform: LargeMappingPlatform {
    LargeMappingPlatform(
      context: UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()),
      expose: { context, address, length in
        let record = Unmanaged<MappingRecord>.fromOpaque(context!).takeUnretainedValue()
        record.exposes += 1
        record.change(address, length, to: true)
      },
      withdraw: { context, address, length in
        let record = Unmanaged<MappingRecord>.fromOpaque(context!).takeUnretainedValue()
        record.withdrawals += 1
        record.change(address, length, to: false)
      },
      settle: { context in
        Unmanaged<MappingRecord>.fromOpaque(context!).takeUnretainedValue().settles += 1
      })
  }
}

private struct Live {
  let pointer: UnsafeMutableRawPointer
  let size: Int
}

@Test func largeMappingKeepsOnlyLivePayloadsReachable() throws {
  for pageSize in [4_096, 16_384] {
    let bytes = 512 * pageSize
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: pageSize)
    defer { memory.deallocate() }
    let record = MappingRecord(base: UInt(bitPattern: memory), bytes: bytes, pageSize: pageSize)
    var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 32)
    try slotStorage.withUnsafeMutableBufferPointer { slots in
      guard var large = LargeObjectAllocator(
        memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes), slots: slots,
        pageSize: pageSize, mapping: record.platform)
      else {
        Issue.record("the allocator was refused")
        return
      }
      // Nothing is reachable before the first allocation.
      #expect(!record.reachable.contains(true))

      var live: [Live] = []
      func expected() -> [Bool] {
        var pages = Array(repeating: false, count: bytes / pageSize)
        for allocation in live {
          let first = (Int(bitPattern: allocation.pointer) - Int(bitPattern: memory)) / pageSize
          let count = (allocation.size + pageSize - 1) / pageSize
          for index in first..<(first + count) { pages[index] = true }
        }
        return pages
      }

      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      func next() -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 33)
      }
      var served = 0
      for _ in 0..<400 {
        if live.count < 6, next() % 3 != 0 {
          let size = 65_537 + next() % (3 * pageSize)
          let alignment = [pageSize, pageSize, 2 * pageSize, 131_072][next() % 4]
          let type = UInt64(1 + next() % 3)
          if let pointer = large.allocate(size: size, alignment: alignment, typeID: type) {
            served += 1
            #expect(Int(bitPattern: pointer) % alignment == 0)
            // The payload arrives zeroed and holds what is written to it.
            #expect(pointer.load(as: UInt64.self) == 0)
            #expect(pointer.load(fromByteOffset: size - 1, as: UInt8.self) == 0)
            pointer.storeBytes(of: 0xa5, toByteOffset: size - 1, as: UInt8.self)
            live.append(Live(pointer: pointer, size: size))
            // A page on either side of the payload is not reachable.
            let first = (Int(bitPattern: pointer) - Int(bitPattern: memory)) / pageSize
            let count = (size + pageSize - 1) / pageSize
            #expect(first >= 1 && !record.reachable[first - 1])
            #expect(first + count < record.reachable.count && !record.reachable[first + count])
            let intact = large.guardsValidate(pointer)
            #expect(intact)
          }
        } else if !live.isEmpty {
          let victim = live.remove(at: next() % live.count)
          let freed = large.free(victim.pointer)
          #expect(freed)
          // Freed twice is refused and changes nothing.
          let again = large.free(victim.pointer)
          #expect(!again)
        }
        #expect(record.reachable == expected())
        if next() % 16 == 0, let batch = large.beginQuarantine() {
          let completed = large.completeQuarantine(batch)
          #expect(completed)
          #expect(record.reachable == expected())
        }
      }
      #expect(served > 20)
      #expect(record.malformed == 0)
    }
  }
}

@Test func largeMappingIsRefusedOverAPartialPage() throws {
  let bytes = 64 * 4_096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4_096)
  defer { memory.deallocate() }
  let record = MappingRecord(base: UInt(bitPattern: memory), bytes: bytes, pageSize: 4_096)
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 2)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let refused: Bool
    switch LargeObjectAllocator(
      memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes - 100), slots: slots,
      pageSize: 4_096, mapping: record.platform)
    {
    case .some: refused = false
    case .none: refused = true
    }
    #expect(refused)
    // Refused before anything was withdrawn.
    #expect(record.withdrawals == 0)
  }
}

/// The cost of the mapping does not grow with what is live: one change per
/// allocation and one per free, whatever the number of live allocations.
@Test func largeMappingCostsOneChangePerAllocationAndFreeAtScale() throws {
  let pageSize = 4_096
  let count = 4_000
  let each = 65_536 + 3 * pageSize
  let bytes = count * each
  let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: pageSize)
  defer { memory.deallocate() }
  // Only the payload pages that are touched are ever resident on the host.
  let record = MappingRecord(base: UInt(bitPattern: memory), bytes: bytes, pageSize: pageSize)
  let slotStorage = UnsafeMutableBufferPointer<LargeAllocationSlot>.allocate(capacity: count)
  slotStorage.initialize(repeating: LargeAllocationSlot())
  defer { slotStorage.deallocate() }
  guard var large = LargeObjectAllocator(
    memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes), slots: slotStorage,
    pageSize: pageSize, mapping: record.platform)
  else {
    Issue.record("the allocator was refused")
    return
  }
  var pointers: [UnsafeMutableRawPointer] = []
  let clock = ContinuousClock()
  var firstQuarter = Duration.zero
  var lastQuarter = Duration.zero
  for index in 0..<count {
    let before = record.exposes + record.withdrawals
    let start = clock.now
    guard let pointer = large.allocate(size: 65_537, alignment: pageSize, typeID: 5) else {
      Issue.record("allocation \(index) failed")
      return
    }
    let spent = clock.now - start
    if index < count / 4 { firstQuarter += spent }
    if index >= count - count / 4 { lastQuarter += spent }
    #expect(record.exposes + record.withdrawals == before + 1)
    pointers.append(pointer)
  }
  for pointer in pointers {
    let before = record.exposes + record.withdrawals
    let freed = large.free(pointer)
    #expect(freed)
    #expect(record.exposes + record.withdrawals == before + 1)
  }
  #expect(!record.reachable.contains(true))
  #expect(record.malformed == 0)
  // Generous: the host is shared, and the claim is only that the last
  // allocations do not cost a multiple of the first.
  #expect(lastQuarter < firstQuarter * 8 + .milliseconds(200))
  print("large mapping: \(count) allocations, first quarter \(firstQuarter), last quarter \(lastQuarter)")
}

/// On a tagged heap a tag is stored on memory, so only on reachable pages:
/// the first tag after the payload is exposed, the next one before the free
/// withdraws it.
@Test func largeMappingStoresTagsOnlyOnReachablePayloads() {
  let pageSize = 4_096
  let bytes = 128 * pageSize
  let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: pageSize)
  defer { memory.deallocate() }
  let record = MappingRecord(base: UInt(bitPattern: memory), bytes: bytes, pageSize: pageSize)
  var storesOnUnreachable = 0
  var stores = 0
  var draw: UInt8 = 0
  let tags = MemoryTagPlatform(
    draw: {
      draw = draw % 14 + 1
      return draw
    },
    store: { address, length, _ in
      stores += 1
      let first = Int(address - record.base) / pageSize
      let last = Int(address - record.base + length - 1) / pageSize
      for index in first...last where !record.reachable[index] { storesOnUnreachable += 1 }
    })
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 4)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    guard var large = LargeObjectAllocator(
      memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes), slots: slots,
      pageSize: pageSize, policy: .synchronousMTE, tags: tags, mapping: record.platform)
    else {
      Issue.record("the allocator was refused")
      return
    }
    for _ in 0..<3 {
      guard let first = large.allocate(size: 70_000, alignment: 16, typeID: 9),
        let second = large.allocate(size: 70_000, alignment: 32_768, typeID: 9)
      else {
        Issue.record("allocation failed")
        return
      }
      let freedFirst = large.free(first)
      let freedSecond = large.free(second)
      #expect(freedFirst && freedSecond)
      #expect(!record.reachable.contains(true))
    }
  }
  #expect(stores >= 4)
  #expect(storesOnUnreachable == 0)
  #expect(record.malformed == 0)
}

#if canImport(Glibc) || canImport(Darwin)
  private struct NoInterrupts: KernelInterruptMask, Sendable {
    borrowing func maskInterrupts() {}
    borrowing func restoreInterrupts(_ token: Void) {}
  }

  /// Run one store in a child process and report whether it faulted. The
  /// child does nothing but the store and `_exit`.
  private func storeFaults(_ address: UnsafeMutableRawPointer) -> Bool? {
    let child = fork()
    if child == 0 {
      // The fault is the answer; the test runner's crash reporter stays out.
      signal(SIGSEGV, SIG_DFL)
      signal(SIGBUS, SIG_DFL)
      address.storeBytes(of: 1, as: UInt8.self)
      _exit(0)
    }
    guard child > 0 else { return nil }
    var status: Int32 = 0
    while waitpid(child, &status, 0) < 0 {
      if errno != EINTR { return nil }
    }
    let signal = status & 0x7f
    if signal == 0 { return false }
    return signal == SIGSEGV || signal == SIGBUS ? true : nil
  }

  private final class Settled { var count = 0 }

  /// The kernel heap over host memory whose large range is driven with the
  /// host's page protection: a store into a guard page, into alignment
  /// slack or into a freed payload is a fault, and a store into a live
  /// payload is not.
  @Test func kernelHeapGuardPagesAndFreedLargePayloadsFault() throws {
    let pageSize = Int(sysconf(Int32(_SC_PAGESIZE)))
    try #require(pageSize == 4_096 || pageSize == 16_384)
    let bytes = 1_024 * pageSize
    let shape = try #require(KernelHeapShape(bytes: bytes, cpuCount: 1, pageSize: pageSize))
    let mapped = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
    try #require(mapped != MAP_FAILED)
    let memory = try #require(mapped)
    defer { munmap(memory, bytes) }
    let settled = Settled()
    let mapping = LargeMappingPlatform(
      context: UnsafeRawPointer(Unmanaged.passUnretained(settled).toOpaque()),
      expose: { _, address, length in
        _ = mprotect(UnsafeMutableRawPointer(bitPattern: address), Int(length), PROT_READ | PROT_WRITE)
      },
      withdraw: { _, address, length in
        _ = mprotect(UnsafeMutableRawPointer(bitPattern: address), Int(length), PROT_NONE)
      },
      settle: { context in
        Unmanaged<Settled>.fromOpaque(context!).takeUnretainedValue().count += 1
      })
    let environment = KernelAllocatorEnvironment(
      context: nil, cpuProvider: { _ in 0 }, jobProvider: { _ in 7 }, destructor: { _, _, _, _ in })
    let storage = UnsafeMutablePointer<KernelHeap<NoInterrupts>>.allocate(capacity: 1)
    defer { storage.deallocate() }
    guard let made = KernelHeap(
      memory: UnsafeMutableRawBufferPointer(start: memory, count: bytes), shape: shape,
      mask: NoInterrupts(), largeMapping: mapping, environment: environment)
    else {
      Issue.record("the heap was refused")
      return
    }
    storage.initialize(to: made)
    defer { storage.deinitialize(count: 1) }
    let heap = KernelHeapHandle(storage)

    // Before any allocation the large range is unreachable; small storage is
    // untouched by the platform.
    let largeStart = memory + shape.recordBytes + shape.smallBytes
    #expect(storeFaults(largeStart) == true)
    #expect(storeFaults(largeStart + shape.largeBytes - 1) == true)
    let small = try #require(heap.allocate(size: 64, alignment: 8, type: 3, flags: .anyContext))
    small.storeBytes(of: 9, as: UInt64.self)

    let size = 65_536 + pageSize + 1
    let aligned = (size + pageSize - 1) / pageSize * pageSize
    let first = try #require(heap.allocate(size: UInt64(size), alignment: 8, type: 3, flags: .anyContext))
    let second = try #require(
      heap.allocate(size: UInt64(size), alignment: 262_144, type: 3, flags: .anyContext))
    #expect(Int(bitPattern: second) % 262_144 == 0)
    for pointer in [first, second] {
      // The whole payload is usable in this process.
      pointer.initializeMemory(as: UInt8.self, repeating: 0x5a, count: aligned)
      #expect(storeFaults(pointer) == false)
      #expect(storeFaults(pointer + aligned - 1) == false)
      // One byte before it and one byte after it are not.
      #expect(storeFaults(pointer - 1) == true)
      #expect(storeFaults(pointer - pageSize) == true)
      #expect(storeFaults(pointer + aligned) == true)
      #expect(storeFaults(pointer + aligned + pageSize - 1) == true)
    }

    // Growing moves the contents to a new payload and withdraws the old one.
    let grown = try #require(
      heap.reallocate(first, size: UInt64(2 * size), alignment: 8, flags: .anyContext))
    #expect(grown.load(fromByteOffset: size - 1, as: UInt8.self) == 0x5a)
    #expect(storeFaults(first) == true)
    #expect(storeFaults(grown + 2 * size - 1) == false)

    // A freed payload faults at once, and still does after the quarantine
    // has made it reusable.
    heap.free(second)
    #expect(storeFaults(second) == true)
    #expect(storeFaults(second + aligned - 1) == true)
    heap.advanceQuarantine()
    heap.advanceQuarantine()
    #expect(settled.count == 2)
    #expect(storeFaults(second) == true)

    // The same memory serves the same type again: reachable, and zeroed.
    let again = try #require(
      heap.allocate(size: UInt64(size), alignment: 262_144, type: 3, flags: .anyContext))
    #expect(again == second)
    #expect(again.load(as: UInt64.self) == 0)
    #expect(again.load(fromByteOffset: aligned - 8, as: UInt64.self) == 0)
    #expect(storeFaults(again) == false)
    #expect(storeFaults(again - 1) == true)
    heap.free(again)
    heap.free(grown)
    heap.free(small)
    #expect(heap.charged(job: 7) == 0)
  }
#endif
