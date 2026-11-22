@testable import TarwinMM
import Testing

/// One address space over one object space, with every backing provider the
/// fault entry needs. `frames` is the number of physical frames; `pager`
/// decides what a file fault's pin returns.
private final class FaultWorld {
  let architecture: MemoryArchitecture
  let pageSize: Int
  let objects: UnsafeMutableBufferPointer<MemoryObjectRecord>
  let entries: UnsafeMutableBufferPointer<MemoryObjectPage>
  let pages: UnsafeMutableBufferPointer<MemoryPageSlot>
  let bytes: UnsafeMutableRawBufferPointer
  let memoryIndex: UnsafeMutablePointer<MemoryObjectSpaceIndex>
  let mappings: UnsafeMutableBufferPointer<MappingRecord>
  let reservations: UnsafeMutableBufferPointer<ReservationRecord>
  let addressIndex: UnsafeMutablePointer<UserAddressSpaceIndex>
  let poolBytes: UnsafeMutableBufferPointer<UInt8>
  let poolSlots: UnsafeMutableBufferPointer<CompressedSlot>
  let swapSlots: UnsafeMutableBufferPointer<SwapSlot>
  let keyBytes: UnsafeMutableBufferPointer<UInt8>
  let scratch: UnsafeMutableBufferPointer<UInt8>
  let secondScratch: UnsafeMutableBufferPointer<UInt8>
  let nonce: UnsafeMutableBufferPointer<UInt8>
  var pagerFails = false

  init(
    architecture: MemoryArchitecture, frames: Int, objectCount: Int = 2, pageCapacity: Int,
    mappingCapacity: Int = 8
  ) {
    self.architecture = architecture
    pageSize = architecture == .aarch64 ? 16384 : 4096
    objects = .allocate(capacity: objectCount)
    objects.initialize(repeating: MemoryObjectRecord())
    entries = .allocate(capacity: objectCount * pageCapacity)
    entries.initialize(repeating: MemoryObjectPage())
    pages = .allocate(capacity: frames)
    pages.initialize(repeating: MemoryPageSlot())
    bytes = .allocate(byteCount: frames * pageSize, alignment: pageSize)
    memoryIndex = .allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    mappings = .allocate(capacity: mappingCapacity)
    mappings.initialize(repeating: MappingRecord())
    reservations = .allocate(capacity: 2)
    reservations.initialize(repeating: ReservationRecord())
    addressIndex = .allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    poolBytes = .allocate(capacity: pageSize)
    poolBytes.initialize(repeating: 0)
    poolSlots = .allocate(capacity: 2)
    poolSlots.initialize(repeating: CompressedSlot())
    swapSlots = .allocate(capacity: 1)
    swapSlots.initialize(repeating: SwapSlot())
    keyBytes = .allocate(capacity: 32)
    for i in 0..<32 { keyBytes[i] = UInt8(i + 1) }
    scratch = .allocate(capacity: pageSize + pageSize / 32)
    scratch.initialize(repeating: 0)
    secondScratch = .allocate(capacity: pageSize + pageSize / 32)
    secondScratch.initialize(repeating: 0)
    nonce = .allocate(capacity: 24)
    nonce.initialize(repeating: 0)
    self.pageCapacity = pageCapacity
  }

  let pageCapacity: Int

  deinit {
    objects.deallocate()
    entries.deallocate()
    pages.deallocate()
    bytes.deallocate()
    memoryIndex.deallocate()
    mappings.deallocate()
    reservations.deallocate()
    addressIndex.deallocate()
    poolBytes.deallocate()
    poolSlots.deallocate()
    swapSlots.deallocate()
    keyBytes.deallocate()
    scratch.deallocate()
    secondScratch.deallocate()
    nonce.deallocate()
  }

  func run(_ body: (borrowing MemoryObjectSpace, borrowing UserAddressSpace, Faulter) -> Void) {
    guard
      let memory = MemoryObjectSpace(
        objects: objects, entries: entries, pages: pages, bytes: bytes, index: memoryIndex,
        pageCapacity: pageCapacity, pageSize: pageSize),
      let user = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: addressIndex,
        architecture: architecture, userBits: 47)
    else {
      Issue.record("world")
      return
    }
    body(memory, user, Faulter(world: self))
  }
}

private struct Faulter {
  let world: FaultWorld

  func callAsFunction(
    _ user: borrowing UserAddressSpace, _ memory: borrowing MemoryObjectSpace,
    _ address: UInt64, _ access: PageFaultAccess, origin: PageFaultOrigin = .user,
    cause: PageFaultCause = .translation,
    probes: UnsafeMutablePointer<PageFaultProbeCount>? = nil
  ) -> PageFaultOutcome {
    guard var pool = CompressedSegment(
      identity: 9, storage: world.poolBytes, slots: world.poolSlots),
      let key = BootSwapKey(key: world.keyBytes)
    else {
      Issue.record("providers")
      return .kernelPanic(.kernelAddress)
    }
    var ledger = SwapLedger(slots: world.swapSlots)
    let fails = world.pagerFails
    let frame = UInt64(UInt(bitPattern: world.bytes.baseAddress))
    return user.handlePageFault(
      PageFault(address: address, access: access, origin: origin, cause: cause),
      space: memory, frameScratch: world.scratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: { _ in nil },
      compressedScratch: world.secondScratch, nonceScratch: world.nonce,
      pinFilePage: { _, _, _, _, _ in
        fails ? FilePageLease(token: 0, physical: 0) : FilePageLease(token: 1, physical: frame)
      },
      unpinFilePage: { _, _ in },
      probes: probes)
  }
}

private func published(_ outcome: PageFaultOutcome) -> PageFaultPublication? {
  if case .publish(let publication) = outcome { return publication }
  return nil
}

private let userBase = UInt64(1) << 40

@Test func faultEntryPublishesExactlyTheAccessTheMappingAllows() {
  let world = FaultWorld(architecture: .x64, frames: 4, pageCapacity: 4)
  world.run { memory, user, fault in
    guard let data = memory.create(kind: .anonymous, pages: 2),
      let writableBase = user.map(
        space: memory, object: data, objectOffset: 0, size: 8192, fixedBase: nil,
        dynamicBase: userBase, protection: .readWrite, writeRight: true, executeRight: false),
      let readOnlyBase = user.map(
        space: memory, object: data, objectOffset: 0, size: 4096, fixedBase: nil,
        dynamicBase: userBase + (1 << 30), protection: .read, writeRight: false,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    // A read of an untouched page resolves demand-zero and stays read-only,
    // so the first write still faults.
    let read = published(fault(user, memory, writableBase + 100, .read))
    #expect(read?.pageBase == writableBase && read?.writable == false)
    #expect(read?.object == data && read?.objectPage == 0 && read?.executable == false)
    let write = published(fault(user, memory, writableBase + 4096 + 7, .write, cause: .permission))
    #expect(write?.pageBase == writableBase + 4096 && write?.writable == true)
    #expect(write?.objectPage == 1)

    // The same object through a read-only mapping: reads resolve, writes
    // and instruction fetches are permission exceptions at that address.
    #expect(published(fault(user, memory, readOnlyBase, .read))?.writable == false)
    let denied = fault(user, memory, readOnlyBase + 8, .write, cause: .permission)
    #expect(
      denied == .exception(PageFaultException(kind: .permission, address: readOnlyBase + 8)))
    let fetch = fault(user, memory, writableBase, .execute)
    #expect(fetch == .exception(PageFaultException(kind: .permission, address: writableBase)))
  }
}

@Test func faultEntryNamesUnmappedGuardAndTagFaults() {
  let world = FaultWorld(architecture: .x64, frames: 2, pageCapacity: 2)
  world.run { memory, user, fault in
    guard let stack = memory.create(kind: .anonymous, pages: 2),
      let base = user.map(
        space: memory, object: stack, objectOffset: 0, size: 8192, fixedBase: nil,
        dynamicBase: userBase + (1 << 20), protection: .readWrite, writeRight: true, executeRight: false,
        guardBefore: 4096, guardAfter: 8192)
    else {
      Issue.record("setup")
      return
    }
    // Every byte of each guard reports the guarded mapping; one byte past a
    // guard is plain unmapped memory.
    for address in [base - 1, base - 4096] {
      #expect(
        fault(user, memory, address, .write)
          == .exception(
            PageFaultException(kind: .guardBelow, address: address, guardedMappingBase: base)))
    }
    for address in [base + 8192, base + 8192 + 8191] {
      #expect(
        fault(user, memory, address, .read)
          == .exception(
            PageFaultException(kind: .guardAbove, address: address, guardedMappingBase: base)))
    }
    for address in [base - 4097, base + 16384, UInt64(4096)] {
      #expect(
        fault(user, memory, address, .read)
          == .exception(PageFaultException(kind: .pageNotMapped, address: address)))
    }
    // An address outside the user range is never looked up.
    let high = UInt64(1) << 47
    #expect(
      fault(user, memory, high, .read)
        == .exception(PageFaultException(kind: .pageNotMapped, address: high)))
    // A tag mismatch on a mapped, accessible page is still an exception and
    // resolves nothing.
    #expect(
      fault(user, memory, base, .write, cause: .tagCheck)
        == .exception(PageFaultException(kind: .tagCheck, address: base)))
    #expect(memory.faultBacking(stack, page: 0) == .demandZero)
  }
}

@Test func faultEntrySeparatesKernelCopyFaultsFromKernelBugs() {
  let world = FaultWorld(architecture: .x64, frames: 2, pageCapacity: 2)
  world.run { memory, user, fault in
    guard let data = memory.create(kind: .anonymous, pages: 1),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 4096, fixedBase: nil,
        dynamicBase: userBase, protection: .read, writeRight: false, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    // A copy routine's access resolves like the user's own.
    #expect(published(fault(user, memory, base, .read, origin: .kernelUserCopy)) != nil)
    // What the user could not do, the copy routine cannot either; the
    // failure goes to the routine's fixup, not to an exception channel.
    #expect(
      fault(user, memory, base, .write, origin: .kernelUserCopy, cause: .permission)
        == .copyFault(PageFaultException(kind: .permission, address: base)))
    #expect(
      fault(user, memory, base + 4096, .read, origin: .kernelUserCopy)
        == .copyFault(PageFaultException(kind: .pageNotMapped, address: base + 4096)))
    #expect(
      fault(user, memory, base, .read, origin: .kernelUserCopy, cause: .tagCheck)
        == .copyFault(PageFaultException(kind: .tagCheck, address: base)))
    // Kernel code outside a copy routine never has a fault resolved, even
    // on a page the user could read.
    #expect(
      fault(user, memory, base, .read, origin: .kernel)
        == .kernelPanic(.userAddressOutsideCopy))
    #expect(
      fault(user, memory, base, .execute, origin: .kernelUserCopy)
        == .kernelPanic(.userAddressOutsideCopy))
    #expect(
      fault(user, memory, UInt64.max - 4095, .read, origin: .kernel)
        == .kernelPanic(.kernelAddress))
  }
}

@Test func faultEntryWaitsForMemoryButFailsABrokenBacking() {
  let world = FaultWorld(architecture: .x64, frames: 1, pageCapacity: 2)
  world.run { memory, user, fault in
    guard let data = memory.create(kind: .anonymous, pages: 2),
      let file = memory.create(kind: .file, pages: 1, fileObject: 7, fileSize: 4096),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: 8192, fixedBase: nil,
        dynamicBase: userBase, protection: .readWrite, writeRight: true, executeRight: false),
      let fileBase = user.map(
        space: memory, object: file, objectOffset: 0, size: 4096, fixedBase: nil,
        dynamicBase: userBase + (1 << 30), protection: .read, writeRight: false,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    // The pager refusing the page is a failure while a frame is still free.
    world.pagerFails = true
    #expect(
      fault(user, memory, fileBase, .read)
        == .exception(PageFaultException(kind: .backingFailure, address: fileBase)))

    // The only frame goes to the first page. The second page's fault is
    // then neither resolved nor an exception.
    #expect(published(fault(user, memory, base, .write)) != nil)
    #expect(fault(user, memory, base + 4096, .write) == .waitForMemory)
    #expect(fault(user, memory, base + 4096, .write, origin: .kernelUserCopy) == .waitForMemory)
    // A fault that needs no frame still resolves with none free.
    #expect(published(fault(user, memory, base + 1, .read)) != nil)

    // Once reclamation frees a frame the retried fault resolves.
    let freed = memory.decommit(data, pageRange: 0..<1)
    #expect(freed)
    #expect(published(fault(user, memory, base + 4096, .write))?.writable == true)
  }
}

@Test func faultEntryPromotesWhenTheFaultCompletesAnExtentAtConstantProbeCost() {
  // rv64's smallest transparent large page is 16 base pages. Fill four of
  // them in ascending order inside one aligned mapping.
  let extent = 16
  let extents = 4
  let world = FaultWorld(
    architecture: .rv64, frames: extent * extents, objectCount: 1,
    pageCapacity: extent * extents)
  world.run { memory, user, fault in
    guard let data = memory.create(kind: .anonymous, pages: extent * extents),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(extent * extents * 4096),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    var probes = PageFaultProbeCount()
    var promoted = 0
    var proofsWalked = 0
    for page in 0..<(extent * extents) {
      let outcome = fault(user, memory, base + UInt64(page * 4096), .write, probes: &probes)
      guard let publication = published(outcome) else {
        Issue.record("page \(page)")
        return
      }
      proofsWalked += probes.largePageProofs
      let completes = page % extent == extent - 1
      // Only the fault that fills an extent carries a proof, and only that
      // fault walks one: filling costs nothing extra per page.
      #expect((publication.largePage != nil) == completes)
      #expect(probes.largePageProofs == (completes ? 1 : 0))
      if let proof = publication.largePage {
        promoted += 1
        #expect(proof.kind == .rv64Napot64KiB)
        #expect(proof.base == base + UInt64((page - extent + 1) * 4096))
      }
    }
    #expect(promoted == extents && proofsWalked == extents)

    // A hole reopened in a full extent: a later fault elsewhere in it must
    // not promote, and the fault that refills the hole must.
    let reopened = memory.decommit(data, pageRange: 5..<6)
    #expect(reopened)
    #expect(published(fault(user, memory, base + 9 * 4096, .read))?.largePage == nil)
    #expect(published(fault(user, memory, base + 5 * 4096, .write))?.largePage != nil)
  }
}

@Test func faultClassificationCostFollowsIndexDepthAcrossManyMappings() {
  // Thousands of guarded mappings of one object. Classifying a fault in any
  // one guard, or between mappings, descends the mapping index once: the
  // nodes visited grow with the logarithm of the mapping count, and each
  // answer names the right neighbour.
  var worst = [Int]()
  for count in [64, 4096] {
    let world = FaultWorld(
      architecture: .x64, frames: 1, objectCount: 1, pageCapacity: 1, mappingCapacity: count)
    world.run { memory, user, fault in
      guard let data = memory.create(kind: .anonymous, pages: 1) else {
        Issue.record("setup")
        return
      }
      let stride = UInt64(4 * 4096)
      let first = userBase + stride
      for slot in 0..<count {
        let mapped = user.map(
          space: memory, object: data, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: first + UInt64(slot) * stride, protection: .read,
          writeRight: false, executeRight: false, guardBefore: 4096, guardAfter: 4096)
        guard mapped != nil else {
          Issue.record("map \(slot)")
          return
        }
      }
      var probes = PageFaultProbeCount()
      var deepest = 0
      for slot in 0..<count {
        let base = first + UInt64(slot) * stride
        let below = fault(user, memory, base - 1, .read, probes: &probes)
        deepest = deepest > probes.guardDescentSteps ? deepest : probes.guardDescentSteps
        let above = fault(user, memory, base + 4096, .read, probes: &probes)
        deepest = deepest > probes.guardDescentSteps ? deepest : probes.guardDescentSteps
        let between = fault(user, memory, base + 2 * 4096, .read, probes: &probes)
        deepest = deepest > probes.guardDescentSteps ? deepest : probes.guardDescentSteps
        let correct =
          below
            == .exception(
              PageFaultException(kind: .guardBelow, address: base - 1, guardedMappingBase: base))
          && above
            == .exception(
              PageFaultException(
                kind: .guardAbove, address: base + 4096, guardedMappingBase: base))
          && between
            == .exception(PageFaultException(kind: .pageNotMapped, address: base + 2 * 4096))
        if !correct {
          Issue.record("slot \(slot) of \(count)")
          return
        }
      }
      worst.append(deepest)
    }
  }
  // 64 times the mappings: a scan would visit 64 times the nodes; the index
  // visits a few more levels.
  #expect(worst.count == 2 && worst[1] < worst[0] * 3)
}

// MARK: Frame placement for transparent large pages (§13.2, §14.4)

private func largeExtent(_ architecture: MemoryArchitecture) -> (kind: LargePageKind, pages: Int) {
  let kind: LargePageKind =
    switch architecture {
    case .aarch64: .aarch64Contiguous2MiB
    case .x64: .x64Page2MiB
    case .rv64: .rv64Page2MiB
    }
  let pageSize: UInt64 = architecture == .aarch64 ? 16384 : 4096
  return (kind, Int(largePageSize(architecture, kind: kind) / pageSize))
}

@Test(arguments: [MemoryArchitecture.x64, .aarch64, .rv64])
func faultsIntoAFragmentedPoolStillCompleteALargePage(architecture: MemoryArchitecture) {
  let (kind, extent) = largeExtent(architecture)
  let pageSize = architecture == .aarch64 ? 16384 : 4096
  let world = FaultWorld(
    architecture: architecture, frames: 8 * extent, objectCount: 2, pageCapacity: 3 * extent)
  world.run { memory, user, fault in
    guard let noise = memory.create(kind: .anonymous, pages: 3 * extent),
      let data = memory.create(kind: .anonymous, pages: 2 * extent),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(2 * extent * pageSize),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false),
      base % UInt64(extent * pageSize) == 0
    else {
      Issue.record("setup")
      return
    }
    // Another object has been through the pool first and left every other
    // frame of what it used free, and it keeps allocating between the
    // faults below.
    do { let value = memory.commit(noise, pageRange: 0..<(3 * extent)); #expect(value) }
    for page in stride(from: 0, to: 3 * extent, by: 2) {
      do { let value = memory.decommit(noise, pageRange: page..<(page + 1)); #expect(value) }
    }
    var competitor = 0

    // First extent filled from its last page down, second from its first
    // page up. Each is one large page once its last hole is filled.
    for step in 0..<extent {
      let page = extent - 1 - step
      let outcome = fault(user, memory, base + UInt64(page * pageSize), .write)
      do {
        let competed = memory.commit(noise, pageRange: competitor..<(competitor + 1))
        #expect(competed)
        competitor += 2
      }
      guard let publication = published(outcome) else {
        Issue.record("page \(page)")
        return
      }
      if step == extent - 1 {
        #expect(publication.largePage?.kind == kind && publication.largePage?.base == base)
      } else {
        #expect(publication.largePage?.kind != kind)
      }
    }
    let second = base + UInt64(extent * pageSize)
    var completed: LargePagePromotionProof? = nil
    for page in 0..<extent {
      completed = published(fault(user, memory, second + UInt64(page * pageSize), .write))?
        .largePage
      if page % 3 == 0 {
        let competed = memory.commit(noise, pageRange: competitor..<(competitor + 1))
        #expect(competed)
        competitor += 2
      }
    }
    #expect(completed?.kind == kind && completed?.base == second)

    // A hole punched in a finished extent and refilled after other
    // allocations went by makes the extent whole again.
    do { let value = memory.decommit(data, pageRange: 7..<8); #expect(value) }
    for _ in 0..<2 {
      do {
        let competed = memory.commit(noise, pageRange: competitor..<(competitor + 1))
        #expect(competed)
        competitor += 2
      }
    }
    let refilled = published(fault(user, memory, base + UInt64(7 * pageSize), .write))
    #expect(refilled?.largePage?.kind == kind && refilled?.largePage?.base == base)
  }
}

@Test func twoExtentsFilledInTurnsBothBecomeLargePages() {
  let (kind, extent) = largeExtent(.x64)
  let world = FaultWorld(
    architecture: .x64, frames: 4 * extent, objectCount: 2, pageCapacity: extent)
  world.run { memory, user, fault in
    guard let first = memory.create(kind: .anonymous, pages: extent),
      let second = memory.create(kind: .anonymous, pages: extent),
      let firstBase = user.map(
        space: memory, object: first, objectOffset: 0, size: UInt64(extent * 4096),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false),
      let secondBase = user.map(
        space: memory, object: second, objectOffset: 0, size: UInt64(extent * 4096),
        fixedBase: nil, dynamicBase: userBase + (1 << 30), protection: .readWrite,
        writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    var proofs: [LargePagePromotionProof] = []
    for page in 0..<extent {
      for base in [firstBase, secondBase] {
        if let proof = published(fault(user, memory, base + UInt64(page * 4096), .write))?
          .largePage
        {
          proofs.append(proof)
        }
      }
    }
    #expect(proofs.map(\.base) == [firstBase, secondBase])
    #expect(proofs.allSatisfy { $0.kind == kind })
  }
}

@Test func framesSetAsideForLargePagesAreGivenUpWhenMemoryRunsOut() {
  let (_, extent) = largeExtent(.x64)
  let frames = 2 * extent
  let world = FaultWorld(
    architecture: .x64, frames: frames, objectCount: 3, pageCapacity: frames)
  world.run { memory, user, fault in
    guard let first = memory.create(kind: .anonymous, pages: extent),
      let second = memory.create(kind: .anonymous, pages: extent),
      let filler = memory.create(kind: .anonymous, pages: frames - 2),
      let firstBase = user.map(
        space: memory, object: first, objectOffset: 0, size: UInt64(extent * 4096),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false),
      let secondBase = user.map(
        space: memory, object: second, objectOffset: 0, size: UInt64(extent * 4096),
        fixedBase: nil, dynamicBase: userBase + (1 << 30), protection: .readWrite,
        writeRight: true, executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    // One touched page in each extent sets the rest of both aside, which
    // is every frame there is. They still count as free memory.
    #expect(published(fault(user, memory, firstBase, .write)) != nil)
    #expect(published(fault(user, memory, secondBase + 4096, .write)) != nil)
    do { let value = memory.largePageReservations().count; #expect(value == 2) }
    do { let value = memory.largePageReservations().unusedFrames; #expect(value == frames - 2) }
    do { let value = memory.freeOrdinaryPages(); #expect(value == frames - 2) }

    // An allocation that needs all of it gets all of it.
    do { let value = memory.commit(filler, pageRange: 0..<(frames - 2)); #expect(value) }
    do { let value = memory.freeOrdinaryPages(); #expect(value == 0) }
    do { let value = memory.largePageReservations().count; #expect(value == 0) }
    #expect(fault(user, memory, firstBase + 4096, .write) == .waitForMemory)

    // Nothing was lost: with every page given back the pool is one free
    // block again.
    do { let value = memory.decommit(filler, pageRange: 0..<(frames - 2)); #expect(value) }
    do { let value = memory.decommit(first, pageRange: 0..<1); #expect(value) }
    do { let value = memory.decommit(second, pageRange: 1..<2); #expect(value) }
    do { let value = memory.freeOrdinaryPages(); #expect(value == frames) }
    do { let value = memory.largestFreeOrdinaryOrder(); #expect(value == frames.trailingZeroBitCount) }
  }
}

@Test func anExtentWhoseLastPageIsReleasedReturnsItsFramesWhole() {
  let (_, extent) = largeExtent(.x64)
  let world = FaultWorld(
    architecture: .x64, frames: extent, objectCount: 1, pageCapacity: extent)
  world.run { memory, user, fault in
    guard let data = memory.create(kind: .anonymous, pages: extent),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(extent * 4096),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      Issue.record("setup")
      return
    }
    for page in [3, 200, 4] {
      #expect(published(fault(user, memory, base + UInt64(page * 4096), .write)) != nil)
    }
    do { let value = memory.largePageReservations().count; #expect(value == 1) }
    do { let value = memory.decommit(data, pageRange: 3..<5); #expect(value) }
    do { let value = memory.largePageReservations().count; #expect(value == 1) }
    do { let value = memory.decommit(data, pageRange: 200..<201); #expect(value) }
    do { let value = memory.largePageReservations().count; #expect(value == 0) }
    do { let value = memory.freeOrdinaryPages(); #expect(value == extent) }
    do { let value = memory.largestFreeOrdinaryOrder(); #expect(value == extent.trailingZeroBitCount) }
  }
}

@Test func frameAllocationAndReleaseCostFollowsBuddyOrdersNotPoolSize() {
  // The same churn over pools 32 times apart in size. Each allocation and
  // release may touch one buddy list per order, and the order count is the
  // logarithm of the pool, so the per-operation bound grows by five steps
  // while the pool grows 32-fold; no operation visits the pool itself.
  for frames in [1 << 10, 1 << 15] {
    let world = FaultWorld(
      architecture: .x64, frames: frames, objectCount: 1, pageCapacity: frames)
    world.run { memory, _, _ in
      guard let data = memory.create(kind: .anonymous, pages: frames) else {
        Issue.record("setup")
        return
      }
      let orders = frames.trailingZeroBitCount + 1
      var worst = 0
      var visits = 0
      var operations = 0
      var broken = 0
      // Touch pages in a scattered order, release a scattered half, touch
      // them again.
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      for _ in 0..<frames {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let page = Int(state >> 33) % frames
        if memory.commit(data, pageRange: page..<(page + 1)) {
          let work = memory.lastFrameWork()
          worst = max(worst, work.listSteps)
          visits += work.lookupVisits
          broken += work.broken
          operations += 1
        }
      }
      for _ in 0..<(frames / 2) {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let page = Int(state >> 33) % frames
        if memory.committedBytes(data, pageRange: page..<(page + 1)) != 0,
          memory.decommit(data, pageRange: page..<(page + 1))
        {
          let work = memory.lastFrameWork()
          worst = max(worst, work.listSteps)
          visits += work.lookupVisits
          broken += work.broken
          operations += 1
        }
      }
      for _ in 0..<frames {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let page = Int(state >> 33) % frames
        if memory.committedBytes(data, pageRange: page..<(page + 1)) == 0,
          memory.commit(data, pageRange: page..<(page + 1))
        {
          let work = memory.lastFrameWork()
          worst = max(worst, work.listSteps)
          visits += work.lookupVisits
          broken += work.broken
          operations += 1
        }
      }
      #expect(operations > frames)
      #expect(broken == 0)
      #expect(worst <= orders + 1)
      #expect(visits <= 2 * operations)
    }
  }
}
