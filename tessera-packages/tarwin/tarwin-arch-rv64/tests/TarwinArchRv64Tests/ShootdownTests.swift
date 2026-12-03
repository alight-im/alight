import Testing

@testable import TarwinArchRv64

@Test func rvShootdownRefusesWhatAFenceCannotName() {
  let space = RvShootdownAddressSpace(asid: 5, generation: 1, epoch: 2)!
  // ASID 0 belongs to roots loaded without an identifier, and epoch 1 is
  // where an address space starts: no edit started it.
  #expect(RvShootdownAddressSpace(asid: 0, generation: 1, epoch: 2) == nil)
  #expect(RvShootdownAddressSpace(asid: 5, generation: 1, epoch: 1) == nil)
  #expect(RvShootdownAddressSpace(asid: 5, generation: 1, epoch: 0) == nil)

  // Address zero in rs1 would be read as every address.
  for bad: UInt64 in [0, 0x1001, 0x0000_8000_0000_0000] {
    #expect(
      RvShootdown(
        .page(virtual: bad, everyASID: false), addressSpace: space, sv57: false, svinval: true)
        == nil)
  }
  // What Sv48 refuses as non-canonical is a user address under Sv57.
  #expect(
    RvShootdown(
      .page(virtual: 0x0000_8000_0000_0000, everyASID: false), addressSpace: space, sv57: true,
      svinval: true) != nil)
  #expect(RvShootdown(.addressSpace, addressSpace: space, sv57: false, svinval: true) != nil)
  #expect(RvShootdown(.everything, addressSpace: nil, sv57: false, svinval: false) != nil)
}

@Test func rvLocalInvalidationNamesTheNarrowestFence() {
  let space = RvShootdownAddressSpace(asid: 5, generation: 1, epoch: 2)!
  let va: UInt64 = 0x1_0000_0000
  func action(
    _ invalidation: RvLiveEditInvalidation, _ space: RvShootdownAddressSpace?, svinval: Bool
  ) -> RvLocalInvalidation {
    rvLocalInvalidation(
      RvShootdown(invalidation, addressSpace: space, sv57: false, svinval: svinval)!)
  }
  // One user leaf: SINVAL.VMA with Svinval, SFENCE.VMA without, under the
  // address space's ASID either way.
  let page = RvLiveEditInvalidation.page(virtual: va, everyASID: false)
  #expect(action(page, space, svinval: true) == .leaf(virtual: va, asid: 5))
  #expect(action(page, space, svinval: false) == .page(virtual: va, asid: 5))
  // A machine without ASIDs caches user translations under ASID 0.
  #expect(action(page, nil, svinval: false) == .page(virtual: va, asid: 0))
  #expect(action(.addressSpace, nil, svinval: true) == .addressSpace(asid: 0))
  // A global translation is removed only by the form that names no ASID,
  // whatever address space the request came with.
  let global = RvLiveEditInvalidation.page(virtual: 0xffff_a000_0000_0000, everyASID: true)
  for svinval in [true, false] {
    #expect(
      action(global, nil, svinval: svinval) == .pageEverywhere(virtual: 0xffff_a000_0000_0000))
    #expect(
      action(global, space, svinval: svinval) == .pageEverywhere(virtual: 0xffff_a000_0000_0000))
    // SINVAL.VMA removes leaves only: the wide forms stay SFENCE.VMA.
    #expect(action(.addressSpace, space, svinval: svinval) == .addressSpace(asid: 5))
    #expect(action(.everything, space, svinval: svinval) == .everything)
    #expect(action(.everything, nil, svinval: svinval) == .everything)
  }
}

/// Every invalidation a live edit plans is one a shootdown accepts.
@Test func rvShootdownCarriesWhatALiveEditPlans() {
  let space = RvShootdownAddressSpace(asid: 9, generation: 3, epoch: 7)!
  let va: UInt64 = 0x1_0000_3000
  let old = rvUserPage(0x8600_0000, write: true, execute: false)
  let new = rvUserPage(0x8600_1000, write: true, execute: false)
  var sequence = RvLiveEditSequence(
    old: old, new: new, virtual: va, level: 0, global: false, sv57: false, svvptc: false)!
  var fences = 0
  while let step = sequence.nextStep() {
    guard case .invalidate(let invalidation) = step else { continue }
    let shootdown = RvShootdown(invalidation, addressSpace: space, sv57: false, svinval: true)
    #expect(shootdown.map(rvLocalInvalidation) == .leaf(virtual: va, asid: 9))
    fences += 1
  }
  #expect(fences > 0)
}
