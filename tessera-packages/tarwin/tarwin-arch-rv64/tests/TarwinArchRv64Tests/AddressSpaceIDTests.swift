import KCore
import TarwinArchRv64
import Testing

/// One CPU's record over heap storage.
private func withProcessor(capacity: Int = 256, _ body: (inout RvProcessorASIDs) -> Void) {
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
  defer { storage.deallocate() }
  guard var processor = RvProcessorASIDs(storage: storage, capacity: capacity) else {
    Issue.record("record refused its own storage size")
    return
  }
  body(&processor)
}

@Test func aRecordNeedsStorageForEveryASID() {
  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 255)
  defer { short.deallocate() }
  let made = RvProcessorASIDs(storage: short, capacity: 256) != nil
  let none = RvProcessorASIDs(storage: short, capacity: 1) != nil
  let fits = RvProcessorASIDs(storage: short, capacity: 128) != nil
  #expect(!made)
  #expect(!none)
  #expect(fits)
}

@Test func cachedTranslationsAreKeptOnlyWhileTheEpochIsTheOneSeen() {
  withProcessor { processor in
    let epoch = RvTranslationEpoch()
    // First installation on this CPU: nothing is known about the ASID.
    do { let held = processor.enter(identifier: 7, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(!held) }
    // Switching back with no edit in between keeps what was cached.
    do { let held = processor.enter(identifier: 7, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(held) }
    // An edit this CPU was not sent makes the next installation drop them,
    // once.
    let edited = epoch.advance()
    #expect(edited != 0 && edited == epoch.current())
    do { let held = processor.enter(identifier: 7, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(!held) }
    do { let held = processor.enter(identifier: 7, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(held) }
  }
}

@Test func anEditInOneAddressSpaceDoesNotFlushAnother() {
  withProcessor { processor in
    let first = RvTranslationEpoch()
    let second = RvTranslationEpoch()
    _ = processor.enter(identifier: 1, generation: 1, flushedAll: false, epoch: first.current())
    _ = processor.enter(identifier: 2, generation: 1, flushedAll: false, epoch: second.current())
    _ = first.advance()
    do { let held = processor.enter(identifier: 2, generation: 1, flushedAll: false, epoch: second.current()); #expect(held) }
    do { let held = processor.enter(identifier: 1, generation: 1, flushedAll: false, epoch: first.current()); #expect(!held) }
  }
}

@Test func anAcknowledgedInvalidationKeepsTheASIDAndASkippedOneDoesNot() {
  withProcessor { processor in
    let epoch = RvTranslationEpoch()
    _ = processor.enter(identifier: 9, generation: 1, flushedAll: false, epoch: epoch.current())
    // This CPU was sent the edit and invalidated for it.
    let first = epoch.advance()
    processor.acknowledge(identifier: 9, generation: 1, epoch: first)
    do { let held = processor.enter(identifier: 9, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(held) }

    // Two edits; only the later one is acknowledged here, so the earlier
    // one may still be cached.
    _ = epoch.advance()
    let later = epoch.advance()
    processor.acknowledge(identifier: 9, generation: 1, epoch: later)
    do { let held = processor.enter(identifier: 9, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(!held) }

    // An acknowledgment for an identifier of another generation names
    // another address space and changes nothing.
    let next = epoch.advance()
    processor.acknowledge(identifier: 9, generation: 2, epoch: next)
    do { let held = processor.enter(identifier: 9, generation: 1, flushedAll: false, epoch: epoch.current()); #expect(!held) }
  }
}

@Test func aNewGenerationForgetsEveryASID() {
  withProcessor { processor in
    let old = RvTranslationEpoch()
    let new = RvTranslationEpoch()
    _ = processor.enter(identifier: 3, generation: 1, flushedAll: false, epoch: old.current())
    _ = processor.enter(identifier: 4, generation: 1, flushedAll: false, epoch: old.current())
    // The CPU's first switch of generation 2 follows a flush of every ASID,
    // so what it installs is clean; ASID 4 now names another address space
    // whose epoch happens to be equal, and must not be kept.
    do { let held = processor.enter(identifier: 3, generation: 2, flushedAll: true, epoch: new.current()); #expect(held) }
    let generation = processor.generation
    let seen = processor.lastSeen(identifier: 4)
    #expect(generation == 2)
    #expect(seen == nil)
    do { let held = processor.enter(identifier: 4, generation: 2, flushedAll: false, epoch: new.current()); #expect(!held) }
    // A generation change the record was not told the flush for keeps
    // nothing either.
    do { let held = processor.enter(identifier: 3, generation: 3, flushedAll: false, epoch: new.current()); #expect(!held) }
  }
}

@Test func theAllocatorAndTheRecordTogetherNeverKeepAnotherAddressSpacesTranslations() {
  // A small identifier space so generations turn over: the model TLB holds,
  // per ASID, which address space's translations are cached. Keeping is
  // legal only when the ASID holds this address space's translations of its
  // current epoch.
  let capacity = 8
  let spaces = 40
  let bits = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: ContextIDGenerations.bitmapWords(capacity: capacity))
  let states = UnsafeMutablePointer<ContextIDProcessorState>.allocate(capacity: 1)
  let contexts = UnsafeMutablePointer<KernelContextID>.allocate(capacity: spaces)
  let epochs = UnsafeMutablePointer<RvTranslationEpoch>.allocate(capacity: spaces)
  defer { bits.deallocate(); states.deallocate(); contexts.deallocate(); epochs.deallocate() }
  states.initialize(to: ContextIDProcessorState())
  for index in 0..<spaces {
    (contexts + index).initialize(to: KernelContextID())
    (epochs + index).initialize(to: RvTranslationEpoch())
  }
  guard
    let allocator = ContextIDGenerations(
      bits: bits, processors: states, processorCount: 1, capacity: capacity, firstIdentifier: 1)
  else {
    Issue.record("allocator")
    return
  }
  withProcessor(capacity: capacity) { processor in
    var cached = [(space: Int, epoch: UInt64)?](repeating: nil, count: capacity)
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    var kept = 0
    for step in 0..<4000 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      let space = Int(state >> 33) % (step % 3 == 0 ? spaces : 5)
      if state & 0x30 == 0 { _ = (epochs + space).pointee.advance() }
      let assignment = allocator.assign((contexts + space).pointee, cpu: 0, pause: {})
      if assignment.flushLocal { cached = [(space: Int, epoch: UInt64)?](repeating: nil, count: capacity) }
      let epoch = (epochs + space).pointee.current()
      let keep = processor.enter(
        identifier: assignment.identifier, generation: assignment.generation,
        flushedAll: assignment.flushLocal, epoch: epoch)
      let slot = Int(assignment.identifier)
      if keep {
        kept += 1
        if let holds = cached[slot] {
          #expect(holds.space == space && holds.epoch == epoch)
        }
      }
      cached[slot] = (space, epoch)
    }
    // The point of ASIDs: most switches among a few address spaces keep
    // their translations.
    #expect(kept > 1000)
  }
}

@Test func theASIDWidthIsWhatSatpKeptOfAnAllOnesField() {
  let mode: UInt64 = 9 << 60
  let root: UInt64 = 0x80400
  #expect(rvASIDBits(satpReadBack: mode | root) == 0)
  #expect(rvASIDBits(satpReadBack: mode | (0xffff << 44) | root) == 16)
  #expect(rvASIDBits(satpReadBack: mode | (0x1ff << 44) | root) == 9)
  #expect(rvASIDBits(satpReadBack: mode | (0x1 << 44) | root) == 1)
  // Bits that are not the low ones are not an ASID width.
  #expect(rvASIDBits(satpReadBack: mode | (0xff00 << 44) | root) == 0)
  #expect(rvASIDBits(satpReadBack: mode | (0x5 << 44) | root) == 0)
}

@Test func aMachineWithoutASIDBitsHasNoAllocatorCapacity() {
  #expect(rvASIDCapacity(bits: 0) == nil)
  #expect(rvASIDCapacity(bits: 17) == nil)
  // Every identifier of the width fits in the capacity, and the widest
  // capacity is one the allocator and the record accept.
  for bits in UInt8(1)...16 {
    guard let capacity = rvASIDCapacity(bits: bits) else {
      Issue.record("no capacity for \(bits) bits")
      continue
    }
    #expect(capacity - 1 == Int(Rv64Satp.asidMask >> UInt64(16 - bits)))
  }
}
