import TarwinArchX64
import Testing

private let giga: UInt64 = 1 << 30
private let mega2: UInt64 = 2 << 20
private let directBase: UInt64 = 0xffff_9000_0000_0000

private func withKernel(
  pages: Int, _ body: (inout X64KernelTranslation, UnsafeMutableRawBufferPointer) -> Void
) {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: pages * 4096, alignment: 4096)
  defer { backing.deallocate() }
  guard var kernel = X64KernelTranslation(backing: backing, physical: 0x100_0000, paBits: 40)
  else {
    Issue.record("kernel translation")
    return
  }
  body(&kernel, backing)
}

@Test func x64DirectMapUsesTheLargestLeafEachAddressAllows() {
  withKernel(pages: 8) { kernel, _ in
    // 1 GiB - 4 MiB up to 3 GiB + 6 MiB: two 2 MiB leaves, two 1 GiB leaves,
    // three 2 MiB leaves.
    let start = giga - 2 * mega2
    let bytes = 2 * mega2 + 2 * giga + 3 * mega2
    let inserted = kernel.insertDirectMap(
      virtual: directBase + start, physical: start, byteCount: bytes, gigabytePages: true)
    #expect(inserted)
    var offset: UInt64 = 0
    var large = 0
    var small = 0
    while offset < bytes {
      let physical = start + offset
      if let leaf = kernel.largeLeaf(directBase + physical, level: .page1GiB) {
        #expect(
          leaf == x64KernelLargePageCached(
            physical, paBits: 40, write: true, execute: false, cachePolicy: .writeBack,
            level: .page1GiB, global: true))
        large += 1
        offset += giga
      } else {
        let leaf = kernel.largeLeaf(directBase + physical, level: .page2MiB)
        #expect(
          leaf == x64KernelLargePageCached(
            physical, paBits: 40, write: true, execute: false, cachePolicy: .writeBack,
            level: .page2MiB, global: true))
        small += 1
        offset += mega2
      }
    }
    #expect(large == 2)
    #expect(small == 5)
    // Nothing on either side.
    let below = kernel.largeLeaf(directBase + start - mega2, level: .page2MiB)
    let above = kernel.largeLeaf(directBase + start + bytes, level: .page2MiB)
    #expect(below == nil && above == nil)
    // Root, one PDPT and the two page directories of the 2 MiB runs.
    let used = kernel.usedPages
    #expect(used == 4)
  }
}

@Test func x64DirectMapWithout1GiBPagesMapsTheSameExtent() {
  withKernel(pages: 8) { kernel, _ in
    let inserted = kernel.insertDirectMap(
      virtual: directBase + giga, physical: giga, byteCount: giga + mega2, gigabytePages: false)
    #expect(inserted)
    let whole = kernel.largeLeaf(directBase + giga, level: .page1GiB)
    #expect(whole == nil)
    var physical = giga
    while physical < 2 * giga + mega2 {
      let leaf = kernel.largeLeaf(directBase + physical, level: .page2MiB)
      #expect(leaf != nil)
      physical += mega2
    }
  }
  // Addresses that are not congruent modulo 1 GiB cannot share a 1 GiB leaf.
  withKernel(pages: 8) { kernel, _ in
    let inserted = kernel.insertDirectMap(
      virtual: directBase + mega2, physical: giga, byteCount: giga, gigabytePages: true)
    #expect(inserted)
    let whole = kernel.largeLeaf(directBase + mega2, level: .page1GiB)
    #expect(whole == nil)
    let leaf = kernel.largeLeaf(directBase + mega2, level: .page2MiB)
    #expect(
      leaf
        == x64KernelLargePageCached(
          giga, paBits: 40, write: true, execute: false, cachePolicy: .writeBack,
          level: .page2MiB, global: true))
  }
}

@Test func x64DirectMapRefusalsLeaveTheRootUnchanged() {
  withKernel(pages: 3) { kernel, backing in
    func snapshot() -> [UInt8] { Array(backing) }
    let empty = snapshot()
    func refused(
      virtual: UInt64, physical: UInt64, bytes: UInt64, gigabytePages: Bool = true
    ) -> Bool {
      let before = snapshot()
      let pages = kernel.usedPages
      let inserted = kernel.insertDirectMap(
        virtual: virtual, physical: physical, byteCount: bytes, gigabytePages: gigabytePages)
      return !inserted && snapshot() == before && kernel.usedPages == pages
    }
    // Alignment, emptiness, the lower half, the physical width.
    #expect(refused(virtual: directBase + 4096, physical: giga, bytes: mega2))
    #expect(refused(virtual: directBase, physical: giga + 4096, bytes: mega2))
    #expect(refused(virtual: directBase, physical: giga, bytes: mega2 + 4096))
    #expect(refused(virtual: directBase, physical: giga, bytes: 0))
    #expect(refused(virtual: giga, physical: giga, bytes: mega2))
    #expect(refused(virtual: directBase, physical: (1 << 40) - mega2, bytes: 2 * mega2))
    #expect(refused(virtual: UInt64.max - mega2 + 1, physical: giga, bytes: 2 * mega2))
    // The direct map never covers the tables that describe it.
    #expect(refused(virtual: directBase, physical: 0x100_0000 - mega2 + 0x20_0000, bytes: mega2))
    #expect(refused(virtual: directBase, physical: 0, bytes: giga))
    // Three table pages cannot hold a PDPT and two page directories: the
    // second directory is found missing before anything is stored.
    #expect(
      refused(virtual: directBase + giga - mega2, physical: giga - mega2, bytes: 2 * mega2,
        gigabytePages: false))
    #expect(snapshot() == empty)
    // An occupied entry anywhere in the extent refuses the whole extent.
    let first = kernel.insertDirectMap(
      virtual: directBase + giga + 4 * mega2, physical: giga + 4 * mega2, byteCount: mega2,
      gigabytePages: true)
    #expect(first)
    #expect(refused(virtual: directBase + giga, physical: giga, bytes: 8 * mega2))
    #expect(refused(virtual: directBase + giga, physical: giga, bytes: giga))
    // A frozen template takes no more mappings.
    let frozen = kernel.freezeTemplate()
    #expect(frozen)
    #expect(refused(virtual: directBase + 2 * giga, physical: 2 * giga, bytes: giga))
  }
}

@Test func x64TransitionRootIdentityMapsCodeAndSharesTheFrozenKernelHalf() {
  let kernelBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { kernelBacking.deallocate(); backing.deallocate() }
  guard
    var kernel = X64KernelTranslation(backing: kernelBacking, physical: 0x100_0000, paBits: 40),
    var transition = X64TransitionTranslation(backing: backing, physical: 0x110_0000, paBits: 40)
  else {
    Issue.record("init")
    return
  }
  let code: UInt64 = 0x10_3000
  let mapped = kernel.insert(
    virtual: 0xffff_8000_0010_0000, physical: 0x10_0000, write: false, execute: true)
  #expect(mapped)
  // Only a frozen template is shared, and only once.
  let early = transition.importKernelHalf(kernel)
  #expect(!early)
  let frozen = kernel.freezeTemplate()
  let imported = transition.importKernelHalf(kernel)
  let again = transition.importKernelHalf(kernel)
  #expect(frozen && imported && !again)
  for index in UInt16(256)..<512 {
    let shared = transition.topLevelEntry(index)
    let template = kernel.topLevelEntry(index)
    #expect(shared == template)
  }
  // Identity code is page aligned, nonzero and in the lower half.
  let unaligned = transition.insertIdentityCode(physical: code + 8)
  let zero = transition.insertIdentityCode(physical: 0)
  let high = transition.insertIdentityCode(physical: 1 << 47)
  #expect(!unaligned && !zero && !high)
  let before = transition.mapsIdentityCode(code)
  #expect(!before)
  let inserted = transition.insertIdentityCode(physical: code)
  let twice = transition.insertIdentityCode(physical: code)
  #expect(inserted && !twice)
  let after = transition.mapsIdentityCode(code)
  let next = transition.mapsIdentityCode(code + 4096)
  #expect(after && !next)
  // The lower half holds exactly that walk: one top-level entry.
  var lower = 0
  for index in UInt16(0)..<256 where transition.topLevelEntry(index) != 0 { lower += 1 }
  #expect(lower == 1)
  let root = transition.physicalRoot
  if let finished = transition.finish() {
    #expect(finished.physical == root)
  } else {
    Issue.record("a complete transition root did not finish")
  }
}

@Test func x64TransitionRootIsUnfinishedWithoutBothHalves() {
  let kernelBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  let other = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { kernelBacking.deallocate(); backing.deallocate(); other.deallocate() }
  guard
    var kernel = X64KernelTranslation(backing: kernelBacking, physical: 0x100_0000, paBits: 40),
    var codeOnly = X64TransitionTranslation(backing: backing, physical: 0x110_0000, paBits: 40),
    var kernelOnly = X64TransitionTranslation(backing: other, physical: 0x120_0000, paBits: 40)
  else {
    Issue.record("init")
    return
  }
  let mapped = kernel.insert(
    virtual: 0xffff_8000_0010_0000, physical: 0x10_0000, write: false, execute: true)
  let frozen = kernel.freezeTemplate()
  #expect(mapped && frozen)
  let inserted = codeOnly.insertIdentityCode(physical: 0x10_3000)
  #expect(inserted)
  if codeOnly.finish() != nil { Issue.record("finished without a kernel half") }
  let imported = kernelOnly.importKernelHalf(kernel)
  #expect(imported)
  if kernelOnly.finish() != nil { Issue.record("finished without identity code") }
}
