import TarwinArchX64
import Testing

private let page: UInt64 = 0x1_0000_0000

private func space(_ pcid: UInt16) -> X64ShootdownAddressSpace {
  X64ShootdownAddressSpace(pcid: pcid, generation: 1, epoch: 2)!
}

private func pages(_ count: UInt64, stride: UInt64 = 4096, leafOnly: Bool = true)
  -> X64LiveEditInvalidation
{
  .pages(start: page, end: page + count * stride, stride: stride, leafOnly: leafOnly)
}

/// Decoded INVLPGB operands.
private struct Broadcast: Equatable {
  var address: UInt64
  var count: UInt64
  var large: Bool
  var matchAddress: Bool
  var matchPCID: Bool
  var global: Bool
  var leafOnly: Bool
  var pcid: UInt64

  init(_ operands: (rax: UInt64, rcx: UInt64, rdx: UInt64)) {
    address = operands.rax & ~4095
    count = (operands.rcx & 0xffff) + 1
    large = operands.rcx >> 31 & 1 == 1
    matchAddress = operands.rax & 1 != 0
    matchPCID = operands.rax & 2 != 0
    global = operands.rax & 8 != 0
    leafOnly = operands.rax & 16 != 0
    pcid = operands.rdx >> 16 & 0xfff
  }
}

private func broadcasts(_ shootdown: X64Shootdown, maximumPages: UInt32) -> [Broadcast] {
  var plan = X64BroadcastInvalidationPlan(shootdown, maximumPages: maximumPages)!
  var result: [Broadcast] = []
  while let operands = plan.next() { result.append(Broadcast(operands)) }
  #expect(plan.next() == nil)
  return result
}

@Test func x64ShootdownRefusesWhatIsNotAPageList() {
  #expect(X64Shootdown(pages(1), addressSpace: space(5), la57: false) != nil)
  #expect(X64Shootdown(pages(x64LiveEditMaximumInvalidations), addressSpace: nil, la57: false) != nil)
  // More pages than one edit may name.
  #expect(
    X64Shootdown(pages(x64LiveEditMaximumInvalidations + 1), addressSpace: nil, la57: false) == nil)
  // A stride below a page or not a power of two; bounds off the stride.
  for bad in [
    X64LiveEditInvalidation.pages(start: page, end: page + 4096, stride: 2048, leafOnly: true),
    .pages(start: page, end: page + 3 * 4096, stride: 3 * 4096, leafOnly: true),
    .pages(start: page + 8, end: page + 4096, stride: 4096, leafOnly: true),
    .pages(start: page, end: page + 4096 + 8, stride: 4096, leafOnly: true),
    .pages(start: page + 4096, end: page, stride: 4096, leafOnly: true),
    .pages(start: page, end: page, stride: 4096, leafOnly: true),
    // Not canonical with four levels.
    .pages(start: 1 << 50, end: (1 << 50) + 4096, stride: 4096, leafOnly: true),
  ] {
    #expect(X64Shootdown(bad, addressSpace: space(5), la57: false) == nil)
  }
  // The last page of the address space: the span ends at 2^64, written 0.
  let last = X64LiveEditInvalidation.pages(
    start: 0xffff_ffff_ffff_f000, end: 0, stride: 4096, leafOnly: true)
  #expect(X64Shootdown(last, addressSpace: nil, la57: false) != nil)
  // A PCID is twelve bits and an edit's epoch is never the first one.
  #expect(X64ShootdownAddressSpace(pcid: 4096, generation: 1, epoch: 2) == nil)
  #expect(X64ShootdownAddressSpace(pcid: 5, generation: 1, epoch: 0) == nil)
}

@Test func x64LocalInvalidationFollowsWhereTheTranslationsAreCached() {
  let user = X64Shootdown(pages(2), addressSpace: space(5), la57: false)!
  let end = page + 2 * 4096
  // Installed: INVLPG reaches the installed PCID with or without INVPCID.
  for invpcid in [false, true] {
    #expect(
      x64LocalInvalidation(user, installedPCID: 5, invpcid: invpcid)
        == .pages(start: page, end: end, stride: 4096))
  }
  // Cached under a PCID that is not installed: INVPCID names it; without
  // INVPCID nothing reaches it and the next switch drops the PCID.
  #expect(
    x64LocalInvalidation(user, installedPCID: 6, invpcid: true)
      == .pagesOfContext(pcid: 5, start: page, end: end, stride: 4096))
  #expect(x64LocalInvalidation(user, installedPCID: 6, invpcid: false) == .deferredToSwitch)
  // Without PCIDs a CPU holds nothing for a root that is not installed.
  #expect(
    x64LocalInvalidation(user, installedPCID: nil, invpcid: false)
      == .pages(start: page, end: end, stride: 4096))

  let whole = X64Shootdown(.addressSpace, addressSpace: space(5), la57: false)!
  #expect(x64LocalInvalidation(whole, installedPCID: 5, invpcid: false) == .reloadRoot)
  #expect(x64LocalInvalidation(whole, installedPCID: 5, invpcid: true) == .reloadRoot)
  #expect(x64LocalInvalidation(whole, installedPCID: nil, invpcid: false) == .reloadRoot)
  #expect(x64LocalInvalidation(whole, installedPCID: 6, invpcid: true) == .context(pcid: 5))
  #expect(x64LocalInvalidation(whole, installedPCID: 6, invpcid: false) == .deferredToSwitch)

  // The kernel half is global: page invalidations are INVLPG whatever is
  // installed, and anything wider must drop global translations.
  let kernel = X64Shootdown(pages(2), addressSpace: nil, la57: false)!
  #expect(
    x64LocalInvalidation(kernel, installedPCID: 6, invpcid: false)
      == .pages(start: page, end: end, stride: 4096))
  for wide in [X64LiveEditInvalidation.addressSpace, .everything] {
    let all = X64Shootdown(wide, addressSpace: nil, la57: false)!
    #expect(x64LocalInvalidation(all, installedPCID: 6, invpcid: true) == .everything)
    #expect(x64LocalInvalidation(all, installedPCID: 6, invpcid: false) == .toggleGlobal)
  }
  // A machine without PCIDs names no PCID: the whole address space is the
  // installed root's translations, and everything still includes global.
  let untagged = X64Shootdown(.addressSpace, addressSpace: nil, la57: false)!
  #expect(x64LocalInvalidation(untagged, installedPCID: nil, invpcid: false) == .reloadRoot)
  let allUntagged = X64Shootdown(.everything, addressSpace: nil, la57: false)!
  #expect(x64LocalInvalidation(allUntagged, installedPCID: nil, invpcid: false) == .toggleGlobal)
  let everything = X64Shootdown(.everything, addressSpace: space(5), la57: false)!
  #expect(x64LocalInvalidation(everything, installedPCID: 5, invpcid: true) == .everything)
}

@Test func x64BroadcastPlanCoversEveryPageOnce() {
  // Seven 4 KiB pages on a CPU whose INVLPGB names at most three.
  let user = X64Shootdown(pages(7), addressSpace: space(5), la57: false)!
  let split = broadcasts(user, maximumPages: 3)
  #expect(split.map(\.count) == [3, 3, 1])
  #expect(split.map(\.address) == [page, page + 3 * 4096, page + 6 * 4096])
  for one in split {
    #expect(one.matchAddress && one.matchPCID && !one.global && one.leafOnly && !one.large)
    #expect(one.pcid == 5)
  }
  // One instruction when the CPU allows that many.
  #expect(broadcasts(user, maximumPages: 8).map(\.count) == [7])
  #expect(broadcasts(user, maximumPages: 7).map(\.count) == [7])

  // 2 MiB leaves use the large stride; the paging-structure caches are
  // dropped when the edit removed a table.
  let large = X64Shootdown(
    pages(3, stride: 2 << 20, leafOnly: false), addressSpace: space(5), la57: false)!
  let two = broadcasts(large, maximumPages: 2)
  #expect(two.map(\.count) == [2, 1])
  #expect(two.map(\.address) == [page, page + 2 * (2 << 20)])
  #expect(two.allSatisfy { $0.large && !$0.leafOnly })

  // INVLPGB has no 1 GiB stride: one instruction per leaf.
  let giant = X64Shootdown(pages(2, stride: 1 << 30), addressSpace: space(5), la57: false)!
  let each = broadcasts(giant, maximumPages: 8)
  #expect(each.map(\.count) == [1, 1])
  #expect(each.map(\.address) == [page, page + (1 << 30)])

  // Kernel-half pages are global and belong to no PCID.
  let kernel = X64Shootdown(
    .pages(start: 0xffff_ffff_ffff_e000, end: 0, stride: 4096, leafOnly: true),
    addressSpace: nil, la57: false)!
  let top = broadcasts(kernel, maximumPages: 1)
  #expect(top.map(\.address) == [0xffff_ffff_ffff_e000, 0xffff_ffff_ffff_f000])
  #expect(top.allSatisfy { $0.global && !$0.matchPCID && $0.matchAddress })

  // A whole address space names its PCID and no address; the kernel half
  // and "everything" include global translations.
  let whole = broadcasts(
    X64Shootdown(.addressSpace, addressSpace: space(5), la57: false)!, maximumPages: 1)
  #expect(whole.count == 1)
  #expect(whole[0].matchPCID && !whole[0].matchAddress && !whole[0].global && whole[0].pcid == 5)
  for wide in [
    X64Shootdown(.addressSpace, addressSpace: nil, la57: false)!,
    X64Shootdown(.everything, addressSpace: space(5), la57: false)!,
  ] {
    let all = broadcasts(wide, maximumPages: 1)
    #expect(all.count == 1)
    #expect(all[0].global && !all[0].matchPCID && !all[0].matchAddress)
  }
  #expect(X64BroadcastInvalidationPlan(user, maximumPages: 0) == nil)
}

@Test func x64InvlpgbEnumerationReadsItsCPUIDFields() {
  #expect(!x64InvlpgbSupported(cpuid80000008EBX: ~(1 << 3)))
  #expect(x64InvlpgbSupported(cpuid80000008EBX: 1 << 3))
  // The count field is the maximum less one, sixteen bits wide.
  #expect(x64InvlpgbMaximumPages(cpuid80000008EDX: 0xabcd_0000) == 1)
  #expect(x64InvlpgbMaximumPages(cpuid80000008EDX: 0xabcd_0007) == 8)
  #expect(x64InvlpgbMaximumPages(cpuid80000008EDX: 0xffff) == 65536)
}
