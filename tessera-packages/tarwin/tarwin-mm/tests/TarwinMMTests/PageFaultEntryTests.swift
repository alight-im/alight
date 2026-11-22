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
