import TarwinArchRv64
import Testing

private let giga: UInt64 = 1 << 30
private let mega2: UInt64 = 2 << 20
private let directBase: UInt64 = 0xffff_9000_0000_0000

private func withKernel(
  pages: Int, _ body: (inout RvKernelTranslation, UnsafeMutableRawBufferPointer) -> Void
) {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var kernel = RvKernelTranslation(backing: backing, physical: 0x8100_0000) else {
    Issue.record("kernel translation")
    return
  }
  body(&kernel, backing)
}

private func directLeaf(_ physical: UInt64, _ level: RvLargePageLevel) -> UInt64 {
  rvKernelLargePage(physical, write: true, execute: false, level: level, global: true)
}

@Test func rvDirectMapUsesTheLargestLeafEachAddressAllows() {
  withKernel(pages: 8) { kernel, _ in
    // 4 GiB - 4 MiB up to 6 GiB + 6 MiB: two 2 MiB leaves, two 1 GiB leaves,
    // three 2 MiB leaves.
    let start = 4 * giga - 2 * mega2
    let bytes = 2 * mega2 + 2 * giga + 3 * mega2
    let inserted = kernel.insertDirectMap(
      virtual: directBase + start, physical: start, byteCount: bytes)
    #expect(inserted)
    var offset: UInt64 = 0
    var large = 0
    var small = 0
    while offset < bytes {
      let physical = start + offset
      if let leaf = kernel.largeLeaf(directBase + physical, level: .page1GiB) {
        #expect(leaf == directLeaf(physical, .page1GiB))
        large += 1
        offset += giga
      } else {
        let leaf = kernel.largeLeaf(directBase + physical, level: .page2MiB)
        #expect(leaf == directLeaf(physical, .page2MiB))
        small += 1
        offset += mega2
      }
    }
    #expect(large == 2)
    #expect(small == 5)
    let below = kernel.largeLeaf(directBase + start - mega2, level: .page2MiB)
    let above = kernel.largeLeaf(directBase + start + bytes, level: .page2MiB)
    #expect(below == nil && above == nil)
    // Root, one table of 1 GiB entries and the two tables of the 2 MiB runs.
    let used = kernel.usedPages
    #expect(used == 4)
  }
  // Addresses that are not congruent modulo 1 GiB cannot share a 1 GiB leaf.
  withKernel(pages: 8) { kernel, _ in
    let inserted = kernel.insertDirectMap(
      virtual: directBase + mega2, physical: 4 * giga, byteCount: giga)
    #expect(inserted)
    let whole = kernel.largeLeaf(directBase + mega2, level: .page1GiB)
    let leaf = kernel.largeLeaf(directBase + mega2, level: .page2MiB)
    #expect(whole == nil)
    #expect(leaf == directLeaf(4 * giga, .page2MiB))
  }
}

@Test func rvDirectMapRefusalsLeaveTheRootUnchanged() {
  withKernel(pages: 3) { kernel, backing in
    func snapshot() -> [UInt8] { Array(backing) }
    let empty = snapshot()
    func refused(virtual: UInt64, physical: UInt64, bytes: UInt64) -> Bool {
      let before = snapshot()
      let pages = kernel.usedPages
      let inserted = kernel.insertDirectMap(
        virtual: virtual, physical: physical, byteCount: bytes)
      return !inserted && snapshot() == before && kernel.usedPages == pages
    }
    // Alignment, emptiness, the lower half, the physical width.
    #expect(refused(virtual: directBase + 4096, physical: 4 * giga, bytes: mega2))
    #expect(refused(virtual: directBase, physical: 4 * giga + 4096, bytes: mega2))
    #expect(refused(virtual: directBase, physical: 4 * giga, bytes: mega2 + 4096))
    #expect(refused(virtual: directBase, physical: 4 * giga, bytes: 0))
    #expect(refused(virtual: 4 * giga, physical: 4 * giga, bytes: mega2))
    #expect(refused(virtual: directBase, physical: (1 << 56) - mega2, bytes: 2 * mega2))
    #expect(refused(virtual: UInt64.max - mega2 + 1, physical: 4 * giga, bytes: 2 * mega2))
    // The direct map never covers the tables that describe it.
    #expect(refused(virtual: directBase, physical: 0x8100_0000, bytes: mega2))
    #expect(refused(virtual: directBase, physical: 2 * giga, bytes: giga))
    // Three table pages cannot hold a 1 GiB-level table and two 2 MiB-level
    // tables: the second is found missing before anything is stored.
    #expect(
      refused(virtual: directBase + 5 * giga - mega2, physical: 5 * giga - mega2, bytes: 2 * mega2))
    #expect(snapshot() == empty)
    // An occupied entry anywhere in the extent refuses the whole extent.
    let first = kernel.insertDirectMap(
      virtual: directBase + 4 * giga + 4 * mega2, physical: 4 * giga + 4 * mega2,
      byteCount: mega2)
    #expect(first)
    #expect(refused(virtual: directBase + 4 * giga, physical: 4 * giga, bytes: 8 * mega2))
    #expect(refused(virtual: directBase + 4 * giga, physical: 4 * giga, bytes: giga))
    // A frozen template takes no more mappings.
    let frozen = kernel.freezeTemplate()
    #expect(frozen)
    #expect(refused(virtual: directBase + 6 * giga, physical: 6 * giga, bytes: giga))
  }
}

@Test func rvTransitionRootIdentityMapsCodeAndSharesTheFrozenKernelHalf() {
  let kernelBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let other = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { kernelBacking.deallocate(); backing.deallocate(); other.deallocate() }
  guard
    var kernel = RvKernelTranslation(backing: kernelBacking, physical: 0x8100_0000),
    var transition = RvTransitionTranslation(backing: backing, physical: 0x8110_0000),
    var codeOnly = RvTransitionTranslation(backing: other, physical: 0x8120_0000)
  else {
    Issue.record("init")
    return
  }
  let code: UInt64 = 0x8020_3000
  let mapped = kernel.insert(
    virtual: 0xffff_8000_8020_0000, physical: 0x8020_0000, write: false, execute: true)
  #expect(mapped)
  // Only a frozen template is shared, and only once.
  let early = transition.importKernelHalf(kernel)
  let frozen = kernel.freezeTemplate()
  let imported = transition.importKernelHalf(kernel)
  let again = transition.importKernelHalf(kernel)
  #expect(!early && frozen && imported && !again)
  for index in UInt16(256)..<512 {
    let shared = transition.topLevelEntry(index)
    let template = kernel.topLevelEntry(index)
    #expect(shared == template)
  }
  // Identity code is page aligned, nonzero and in the lower half.
  let unaligned = transition.insertIdentityCode(physical: code + 8)
  let zero = transition.insertIdentityCode(physical: 0)
  let high = transition.insertIdentityCode(physical: 1 << 47)
  let before = transition.mapsIdentityCode(code)
  #expect(!unaligned && !zero && !high && !before)
  let inserted = transition.insertIdentityCode(physical: code)
  let twice = transition.insertIdentityCode(physical: code)
  let after = transition.mapsIdentityCode(code)
  let next = transition.mapsIdentityCode(code + 4096)
  #expect(inserted && !twice && after && !next)
  // The lower half holds exactly that walk: one top-level entry.
  var lower = 0
  for index in UInt16(0)..<256 where transition.topLevelEntry(index) != 0 { lower += 1 }
  #expect(lower == 1)
  let root = transition.physicalRoot
  if let finished = transition.finish() {
    #expect(finished.physical == root)
    // The root is entered with the mode its tables were built for.
    let satp = rvKernelSatp(rootPhysical: finished.physical, sv57: finished.sv57)
    #expect(satp == Rv64Satp.sv48(rootPhysical: root, asid: 0))
  } else {
    Issue.record("a complete transition root did not finish")
  }
  // Without the kernel half a root cannot carry the switch.
  let alone = codeOnly.insertIdentityCode(physical: code)
  #expect(alone)
  if codeOnly.finish() != nil { Issue.record("finished without a kernel half") }
}
