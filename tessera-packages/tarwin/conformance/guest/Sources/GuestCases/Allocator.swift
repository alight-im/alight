import GuestSuite
import TarwinMM

// On-target cases of the §34.1 Allocator suite (§14.2, §14.3, §14.5): the
// kernel's small-object arena runs on the machine over storage the case
// dirties first, so type isolation, zero fill, quarantine, tag policy and
// failure are observed on real memory of each instruction set. No QEMU
// machine of the suite enforces memory tags, so a tagged pointer is never
// dereferenced: the case is the tag platform, and observes the tag the arena
// stores on an object's memory beside the tag in the pointer it returns.

/// Storage and slab records for one arena, dirtied so zero fill is visible.
private struct ArenaMemory {
  let storage: UnsafeMutableRawBufferPointer
  let slabs: UnsafeMutableBufferPointer<HeapSlab>

  init(bytes: Int, slabs count: Int) {
    storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    var index = 0
    while index < bytes {
      storage[index] = 0xbc
      index &+= 1
    }
    slabs = UnsafeMutableBufferPointer<HeapSlab>.allocate(capacity: count)
    slabs.initialize(repeating: HeapSlab())
  }

  func contains(_ pointer: UnsafeMutableRawPointer, bytes: Int) -> Bool {
    let address = HeapTags.untag(UInt(bitPattern: pointer))
    let base = UInt(bitPattern: storage.baseAddress!)
    return address >= base && address &+ UInt(bytes) <= base &+ UInt(storage.count)
  }

  func release() {
    slabs.deinitialize()
    slabs.deallocate()
    storage.deallocate()
  }
}

private func allZero(_ pointer: UnsafeMutableRawPointer, _ count: Int) -> Bool {
  var index = 0
  while index < count {
    if pointer.load(fromByteOffset: index, as: UInt8.self) != 0 { return false }
    index &+= 1
  }
  return true
}

private func fill(_ pointer: UnsafeMutableRawPointer, _ count: Int, _ value: UInt8) {
  var index = 0
  while index < count {
    pointer.storeBytes(of: value, toByteOffset: index, as: UInt8.self)
    index &+= 1
  }
}

private func untagged(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
  UnsafeMutableRawPointer(bitPattern: HeapTags.untag(UInt(bitPattern: pointer)))
}

/// Runs one allocator case between two readings of the heap and prefixes its
/// raw observations with the strict allocator health capture. The behavior row
/// separately records completion: an early exit after an observed failure is
/// failed-incomplete rather than evidence that the rest of the mechanism ran.
private func measuredAllocatorBehavior(
  _ context: inout CaseContext, behavior: StaticString,
  _ body: (inout Observations) -> Bool
) {
  let heap = HeapMark()
  var checks = Observations()
  let completed = body(&checks)
  let restored = heap.restored
  context.capture.text("tarwin-allocator-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  let outcome: StaticString
  if completed {
    outcome = checks.failureCount == 0 ? "completed-passed" : "completed-failed"
  } else {
    outcome = checks.failureCount == 0 ? "incomplete" : "failed-incomplete"
  }
  context.capture.text("allocator-behavior")
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\ttarwin-allocator-health\n")
  checks.report(&context)
  context.expect(restored, "the heap returned to its starting state")
}

// MARK: allocator.type-isolation

private func typeIsolation(_ checks: inout Observations) -> Bool {
  let memory = ArenaMemory(bytes: 16384, slabs: 8)
  defer { memory.release() }
  guard var arena = HeapArena(storage: memory.storage, metadata: memory.slabs, policy: .noHardwareTags)
  else {
    checks.fail("an arena is created")
    return false
  }
  checks.expect(
    arena.provision(typeID: 111, sizeClass: 32, slots: 4)
      && arena.provision(typeID: 222, sizeClass: 32, slots: 4)
      && arena.provision(typeID: 111, sizeClass: 64, slots: 4),
    "zones for two types of one size and one type of two sizes are provisioned")
  checks.expect(
    arena.allocate(size: 32, alignment: 16, typeID: 333) == nil,
    "a type with no zone is refused, even at a size other zones serve")
  checks.expect(
    arena.allocate(size: 128, alignment: 16, typeID: 111) == nil,
    "a size with no zone is refused, even for a type other zones serve")
  // Fill all three zones and record where each object lives.
  var first = InlineArray<4, UInt>(repeating: 0)
  var second = InlineArray<4, UInt>(repeating: 0)
  var wide = InlineArray<4, UInt>(repeating: 0)
  var filled = true
  var index = 0
  while index < 4 {
    guard let a = arena.allocate(size: 32, alignment: 16, typeID: 111),
      let b = arena.allocate(size: 32, alignment: 16, typeID: 222),
      let c = arena.allocate(size: 64, alignment: 16, typeID: 111)
    else {
      filled = false
      break
    }
    first[index] = UInt(bitPattern: a)
    second[index] = UInt(bitPattern: b)
    wide[index] = UInt(bitPattern: c)
    index &+= 1
  }
  guard checks.expect(filled, "every provisioned slot is allocated") else { return false }
  // No object of one zone overlaps an object of another.
  var disjoint = true
  var i = 0
  while i < 4 {
    var j = 0
    while j < 4 {
      if first[i] < second[j] &+ 32 && second[j] < first[i] &+ 32 { disjoint = false }
      if first[i] < wide[j] &+ 64 && wide[j] < first[i] &+ 32 { disjoint = false }
      if second[i] < wide[j] &+ 64 && wide[j] < second[i] &+ 32 { disjoint = false }
      j &+= 1
    }
    i &+= 1
  }
  checks.expect(disjoint, "objects of different zones never overlap")
  checks.expect(
    arena.allocate(size: 32, alignment: 16, typeID: 111) == nil,
    "a full zone does not borrow from another type's zone")
  // Free every object of the first type and let its quarantine pass: the
  // memory is reused for that type and never for the other.
  i = 0
  var freedAll = true
  while i < 4 {
    if let pointer = UnsafeMutableRawPointer(bitPattern: first[i]), arena.free(pointer) {
    } else {
      freedAll = false
    }
    i &+= 1
  }
  checks.expect(freedAll, "every object of the first type is freed")
  if let batch = arena.beginQuarantine() {
    checks.expect(arena.completeQuarantine(batch), "the quarantine interval ends")
  } else {
    checks.fail("freed objects enter a quarantine batch")
  }
  checks.expect(
    arena.allocate(size: 32, alignment: 16, typeID: 222) == nil,
    "the other type cannot take the first type's freed memory")
  var reusedOwn = true
  i = 0
  while i < 4 {
    guard let again = arena.allocate(size: 32, alignment: 16, typeID: 111) else {
      reusedOwn = false
      break
    }
    var known = false
    var j = 0
    while j < 4 {
      if first[j] == UInt(bitPattern: again) { known = true }
      j &+= 1
    }
    if !known { reusedOwn = false }
    i &+= 1
  }
  checks.expect(reusedOwn, "the first type reuses exactly its own memory")
  // An address inside an object, or outside the arena, is not an object.
  if let inside = UnsafeMutableRawPointer(bitPattern: second[0] &+ 8) {
    checks.expect(!arena.free(inside), "an interior pointer cannot be freed")
  }
  if let object = UnsafeMutableRawPointer(bitPattern: second[0]) {
    checks.expect(arena.free(object) && !arena.free(object), "an object is freed exactly once")
  }
  return true
}

// MARK: allocator.zero-tag-quarantine

/// The tag platform of the case: deterministic entropy from a counter the
/// case owns, so a retag that merely echoed the entropy source would be
/// seen, and a record of the last tag stored on memory.
private struct TagPlatformState {
  var counter: UInt8
  var stores = 0
  var address: UInt = 0
  var length: UInt = 0
  var tag: UInt8 = 0
}

private let drawTag: MemoryTagPlatform.Draw = { context in
  guard let context else { return 0 }
  let state = UnsafeMutablePointer<TagPlatformState>(
    mutating: context.assumingMemoryBound(to: TagPlatformState.self))
  let value = state.pointee.counter
  state.pointee.counter = value &+ 1
  return value
}

private let storeTag: MemoryTagPlatform.Store = { context, address, length, tag in
  guard let context else { return }
  let state = UnsafeMutablePointer<TagPlatformState>(
    mutating: context.assumingMemoryBound(to: TagPlatformState.self))
  state.pointee.stores &+= 1
  state.pointee.address = address
  state.pointee.length = length
  state.pointee.tag = tag
}

private func zeroTagQuarantine(_ checks: inout Observations) -> Bool {
  // Without memory tags: zero fill and quarantine.
  do {
    let memory = ArenaMemory(bytes: 8192, slabs: 4)
    defer { memory.release() }
    guard
      var arena = HeapArena(storage: memory.storage, metadata: memory.slabs, policy: .noHardwareTags),
      arena.provision(typeID: 7, sizeClass: 64, slots: 2)
    else {
      checks.fail("an untagged arena is created")
      return false
    }
    guard let a = arena.allocate(size: 64, alignment: 16, typeID: 7),
      let b = arena.allocate(size: 40, alignment: 8, typeID: 7)
    else {
      checks.fail("two objects are allocated")
      return false
    }
    checks.expect(
      memory.contains(a, bytes: 64) && memory.contains(b, bytes: 64),
      "objects lie inside the arena's storage")
    checks.expect(
      allZero(a, 64) && allZero(b, 64), "an allocation over dirty storage is zero-filled")
    checks.expect(
      !arena.canFree(a + 16) && arena.canFree(a), "only the object's own address names it")
    fill(a, 64, 0xa5)
    checks.expect(arena.free(a), "an object is freed")
    checks.expect(allZero(a, 64), "freed memory is cleared at once")
    checks.expect(
      arena.allocate(size: 64, alignment: 16, typeID: 7) == nil,
      "freed memory is not reused before its quarantine ends")
    guard let batch = arena.beginQuarantine() else {
      checks.fail("the freed object enters a quarantine batch")
      return false
    }
    checks.expect(
      arena.allocate(size: 64, alignment: 16, typeID: 7) == nil,
      "nor while the quarantine interval is running")
    fill(b, 64, 0x5a)
    checks.expect(arena.free(b), "a second object is freed during the interval")
    checks.expect(arena.beginQuarantine() == nil, "one quarantine interval runs at a time")
    checks.expect(arena.completeQuarantine(batch), "the interval ends")
    checks.expect(!arena.completeQuarantine(batch), "a batch completes once")
    let reused = arena.allocate(size: 64, alignment: 16, typeID: 7)
    checks.expect(reused == a, "the first object's memory is reusable afterwards")
    checks.expect(reused.map { allZero($0, 64) } ?? false, "and is zero-filled again")
    checks.expect(
      arena.allocate(size: 64, alignment: 16, typeID: 7) == nil,
      "an object freed during the interval waits for the next one")
  }
  // With memory tags: a random tag per allocation, retagged on free, and no
  // quarantine in its place.
  do {
    let memory = ArenaMemory(bytes: 8192, slabs: 4)
    defer { memory.release() }
    let missing = HeapArena(storage: memory.storage, metadata: memory.slabs, policy: .synchronousMTE)
    var refused = true
    if case .some = missing { refused = false }
    checks.expect(refused, "a tagged arena without a tag platform is refused")
    let state = UnsafeMutablePointer<TagPlatformState>.allocate(capacity: 1)
    state.initialize(to: TagPlatformState(counter: 3))
    defer { state.deallocate() }
    guard
      var arena = HeapArena(
        storage: memory.storage, metadata: memory.slabs, policy: .synchronousMTE,
        tags: MemoryTagPlatform(context: UnsafeRawPointer(state), draw: drawTag, store: storeTag)),
      arena.provision(typeID: 9, sizeClass: 64, slots: 1)
    else {
      checks.fail("a tagged arena is created")
      return false
    }
    guard let tagged = arena.allocate(size: 64, alignment: 16, typeID: 9),
      let plain = untagged(tagged)
    else {
      checks.fail("a tagged object is allocated")
      return false
    }
    let drawsAfterAllocation = state.pointee.counter
    checks.expect(drawsAfterAllocation != 3, "the allocation drew its tag from the entropy source")
    checks.expect(memory.contains(tagged, bytes: 64), "the tagged object lies inside the arena")
    checks.expect(allZero(plain, 64), "a tagged allocation is zero-filled")
    let tag = HeapTags.tagOf(UInt(bitPattern: tagged))
    checks.expect(
      state.pointee.stores == 1 && state.pointee.address == UInt(bitPattern: plain)
        && state.pointee.length == 64 && state.pointee.tag == tag,
      "the object's memory carries the tag of the pointer returned")
    checks.expect(
      UInt(bitPattern: tagged) != UInt(bitPattern: plain),
      "the pointer returned is not the unchecked untagged address")
    checks.expect(arena.canFree(tagged), "the pointer carrying the object's tag is its owner")
    let forged = HeapTags.tag(UInt(bitPattern: plain), tag: (tag &+ 1) & 15, mode: .synchronousMTE)
    if let forgedPointer = UnsafeMutableRawPointer(bitPattern: forged) {
      checks.expect(
        !arena.canFree(forgedPointer) && !arena.free(forgedPointer),
        "a pointer with another tag is refused")
    }
    fill(plain, 64, 0xa5)
    checks.expect(arena.free(tagged), "the tagged object is freed")
    checks.expect(allZero(plain, 64), "freed tagged memory is cleared at once")
    checks.expect(state.pointee.counter != drawsAfterAllocation, "the free drew a new tag")
    checks.expect(
      state.pointee.stores == 2 && state.pointee.address == UInt(bitPattern: plain)
        && state.pointee.length == 64 && state.pointee.tag != tag,
      "the freed memory carries another tag at once, so a use of the stale pointer faults")
    checks.expect(!arena.free(tagged), "the stale pointer no longer names the object")
    checks.expect(arena.beginQuarantine() == nil, "a tagged arena holds nothing in quarantine")
    guard let again = arena.allocate(size: 64, alignment: 16, typeID: 9) else {
      checks.fail("tagged memory is reusable at once")
      return false
    }
    checks.expect(
      untagged(again) == plain, "the same memory is reused without a quarantine interval")
    checks.expect(
      HeapTags.tagOf(UInt(bitPattern: again)) != tag, "under a tag the stale pointer does not carry")
    checks.expect(
      HeapTags.tagOf(UInt(bitPattern: again)) == state.pointee.tag && state.pointee.stores == 2,
      "which is the tag its memory was given when it was freed")
    checks.expect(!arena.canFree(tagged), "so the stale pointer cannot reach the new object")
    // Retagging never returns the retired tag, whatever the entropy says.
    var neverSame = true
    var old: UInt8 = 0
    while old < 16 {
      var random: UInt8 = 0
      while random < 16 {
        if HeapTags.retagged(old, random: random) & 15 == old { neverSame = false }
        random &+= 1
      }
      old &+= 1
    }
    checks.expect(neverSame, "a retag never reproduces the tag it retires")
  }
  return true
}

// MARK: allocator.failure

private func failure(_ checks: inout Observations) -> Bool {
  let memory = ArenaMemory(bytes: 4096, slabs: 2)
  defer { memory.release() }
  guard var arena = HeapArena(storage: memory.storage, metadata: memory.slabs, policy: .noHardwareTags)
  else {
    checks.fail("an arena is created")
    return false
  }
  checks.expect(
    arena.provision(typeID: 1, sizeClass: 16, slots: 4)
      && arena.provision(typeID: 2, sizeClass: 16, slots: 4),
    "two zones are provisioned")
  checks.expect(
    !arena.provision(typeID: 3, sizeClass: 16, slots: 4),
    "provisioning past the arena's slab records fails")
  checks.expect(
    !arena.provision(typeID: 0, sizeClass: 16, slots: 4)
      && !arena.provision(typeID: 3, sizeClass: 24, slots: 4)
      && !arena.provision(typeID: 3, sizeClass: 16, slots: 0),
    "a zone with no type, a size that is not a power of two or no slots is refused")
  var held = InlineArray<4, UInt>(repeating: 0)
  var count = 0
  while count < 8 {
    guard let pointer = arena.allocate(size: 16, alignment: 16, typeID: 1) else { break }
    if count < 4 { held[count] = UInt(bitPattern: pointer) }
    count &+= 1
  }
  checks.expect(count == 4, "the zone yields exactly its provisioned objects, then fails")
  checks.expect(
    arena.allocate(size: 16, alignment: 16, typeID: 1) == nil,
    "an exhausted zone keeps failing without waiting")
  // The failure disturbed nothing: live objects are intact and the other
  // zone still has all of its own.
  var intact = true
  var index = 0
  while index < 4 {
    if let pointer = UnsafeMutableRawPointer(bitPattern: held[index]) {
      if !allZero(pointer, 16) || !arena.canFree(pointer) { intact = false }
    } else {
      intact = false
    }
    index &+= 1
  }
  checks.expect(intact, "the failed allocations left every live object as it was")
  var other = 0
  while other < 8, arena.allocate(size: 16, alignment: 16, typeID: 2) != nil { other &+= 1 }
  checks.expect(other == 4, "the other zone still yields all of its objects")
  // Exhaustion does not end a quarantine early.
  if let pointer = UnsafeMutableRawPointer(bitPattern: held[0]) {
    checks.expect(arena.free(pointer), "one object is freed")
  }
  checks.expect(
    arena.allocate(size: 16, alignment: 16, typeID: 1) == nil,
    "an allocation that would fail does not drain the quarantine")
  checks.expect(
    arena.allocate(size: 0, alignment: 16, typeID: 1) == nil
      && arena.allocate(size: 16, alignment: 24, typeID: 1) == nil
      && arena.allocate(size: 65537, alignment: 16, typeID: 1) == nil,
    "an empty, misaligned or oversized request fails")
  // Above 64 KiB an allocation is its own mapping between guard pages.
  var page: UInt64 = 4096
  var guarded = true
  while page <= 16384 {
    if largeAllocationLayout(size: 65536, alignment: page, pageSize: page) != nil { guarded = false }
    if let layout = largeAllocationLayout(size: 65537, alignment: page, pageSize: page) {
      if layout.guardBytes != page || layout.totalBytes != layout.alignedBytes &+ 2 &* page
        || layout.alignedBytes < 65537 || layout.alignedBytes % page != 0
      {
        guarded = false
      }
    } else {
      guarded = false
    }
    page <<= 2
  }
  checks.expect(guarded, "an allocation above 64 KiB is mapped alone with a guard page on each side")
  return true
}

func allocatorCases() -> [GuestCase] {
  [
    GuestCase("allocator.type-isolation") { context in
      measuredAllocatorBehavior(&context, behavior: "type-isolation", typeIsolation)
    },
    GuestCase("allocator.zero-tag-quarantine") { context in
      measuredAllocatorBehavior(&context, behavior: "zero-tag-quarantine", zeroTagQuarantine)
    },
    GuestCase("allocator.failure") { context in
      measuredAllocatorBehavior(&context, behavior: "failure", failure)
    },
  ]
}
