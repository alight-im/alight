import Testing

@testable import TarwinArchRv64

private func rvInitialTestTranslation(rootPhysical: UInt64 = 0x100000) -> RvUserTranslation? {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this test backing for its lifetime; tests leak it
  // deliberately rather than risking deallocation while the noncopyable walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: rootPhysical) else { return nil }
  guard tables.insert(virtual: 0x1_0000_0000, physical: 0x200000, write: false, execute: true),
    tables.insert(virtual: 0x1_0000_8000, physical: 0x201000, write: true, execute: false),
    tables.insert(virtual: 0x1_0002_0000, physical: 0x202000, write: true, execute: false),
    tables.insert(virtual: 0x1_0002_1000, physical: 0x203000, write: true, execute: false)
  else { return nil }
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: 0x1_0004_0000 + UInt64(page) * 4096,
        physical: 0x300000 + UInt64(page) * 4096)
    else { return nil }
  }
  return tables
}

@Test func userShadowStackLeafUsesTheZicfissWriteOnlyEncoding() {
  let leaf = rvUserShadowStackPage(0x300000)
  #expect(leaf & 1 != 0)  // valid
  #expect(leaf & 2 == 0)  // R=0
  #expect(leaf & 4 != 0)  // W=1
  #expect(leaf & 8 == 0)  // X=0
  #expect(leaf & 16 != 0)  // user
  #expect(rvUserShadowStackPage(0x300001) == 0)
}

@Test func supervisorShadowStackLeafUsesThePrivilegedZicfissEncoding() {
  let leaf = rvSupervisorShadowStackPage(0x300000)
  #expect(leaf != 0)
  #expect(leaf & 1 != 0)  // valid
  #expect(leaf & 2 == 0)  // R=0
  #expect(leaf & 4 != 0)  // W=1: shadow-stack memory
  #expect(leaf & 8 == 0)  // X=0
  #expect(leaf & 16 == 0) // supervisor only
  // Published complete like every kernel leaf: a push never depends on the
  // hart updating accessed and dirty.
  #expect(leaf & 64 != 0)
  #expect(leaf & 128 != 0)
  #expect((leaf >> 61) & 3 == 0)  // PBMT=PMA
  #expect(rvSupervisorShadowStackPage(0x300001) == 0)
  #expect(rvSupervisorShadowStackPage(0) == 0)
}

@Test func initialSupervisorShadowStackPointerNamesTheFinalWordOfAKernelRange() {
  let base = rvKernelHalfBase(sv57: false)
  let shadow = (base + 0x8000)..<(base + 0x9000)
  #expect(rvInitialSupervisorShadowStackPointer(shadow: shadow, sv57: false) == shadow.upperBound - 8)
  #expect(
    rvInitialSupervisorShadowStackPointer(
      shadow: (base + 0x8001)..<(base + 0x9001), sv57: false) == nil)
  #expect(
    rvInitialSupervisorShadowStackPointer(
      shadow: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000), sv57: false) == nil)
}

@Test func perCPUControlInitializationPublishesExactTrapEntryFacts() {
  let bytes = Rv64PerCPULayout.minimumSize
  let raw = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: Rv64PerCPULayout.alignment)
  defer { raw.deallocate() }
  raw.initializeMemory(as: UInt64.self, repeating: UInt64.max, count: bytes / 8)
  let words = UnsafeMutableBufferPointer(
    start: raw.assumingMemoryBound(to: UInt64.self), count: bytes / 8)
  let stackTop = UInt64(0xffff_8000_0001_0000)
  let kernelSSP = UInt64(0xffff_8000_0002_0ff8)
  #expect(initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: stackTop, kernelSSP: kernelSSP))
  #expect(words[Rv64PerCPULayout.exceptionStackTop / 8] == stackTop)
  #expect(words[Rv64PerCPULayout.exceptionNesting / 8] == 0)
  for offset in [
    Rv64PerCPULayout.entryT6, Rv64PerCPULayout.entrySP, Rv64PerCPULayout.userTP,
    Rv64PerCPULayout.entryT4, Rv64PerCPULayout.entryT5, Rv64PerCPULayout.entryUserSSP,
    // No thread work is owed and no thread stack is published until the
    // composition says so.
    Rv64PerCPULayout.threadWork, Rv64PerCPULayout.threadStackTop,
  ] {
    #expect(words[offset / 8] == 0)
  }
  #expect(words[Rv64PerCPULayout.kernelSSP / 8] == kernelSSP)
  // The default boot-hart dense processor is explicit evidence in the block,
  // and native-probe publication begins absent rather than inheriting stale
  // bytes from prior ownership of the pinned allocation.
  #expect(words[Rv64PerCPULayout.processor / 8] == 0)
  #expect(words[Rv64PerCPULayout.probeFrameTable / 8] == 0)
  #expect(words[Rv64PerCPULayout.probeFrameSlots / 8] == 0)
  #expect(words[Rv64PerCPULayout.probeFrameSlot / 8] == 0)
  #expect(initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: stackTop, kernelSSP: kernelSSP, processor: 113))
  #expect(words[Rv64PerCPULayout.processor / 8] == 113)
  #expect(!initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: stackTop, kernelSSP: kernelSSP,
    processor: RvLogicalProcessor.limit))
  // Refusal is prevalidation, not a partially published control block.
  #expect(words[Rv64PerCPULayout.exceptionStackTop / 8] == stackTop)
  #expect(words[Rv64PerCPULayout.kernelSSP / 8] == kernelSSP)
  #expect(words[Rv64PerCPULayout.processor / 8] == 113)
  #expect(!initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: stackTop + 8, kernelSSP: kernelSSP))
  #expect(!initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: stackTop, kernelSSP: kernelSSP + 4))
  #expect(!initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: 4096, kernelSSP: kernelSSP))
  // A block that ends before the last word the trap path reads.
  let short = UnsafeMutableBufferPointer(start: words.baseAddress, count: bytes / 8 - 1)
  #expect(!initializeRv64PerCPUControlBlock(
    short, exceptionStackTop: stackTop, kernelSSP: kernelSSP))
}

@Test func kernelFloatingPointStorageFollowsTheMachineVectorWidth() {
  for vlenb in [16 as UInt64, 32, 64] {
    #expect(Rv64KernelFloatingPointLayout.size(vlenb: vlenb)
      == Rv64KernelFloatingPointLayout.fixedHeaderBytes + Int(32 * vlenb))
    let size = Rv64KernelFloatingPointLayout.size(vlenb: vlenb)!
    #expect(Rv64KernelFloatingPointLayout.validStorage(
      address: 0x20000, count: size, vlenb: vlenb))
    #expect(Rv64KernelFloatingPointLayout.validStorage(
      address: 0x20000, count: size + 4096, vlenb: vlenb))
    #expect(!Rv64KernelFloatingPointLayout.validStorage(
      address: 0x20020, count: size, vlenb: vlenb))
    #expect(!Rv64KernelFloatingPointLayout.validStorage(
      address: 0x20000, count: size - 1, vlenb: vlenb))
    #expect(!Rv64KernelFloatingPointLayout.validStorage(
      address: 0, count: size, vlenb: vlenb))
  }
  #expect(Rv64KernelFloatingPointLayout.size(vlenb: 0) == nil)
  #expect(Rv64KernelFloatingPointLayout.size(vlenb: 24) == nil)
}

@Test func kernelStackAndPerCPUAllocationShapesAreTheArchitectureContract() {
  guard let allocation = rvKernelStackAllocation(shadowBytes: 8192) else {
    Issue.record("valid rv64 stack allocation rejected")
    return
  }
  #expect(allocation.guardBytes == 4096)
  #expect(allocation.stackBytes == UInt64(Rv64KernelStack.bytes))
  #expect(allocation.shadowBytes == 8192)
  #expect(allocation.total == 4096 + UInt64(Rv64KernelStack.bytes) + 8192)
  #expect(rvKernelStackAllocation(guardBytes: 8192, shadowBytes: 4096) == nil)
  #expect(rvKernelStackAllocation(stackBytes: 4096, shadowBytes: 4096) == nil)
  #expect(rvKernelStackAllocation(shadowBytes: 2048) == nil)
  #expect(rvKernelStackAllocation(shadowBytes: 4097) == nil)
  #expect(Rv64PerCPULayout.validBlock(address: 0x1000, count: Rv64PerCPULayout.minimumSize))
  #expect(!Rv64PerCPULayout.validBlock(address: 0x1008, count: Rv64PerCPULayout.minimumSize))
  #expect(!Rv64PerCPULayout.validBlock(address: 0x1000, count: Rv64PerCPULayout.minimumSize - 1))
}

@Test func initialControlStackValidatesExactShadowPagesAndGuards() {
  guard let tables = rvInitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
  let control = RvInitialControlStack(
    tables: tables, shadow: shadow, physical: 0x300000, stackBytes: 128 * 1024)
  #expect(control != nil)
  #expect(control?.pointer == shadow.upperBound)
  #expect(control?.root == tables.physicalRoot)
}

@Test func initialControlStackAdmitsExactFragmentedPhysicalBacking() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }
  let shadowBase = UInt64(0x1_0004_0000)
  let physicalPages: [UInt64] = [0x700000, 0x790000, 0x701000, 0x780000]
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: shadowBase + UInt64(page) * 4096,
        physical: physicalPages[page])
    else {
      Issue.record("shadow-stack construction failed")
      return
    }
  }

  let shadow = shadowBase..<(shadowBase + 4 * 4096)
  let control = physicalPages.withUnsafeBufferPointer { pages in
    RvInitialControlStack(
      tables: tables, shadow: shadow, physicalPages: pages, stackBytes: 128 * 1024)
  }
  #expect(control != nil)
  #expect(control?.pointer == shadow.upperBound)
  #expect(control?.root == tables.physicalRoot)

  // The list is exact backing evidence in virtual-page order, not a bag of
  // pages: the same four pages in another order do not describe these leaves.
  let reordered: [UInt64] = [physicalPages[1], physicalPages[0], physicalPages[2], physicalPages[3]]
  #expect(reordered.withUnsafeBufferPointer { pages in
    RvInitialControlStack(
      tables: tables, shadow: shadow, physicalPages: pages, stackBytes: 128 * 1024)
  } == nil)
  #expect(Array(physicalPages.dropFirst()).withUnsafeBufferPointer { pages in
    RvInitialControlStack(
      tables: tables, shadow: shadow, physicalPages: pages, stackBytes: 128 * 1024)
  } == nil)
  let misaligned: [UInt64] = [0x700000, 0x790000, 0x701001, 0x780000]
  #expect(misaligned.withUnsafeBufferPointer { pages in
    RvInitialControlStack(
      tables: tables, shadow: shadow, physicalPages: pages, stackBytes: 128 * 1024)
  } == nil)
}

@Test func initialStateAdmitsAFragmentedShadowBackingProof() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }
  let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
  let shadowBase = UInt64(0x1_0004_0000)
  let physicalPages: [UInt64] = [0x700000, 0x790000, 0x701000, 0x780000]
  guard
    tables.insert(virtual: 0x1_0000_0000, physical: 0x200000, write: false, execute: true),
    tables.insert(virtual: 0x1_0000_8000, physical: 0x201000, write: true, execute: false),
    tables.insert(virtual: stack.lowerBound, physical: 0x202000, write: true, execute: false),
    tables.insert(virtual: stack.lowerBound + 4096, physical: 0x203000, write: true, execute: false)
  else {
    Issue.record("ordinary first-thread construction failed")
    return
  }
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: shadowBase + UInt64(page) * 4096,
        physical: physicalPages[page])
    else {
      Issue.record("shadow-stack construction failed")
      return
    }
  }
  let shadow = shadowBase..<(shadowBase + 4 * 4096)
  guard
    let control = physicalPages.withUnsafeBufferPointer({ pages in
      RvInitialControlStack(
        tables: tables, shadow: shadow, physicalPages: pages,
        stackBytes: stack.upperBound - stack.lowerBound)
    })
  else {
    Issue.record("fragmented control-stack proof rejected")
    return
  }
  #expect(RvInitialState(
    tables: tables, entry: 0x1_0000_0100,
    imageRX: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000),
    bootstrapChannel: 1, stack: stack, tcb: 0x1_0000_8040,
    controlStack: control) != nil)
}

@Test func initialStateSerializesAnSRETFrame() {
  guard let tables = rvInitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let entry = UInt64(0x1_0000_0100)
  let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
  let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
  guard
    let control = RvInitialControlStack(
      tables: tables, shadow: shadow, physical: 0x300000, stackBytes: stack.upperBound - stack.lowerBound),
    let state = RvInitialState(
      tables: tables, entry: entry, imageRX: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000),
      bootstrapChannel: 0x1234_5678_9abc_def0, stack: stack, tcb: 0x1_0000_8040,
      controlStack: control)
  else {
    Issue.record("initial state rejected valid input")
    return
  }
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment)
  defer { storage.deallocate() }
  #expect(state.writeTrapFrame(into: storage))
  func word(_ offset: Int) -> UInt64 {
    storage.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
  }
  #expect(word(Rv64TrapLayout.sepc) == entry)
  #expect(word(Rv64TrapLayout.sp) == stack.upperBound)
  #expect(word(Rv64TrapLayout.tp) == 0x1_0000_8040)
  #expect(word(Rv64TrapLayout.a0) == 0x1234_5678_9abc_def0)
  #expect(word(Rv64TrapLayout.userSSP) == control.pointer)
  #expect(word(Rv64TrapLayout.fromUser) == 1)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.spp == 0)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.spie != 0)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.fsMask == Rv64SStatus.fsInitial)
  #expect(word(Rv64TrapLayout.sstatus) & Rv64SStatus.vectorMask == Rv64SStatus.vectorInitial)
  #expect(word(Rv64TrapLayout.sstatus) & (3 << 32) == Rv64SStatus.uxl64)
}

@Test func initialStateAcceptsTransparentLargePageBacking() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }
  let entryBase = UInt64(0x1_0000_0000)
  // Leave one unmapped large-page slot after the executable leaf: the
  // mandatory stack guard must stay unmapped even though large translations
  // cover their whole naturally aligned slots.
  let stackBase = UInt64(0x1_0040_0000)
  let tcbBase = UInt64(0x1_0080_0000)
  let shadowBase = UInt64(0x1_00c0_0000)
  guard
    tables.insertLarge(
      virtual: entryBase, physical: 0x200000, write: false, execute: true,
      level: .page2MiB),
    tables.insertLarge(
      virtual: stackBase, physical: 0x400000, write: true, execute: false,
      level: .page2MiB),
    tables.insertLarge(
      virtual: tcbBase, physical: 0x600000, write: true, execute: false,
      level: .page2MiB)
  else {
    Issue.record("large-page construction failed")
    return
  }
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: shadowBase + UInt64(page) * 4096,
        physical: 0x800000 + UInt64(page) * 4096)
    else {
      Issue.record("shadow-stack construction failed")
      return
    }
  }

  let stack = stackBase..<(stackBase + 8192)
  let shadow = shadowBase..<(shadowBase + 4 * 4096)
  guard
    let control = RvInitialControlStack(
      tables: tables, shadow: shadow, physical: 0x800000,
      stackBytes: stack.upperBound - stack.lowerBound)
  else {
    Issue.record("control-stack proof rejected valid input")
    return
  }
  #expect(RvInitialState(
    tables: tables, entry: entryBase + 0x100,
    imageRX: entryBase..<(entryBase + 4096), bootstrapChannel: 1,
    stack: stack, tcb: tcbBase + 0x40, controlStack: control) != nil)
}

@Test func initialStateAcceptsAOneGiBLeafBehindTheCommittedStack() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }
  let entryBase = UInt64(0x1_0000_0000)
  let tcbBase = UInt64(0x1_0000_8000)
  let stackBase = UInt64(0x2_0000_0000)
  let shadowBase = UInt64(0x1_0004_0000)
  guard
    tables.insert(virtual: entryBase, physical: 0x200000, write: false, execute: true),
    tables.insert(virtual: tcbBase, physical: 0x201000, write: true, execute: false),
    tables.insertLarge(
      virtual: stackBase, physical: 0x4000_0000, write: true, execute: false,
      level: .page1GiB)
  else {
    Issue.record("translation construction failed")
    return
  }
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: shadowBase + UInt64(page) * 4096,
        physical: 0x300000 + UInt64(page) * 4096)
    else {
      Issue.record("shadow-stack construction failed")
      return
    }
  }

  let stack = stackBase..<(stackBase + 8192)
  let shadow = shadowBase..<(shadowBase + 4 * 4096)
  guard
    let control = RvInitialControlStack(
      tables: tables, shadow: shadow, physical: 0x300000,
      stackBytes: stack.upperBound - stack.lowerBound)
  else {
    Issue.record("control-stack proof rejected valid input")
    return
  }
  #expect(RvInitialState(
    tables: tables, entry: entryBase + 0x100,
    imageRX: entryBase..<(entryBase + 4096), bootstrapChannel: 1,
    stack: stack, tcb: tcbBase + 0x40, controlStack: control) != nil)
}

@Test func initialStateStillEnforcesRightsThroughALargeLeaf() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }
  let entryBase = UInt64(0x1_0000_0000)
  // Leave one unmapped large-page slot after the executable leaf: the
  // mandatory stack guard must stay unmapped even though large translations
  // cover their whole naturally aligned slots.
  let stackBase = UInt64(0x1_0040_0000)
  let tcbBase = UInt64(0x1_0080_0000)
  let shadowBase = UInt64(0x1_00c0_0000)
  guard
    tables.insertLarge(
      virtual: entryBase, physical: 0x200000, write: false, execute: true,
      level: .page2MiB),
    // A read-only large leaf is memory, but it is not a committed writable
    // user stack however naturally aligned and contiguous it is.
    tables.insertLarge(
      virtual: stackBase, physical: 0x400000, write: false, execute: false,
      level: .page2MiB),
    tables.insertLarge(
      virtual: tcbBase, physical: 0x600000, write: true, execute: false,
      level: .page2MiB)
  else {
    Issue.record("large-page construction failed")
    return
  }
  for page in 0..<4 {
    guard
      tables.insertShadow(
        virtual: shadowBase + UInt64(page) * 4096,
        physical: 0x800000 + UInt64(page) * 4096)
    else {
      Issue.record("shadow-stack construction failed")
      return
    }
  }

  let stack = stackBase..<(stackBase + 8192)
  let shadow = shadowBase..<(shadowBase + 4 * 4096)
  guard
    let control = RvInitialControlStack(
      tables: tables, shadow: shadow, physical: 0x800000,
      stackBytes: stack.upperBound - stack.lowerBound)
  else {
    Issue.record("control-stack proof rejected valid input")
    return
  }
  #expect(RvInitialState(
    tables: tables, entry: entryBase + 0x100,
    imageRX: entryBase..<(entryBase + 4096), bootstrapChannel: 1,
    stack: stack, tcb: tcbBase + 0x40, controlStack: control) == nil)
}

@Test func initialStateRejectsAShadowProofForAnotherThreadSize() {
  guard let tables = rvInitialTestTranslation() else {
    Issue.record("translation construction failed")
    return
  }
  let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
  let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
  // Both 8 KiB and 64 KiB ordinary stacks have the 16 KiB minimum shadow
  // allocation, so the extent alone cannot distinguish the two proofs.
  guard
    let control = RvInitialControlStack(
      tables: tables, shadow: shadow, physical: 0x300000, stackBytes: 64 * 1024)
  else {
    Issue.record("control-stack proof rejected valid input")
    return
  }
  #expect(RvInitialState(
    tables: tables, entry: 0x1_0000_0100,
    imageRX: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000),
    bootstrapChannel: 1, stack: stack, tcb: 0x1_0000_8040,
    controlStack: control) == nil)
}

@Test func initialStateRejectsAShadowProofFromAnotherRoot() {
  guard let tables = rvInitialTestTranslation(rootPhysical: 0x100000) else {
    Issue.record("translation construction failed")
    return
  }
  guard let otherTables = rvInitialTestTranslation(rootPhysical: 0x400000) else {
    Issue.record("other translation construction failed")
    return
  }
  let stack = UInt64(0x1_0002_0000)..<UInt64(0x1_0002_2000)
  let shadow = UInt64(0x1_0004_0000)..<UInt64(0x1_0004_4000)
  guard
    let control = RvInitialControlStack(
      tables: otherTables, shadow: shadow, physical: 0x300000,
      stackBytes: stack.upperBound - stack.lowerBound)
  else {
    Issue.record("control-stack proof rejected valid input")
    return
  }
  #expect(control.root != tables.physicalRoot)
  #expect(RvInitialState(
    tables: tables, entry: 0x1_0000_0100,
    imageRX: UInt64(0x1_0000_0000)..<UInt64(0x1_0000_1000),
    bootstrapChannel: 1, stack: stack, tcb: 0x1_0000_8040,
    controlStack: control) == nil)
}

@Test func initialStateRejectsLargeLeafInUserStackGuard() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }

  let stackLower = UInt64(0x1_0020_0000)
  let largeBase = stackLower - 2 * 1024 * 1024
  let insertedLarge = tables.insertLarge(
    virtual: largeBase, physical: 0x200000, write: true, execute: false,
    level: .page2MiB)
  let insertedEntry = tables.insert(
    virtual: 0x1_0040_0000, physical: 0x500000, write: false, execute: true)
  let insertedStack0 = tables.insert(
    virtual: stackLower, physical: 0x400000, write: true, execute: false)
  let insertedStack1 = tables.insert(
    virtual: stackLower + 4096, physical: 0x401000, write: true, execute: false)
  let insertedTCB = tables.insert(
    virtual: 0x1_0060_0000, physical: 0x510000, write: true, execute: false)
  var insertedShadow = true
  for page in 0..<4 {
    insertedShadow = insertedShadow && tables.insertShadow(
      virtual: 0x1_0080_0000 + UInt64(page) * 4096,
      physical: 0x520000 + UInt64(page) * 4096)
  }
  #expect(insertedLarge && insertedEntry && insertedStack0 && insertedStack1 && insertedTCB && insertedShadow)
  let shadow = UInt64(0x1_0080_0000)..<UInt64(0x1_0080_4000)
  guard
    let control = RvInitialControlStack(
      tables: tables, shadow: shadow, physical: 0x520000, stackBytes: 8192)
  else {
    Issue.record("control-stack proof rejected valid input")
    return
  }

  // The entire 64 KiB guard lies at the end of the transparent 2 MiB leaf,
  // while the usable stack begins in the following large-page slot.
  #expect(RvInitialState(
    tables: tables, entry: 0x1_0040_0100,
    imageRX: UInt64(0x1_0040_0000)..<UInt64(0x1_0040_1000),
    bootstrapChannel: 1, stack: stackLower..<(stackLower + 8192),
    tcb: 0x1_0060_0040, controlStack: control) == nil)
}

@Test func initialControlStackRejectsLargeLeafAtUpperGuard() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 4096, alignment: 4096)
  // The translation consumes this backing for its lifetime; the test leaks it
  // deliberately rather than risking deallocation while the walk view exists.
  guard var tables = RvUserTranslation(backing: storage, physical: 0x100000)
  else {
    Issue.record("translation construction failed")
    return
  }

  let shadowUpper = UInt64(0x1_0020_0000)
  let shadowLower = shadowUpper - 16 * 4096
  let insertedLarge = tables.insertLarge(
    virtual: shadowUpper, physical: 0x600000, write: true, execute: false,
    level: .page2MiB)
  #expect(insertedLarge)
  for page in 0..<4 {
    let inserted = tables.insertShadow(
      virtual: shadowLower + UInt64(page) * 4096,
      physical: 0x300000 + UInt64(page) * 4096)
    #expect(inserted)
  }

  // The large leaf starts exactly at the first guard page above the shadow
  // stack; it does not overlap the four exact shadow leaves themselves.
  #expect(RvInitialControlStack(
    tables: tables, shadow: shadowLower..<shadowUpper, physical: 0x300000,
    stackBytes: 128 * 1024) == nil)
}
