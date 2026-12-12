import TarwinDevice
import XCTest

private func absent<B: ~Copyable>(_ value: consuming B?) -> Bool {
  switch consume value {
  case .none: true
  case .some: false
  }
}

/// What every translation unit owes the kernel's DMA path (Tarwin §19.4
/// rule 1), asked through `DmaTranslation` and judged by `reach`: the walk
/// of the unit's own emulated hardware for (requester, address, write).
/// `exactDirections` says the unit has a write-only page encoding.
func checkDmaTranslation<T: DmaTranslation>(
  _ unit: inout T, requesters: (UInt32, UInt32), exactDirections: Bool,
  reach: (UInt32, UInt64, Bool) -> UInt64?, file: StaticString = #filePath, line: UInt = #line
) {
  func check(_ condition: Bool, _ message: String) {
    XCTAssertTrue(condition, message, file: file, line: line)
  }
  let (device, neighbour) = requesters
  let page = unit.pageBytes
  let low = unit.aperture.base
  // The last page of the aperture lies under other tables than the first.
  let high = unit.aperture.base + unit.aperture.length - page
  let frames: (UInt64, UInt64, UInt64) = (0x7000_0000, 0x7100_0000, 0x7200_0000)
  guard let domain = unit.makeDomain(id: 1), let other = unit.makeDomain(id: 2) else {
    return XCTFail("no domain", file: file, line: line)
  }
  check(unit.leaf(domain, iova: low) == .vacant, "a fresh domain holds nothing")
  check(unit.leaf(domain, iova: high) == .vacant, "a fresh domain holds nothing at its end")
  check(unit.leaf(domain, iova: high + page) == .damaged, "past the aperture")
  check(unit.leaf(domain, iova: low + 1) == .damaged, "an unaligned address")
  check(
    !unit.mapPage(domain, iova: high + page, frame: frames.0, access: .both, memoryReadable: true),
    "a page past the aperture was mapped")

  guard var binding = unit.bind(domain, requester: device, deviceCache: false) else {
    return XCTFail("no binding", file: file, line: line)
  }
  check(unit.activate(&binding), "activation")
  check(absent(unit.bind(other, requester: device, deviceCache: false)), "a requester bound twice")
  guard var second = unit.bind(other, requester: neighbour, deviceCache: false) else {
    return XCTFail("no second binding", file: file, line: line)
  }
  check(unit.activate(&second), "activation of the neighbour")
  check(reach(device, low, false) == nil, "an empty domain translates")

  check(
    unit.mapPage(domain, iova: low, frame: frames.0, access: .deviceRead, memoryReadable: true),
    "map for device reads")
  check(unit.leaf(domain, iova: low) == .live(frames.0), "the mapped page is not reported live")
  check(unit.leaf(domain, iova: low + page) == .vacant, "the next page is not vacant")
  check(reach(device, low, false) == frames.0, "the device does not read its page")
  check(reach(device, low, true) == nil, "the device writes a read-only page")
  check(reach(device, low + page, false) == nil, "the device reaches the next page")
  check(reach(neighbour, low, false) == nil, "another domain's requester reaches the page")
  check(
    !unit.mapPage(domain, iova: low, frame: frames.1, access: .both, memoryReadable: true),
    "a live page was overwritten")
  check(reach(device, low, false) == frames.0, "a refused map changed the page")

  // A device-write page: exact where the unit can say it, else refused
  // without read authority over the memory.
  let unreadable = unit.mapPage(
    domain, iova: high, frame: frames.1, access: .deviceWrite, memoryReadable: false)
  check(unreadable == exactDirections, "write-only mapping without read authority")
  if !unreadable {
    check(unit.leaf(domain, iova: high) == .vacant, "a refused map left something")
    check(
      unit.mapPage(domain, iova: high, frame: frames.1, access: .deviceWrite, memoryReadable: true),
      "map for device writes")
  }
  check(unit.leaf(domain, iova: high) == .live(frames.1), "the written page is not live")
  check(reach(device, high, true) == frames.1, "the device does not write its page")
  check((reach(device, high, false) == nil) == exactDirections, "read of a device-write page")

  // Retirement of one page: out of the tables at detach, quarantined
  // through the unit and device-cache invalidations, then explicitly freed.
  check(!unit.detach(domain, iova: low, frame: frames.2), "detached under another frame")
  check(unit.detach(domain, iova: low, frame: frames.0), "detach")
  check(unit.leaf(domain, iova: low) == .detached(frames.0), "no quarantine marker")
  check(
    !unit.mapPage(domain, iova: low, frame: frames.2, access: .both, memoryReadable: true),
    "a quarantined page was reused")
  check(!unit.detach(domain, iova: low, frame: frames.0), "detached twice")
  check(unit.drainDetached(domain, iova: low, frame: frames.0), "invalidation")
  check(
    unit.leaf(domain, iova: low) == .detached(frames.0),
    "the unit drain released the slot before device caches drained")
  check(
    !unit.mapPage(domain, iova: low, frame: frames.2, access: .both, memoryReadable: true),
    "a unit-drained page was reused before release")
  check(reach(device, low, false) == nil, "an invalidated page translates")
  check(!unit.releaseDetached(domain, iova: low, frame: frames.2), "released under another frame")
  check(unit.releaseDetached(domain, iova: low, frame: frames.0), "release")
  check(unit.leaf(domain, iova: low) == .vacant, "the marker outlived release")
  check(!unit.releaseDetached(domain, iova: low, frame: frames.0), "released twice")
  check(!unit.drainDetached(domain, iova: low, frame: frames.0), "invalidated a vacant page")
  check(reach(device, high, true) == frames.1, "retiring one page disturbed another")
  check(
    unit.mapPage(domain, iova: low, frame: frames.2, access: .both, memoryReadable: true),
    "a retired page cannot be mapped again")
  check(reach(device, low, true) == frames.2, "the new mapping does not translate")

  // The end of a lease: the requester is blocked, and the same domain
  // serves the next lease.
  check(unit.retire(&binding), "retire")
  check(reach(device, low, false) == nil, "a detached requester translates")
  check(reach(device, high, true) == nil, "a detached requester translates")
  guard var again = unit.bind(domain, requester: device, deviceCache: false) else {
    return XCTFail("a retired requester cannot be bound again", file: file, line: line)
  }
  check(unit.activate(&again), "activation of the next lease")
  check(reach(device, low, true) == frames.2, "the next lease does not translate")
  check(unit.retire(&again), "retire of the next lease")
  check(unit.retire(&second), "retire of the neighbour")
}
