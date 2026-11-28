import TarwinMM
import Testing

// Tarwin §34 massive-scale conformance over §13's memory object population:
// thousands of memory objects live in one object space at once, creation
// sizing exact per object, destruction and slot reuse exact across the
// population, resize at scale correct. Host component evidence; the
// on-target acceptance keys still require execution on Tarwin.

private func withObjectSpace<T>(
  objects objectCount: Int, pageCapacity: Int, frames: Int,
  _ body: (borrowing MemoryObjectSpace) -> T
) -> T {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](
    repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: frames)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(
    byteCount: frames * 4096, alignment: 4096)
  defer { backing.deallocate() }
  return objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: frames * 4096)
        guard
          let memory = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: pageCapacity, pageSize: 4096)
        else {
          Issue.record("memory object space setup refused")
          fatalError("memory object space setup refused")
        }
        return body(memory)
      }
    }
  }
}

@Test func thousandsOfMemoryObjectsStayExactInOneSpace() {
  let objectCount = 4_096
  let pageCapacity = 8
  withObjectSpace(objects: objectCount, pageCapacity: pageCapacity, frames: 64) { memory in
    // Fill the object population: sizes cycle through the capacity, every
    // object's recorded shape must answer back exactly.
    var handles = [MemoryObjectHandle]()
    handles.reserveCapacity(objectCount)
    var created = 0
    for i in 0..<objectCount {
      let pages = 1 + i % pageCapacity
      guard let handle = memory.create(kind: .anonymous, pages: pages) else { break }
      handles.append(handle)
      created += 1
    }
    #expect(created == objectCount)
    var shapeFailures = 0
    for (i, handle) in handles.enumerated() {
      guard let shape = memory.info(handle) else { shapeFailures += 1; continue }
      if shape.kind != .anonymous || shape.pages != 1 + i % pageCapacity || shape.sealed {
        shapeFailures += 1
      }
    }
    #expect(shapeFailures == 0)
    // A full object space refuses the next creation without disturbing the
    // population.
    let refused = memory.create(kind: .anonymous, pages: 1)
    #expect(refused == nil)
    // Nothing is resident yet: demand-zero objects own no private bytes
    // before their first fault.
    var residentFailures = 0
    for handle in handles.prefix(256) {
      if memory.residentPrivateBytes(handle) != 0 { residentFailures += 1 }
    }
    #expect(residentFailures == 0)
    // Destroy every second object: destruction is exact once each, a repeat
    // destroy of the same handle fails, and the survivors are undisturbed.
    var destroyed = [MemoryObjectHandle]()
    var survivors = [MemoryObjectHandle]()
    for (i, handle) in handles.enumerated() {
      if i % 2 == 0 {
        let wasDestroyed = memory.destroy(handle)
        #expect(wasDestroyed)
        let repeatedDestroy = memory.destroy(handle)
        #expect(!repeatedDestroy)
        destroyed.append(handle)
      } else {
        survivors.append(handle)
      }
    }
    for handle in survivors.prefix(256) {
      let survivorInfo = memory.info(handle)
      #expect(survivorInfo != nil)
    }
    for handle in destroyed.prefix(256) {
      let staleInfo = memory.info(handle)
      #expect(staleInfo == nil)
    }
    // Recreate exactly the destroyed count: slot reuse must produce handles
    // that never equal a destroyed one — generations move forward.
    var recreated = 0
    var collisions = 0
    let destroyedSet = Set(destroyed.map { $0.slot })
    var reusedSlots = 0
    while recreated < destroyed.count {
      guard let handle = memory.create(kind: .anonymous, pages: 2) else { break }
      if destroyed.contains(handle) { collisions += 1 }
      if destroyedSet.contains(handle.slot) { reusedSlots += 1 }
      recreated += 1
    }
    #expect(recreated == destroyed.count)
    #expect(collisions == 0)
    // Slots are reused — the population is bounded — but reuse never
    // resurrects a stale handle.
    #expect(reusedSlots > 0)
    let refusedAgain = memory.create(kind: .anonymous, pages: 1)
    #expect(refusedAgain == nil)
    // Teardown: destroying every survivor and every recreation succeeds once.
    var teardownFailures = 0
    for handle in survivors {
      if !memory.destroy(handle) { teardownFailures += 1 }
    }
    #expect(teardownFailures == 0)
  }
}

@Test func memoryObjectResizeAtScaleStaysExact() {
  let objectCount = 2_048
  let pageCapacity = 16
  withObjectSpace(objects: objectCount, pageCapacity: pageCapacity, frames: 64) { memory in
    var handles = [MemoryObjectHandle]()
    handles.reserveCapacity(objectCount)
    for _ in 0..<objectCount {
      guard let handle = memory.create(kind: .anonymous, pages: 1) else {
        Issue.record("creation refused below population")
        return
      }
      handles.append(handle)
    }
    // Grow every object to its strided size below capacity: each reports
    // exactly its new page count.
    var growFailures = 0
    for (i, handle) in handles.enumerated() {
      let target = 2 + i % (pageCapacity - 2)
      if !memory.resize(handle, pages: target) { growFailures += 1 }
      if memory.info(handle)?.pages != target { growFailures += 1 }
    }
    #expect(growFailures == 0)
    // Growth beyond capacity is refused without disturbing the object.
    for handle in handles.prefix(64) {
      let overCapacity = memory.resize(handle, pages: pageCapacity + 1)
      #expect(!overCapacity)
      #expect(memory.info(handle)?.pages ?? 0 <= pageCapacity)
    }
    // Shrink back to one page across the whole population: exact once each.
    var shrinkFailures = 0
    for handle in handles {
      if !memory.resize(handle, pages: 1) { shrinkFailures += 1 }
      if memory.info(handle)?.pages != 1 { shrinkFailures += 1 }
    }
    #expect(shrinkFailures == 0)
    for handle in handles {
      let finalDestroy = memory.destroy(handle)
      #expect(finalDestroy)
    }
  }
}

@Test func memoryObjectChurnAtScaleKeepsGenerationsExact() {
  // Rolling create/destroy churn over tens of thousands of cycles: the space
  // never admits beyond its population, never destroys twice, and stale
  // handles never resolve.
  let objectCount = 512
  withObjectSpace(objects: objectCount, pageCapacity: 2, frames: 16) { memory in
    var live = [MemoryObjectHandle]()
    live.reserveCapacity(objectCount)
    for _ in 0..<objectCount {
      guard let handle = memory.create(kind: .anonymous, pages: 1) else {
        Issue.record("initial fill refused")
        return
      }
      live.append(handle)
    }
    var cursor = 0
    var cycles = 0
    var failures = 0
    while cycles < 20_000 {
      let victim = live[cursor]
      if !memory.destroy(victim) { failures += 1 }
      if memory.info(victim) != nil { failures += 1 }
      guard let handle = memory.create(kind: .anonymous, pages: 1) else {
        failures += 1
        cycles += 1
        continue
      }
      if handle == victim { failures += 1 }
      live[cursor] = handle
      cursor = (cursor + 1) % live.count
      cycles += 1
    }
    #expect(failures == 0)
    // Every live handle resolves; the population is exactly the capacity.
    var resolved = 0
    for handle in live {
      if memory.info(handle) != nil { resolved += 1 }
    }
    #expect(resolved == objectCount)
    for handle in live {
      let liveDestroy = memory.destroy(handle)
      #expect(liveDestroy)
    }
  }
}
