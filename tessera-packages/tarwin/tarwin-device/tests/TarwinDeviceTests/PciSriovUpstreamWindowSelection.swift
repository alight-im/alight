import TarwinDevice
@testable import TarwinDeviceKit
import XCTest

private func selectionBar(
  _ index: UInt8, wide: Bool, prefetchable: Bool, bytes: UInt64
) -> PciSriovSizedBar {
  guard let bar = PciSriovSizedBar(
    barIndex: index, wide: wide, prefetchable: prefetchable, bytes: bytes)
  else { fatalError("invalid sized BAR fixture") }
  return bar
}

private func selectionSizedBars() -> PciSriovSizedBarSet {
  var bars = PciSriovSizedBarSet()
  XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: true, bytes: 65_536)))
  XCTAssertTrue(bars.insert(selectionBar(1, wide: true, prefetchable: false, bytes: 1_048_576)))
  XCTAssertTrue(bars.insert(selectionBar(3, wide: false, prefetchable: false, bytes: 4_096)))
  return bars
}

private func selectionWindows(
  memory: DeviceRange?, prefetchable: DeviceRange?
) -> PciSriovUpstreamFreeWindows {
  guard let windows = PciSriovUpstreamFreeWindows(
    memory: memory, prefetchable: prefetchable)
  else { fatalError("invalid upstream window fixture") }
  return windows
}

final class PciSriovUpstreamWindowSelectionTests: XCTestCase {
  func testSelectionPlacesEveryBarAtNaturalAlignmentInCanonicalOrder() {
    let free = selectionWindows(
      memory: DeviceRange(base: 0x2000_0000, length: 16 * 1_048_576),
      prefetchable: DeviceRange(base: 0x1_0000_0000, length: 16 * 1_048_576))

    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: selectionSizedBars(), count: 3, systemPageBytes: 4_096,
      freeWindows: free)
    XCTAssertEqual(windows?.count, 3)
    XCTAssertEqual(windows?.map(\.barIndex), [0, 1, 3])

    XCTAssertEqual(windows?[0].prefetchable, true)
    XCTAssertEqual(windows?[0].aperture.base, 0x1_0000_0000)
    XCTAssertEqual(windows?[0].aperture.length, 3 * 65_536)
    XCTAssertEqual(windows?[0].perVirtualFunctionBytes, 65_536)

    XCTAssertEqual(windows?[1].prefetchable, false)
    XCTAssertEqual(windows?[1].aperture.base, 0x2000_0000)
    XCTAssertEqual(windows?[1].aperture.length, 3 * 1_048_576)

    XCTAssertEqual(windows?[2].aperture.base, 0x2030_0000)
    XCTAssertEqual(windows?[2].aperture.length, 3 * 4_096)

    XCTAssertNotNil(
      pciSriovCapacityEvidence(
        windows: windows!, sizedBars: selectionSizedBars(), count: 3,
        systemPageBytes: 4_096))
    XCTAssertNotNil(
      pciSriovBarApertures(
        windows: windows!, sizedBars: selectionSizedBars(), count: 3,
        systemPageBytes: 4_096))

    let plan = pciSriovResourcePlan(
      sizedBars: selectionSizedBars(), count: 3, systemPageBytes: 4_096,
      freeWindows: free)
    XCTAssertEqual(plan?.count, 3)
    XCTAssertEqual(plan?.systemPageBytes, 4_096)
    XCTAssertEqual(plan?.windows, windows)
    XCTAssertEqual(plan?.capacityEvidence.count, 3)
    XCTAssertEqual(plan?.barApertures.count, 3)
    XCTAssertEqual(
      plan?.barApertures.aperture(for: 0)?.range,
      DeviceRange(base: 0x1_0000_0000, length: 3 * 65_536))
  }

  func testSelectionPacksLargerObjectsFirstIndependentlyOfProbeOrder() {
    var bars = PciSriovSizedBarSet()
    XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: false, bytes: 4_096)))
    XCTAssertTrue(bars.insert(selectionBar(2, wide: false, prefetchable: false, bytes: 65_536)))
    let free = selectionWindows(
      memory: DeviceRange(base: 0x8000_0000, length: 1_048_576), prefetchable: nil)

    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: bars, count: 2, systemPageBytes: 4_096, freeWindows: free)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 2 })?.aperture.base, 0x8000_0000)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 2 })?.aperture.length, 2 * 65_536)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 0 })?.aperture.base, 0x8002_0000)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 0 })?.aperture.length, 2 * 4_096)
  }

  func testEqualSizedObjectsUseCanonicalBarOrderRatherThanInsertionOrder() {
    var bars = PciSriovSizedBarSet()
    XCTAssertTrue(bars.insert(selectionBar(1, wide: false, prefetchable: false, bytes: 65_536)))
    XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: false, bytes: 65_536)))
    let free = selectionWindows(
      memory: DeviceRange(base: 0x8000_0000, length: 1_048_576), prefetchable: nil)

    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: bars, count: 1, systemPageBytes: 4_096, freeWindows: free)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 0 })?.aperture.base, 0x8000_0000)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 1 })?.aperture.base, 0x8001_0000)
  }

  func testNarrowPrefetchableBarFallsBackToMemoryOnlyWhenItCostsNoServedPlace() {
    var bars = PciSriovSizedBarSet()
    XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: true, bytes: 65_536)))
    XCTAssertTrue(bars.insert(selectionBar(1, wide: false, prefetchable: false, bytes: 65_536)))
    let free = selectionWindows(
      memory: DeviceRange(base: 0x8000_0000, length: 1_048_576),
      prefetchable: DeviceRange(base: 0x1_0000_0000, length: 65_536))

    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: bars, count: 1, systemPageBytes: 4_096, freeWindows: free)
    XCTAssertEqual(windows?.count, 2)
    // The non-prefetchable BAR keeps the low position it was already served;
    // the narrow prefetchable BAR follows it rather than displacing it.
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 1 })?.aperture.base, 0x8000_0000)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 0 })?.aperture.base, 0x8001_0000)
    XCTAssertEqual(windows?.first(where: { $0.barIndex == 0 })?.prefetchable, true)
  }

  func testNonPrefetchableBarNeverUsesThePrefetchableWindow() {
    var bars = PciSriovSizedBarSet()
    XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: false, bytes: 65_536)))
    let free = selectionWindows(
      memory: nil,
      prefetchable: DeviceRange(base: 0x8000_0000, length: 1_048_576))

    XCTAssertNil(
      pciSriovSelectUpstreamBarWindows(
        sizedBars: bars, count: 1, systemPageBytes: 4_096, freeWindows: free))
  }

  func testCoverageIsAllOrNothingWhenAnyImplementedBarHasNoPlace() {
    var bars = PciSriovSizedBarSet()
    XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: false, bytes: 65_536)))
    XCTAssertTrue(bars.insert(selectionBar(1, wide: false, prefetchable: false, bytes: 1_048_576)))
    let free = selectionWindows(
      memory: DeviceRange(base: 0x8000_0000, length: 65_536), prefetchable: nil)

    XCTAssertNil(
      pciSriovSelectUpstreamBarWindows(
        sizedBars: bars, count: 1, systemPageBytes: 4_096, freeWindows: free))
  }

  func testNarrowBarMayEndExactlyAt4GiB() {
    var bars = PciSriovSizedBarSet()
    XCTAssertTrue(bars.insert(selectionBar(0, wide: false, prefetchable: false, bytes: 65_536)))
    let bytes = UInt64(2 * 65_536)
    let free = selectionWindows(
      memory: DeviceRange(base: (UInt64(1) << 32) - bytes, length: bytes), prefetchable: nil)

    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: bars, count: 2, systemPageBytes: 4_096, freeWindows: free)
    XCTAssertEqual(windows?.count, 1)
    XCTAssertEqual(windows?[0].aperture.base, (UInt64(1) << 32) - bytes)
    XCTAssertEqual(windows?[0].aperture.length, bytes)
  }

  func testMalformedPageGranularityAndOverflowingAggregateHaveNoAuthority() {
    var small = PciSriovSizedBarSet()
    XCTAssertTrue(small.insert(selectionBar(0, wide: false, prefetchable: false, bytes: 4_096)))
    let free = selectionWindows(
      memory: DeviceRange(base: 0x8000_0000, length: 16 * 1_048_576), prefetchable: nil)
    XCTAssertNil(
      pciSriovSelectUpstreamBarWindows(
        sizedBars: small, count: 1, systemPageBytes: 65_536, freeWindows: free))

    var huge = PciSriovSizedBarSet()
    XCTAssertTrue(
      huge.insert(
        selectionBar(0, wide: true, prefetchable: false, bytes: UInt64(1) << 63)))
    XCTAssertNil(
      pciSriovSelectUpstreamBarWindows(
        sizedBars: huge, count: 2, systemPageBytes: 4_096, freeWindows: free))
    XCTAssertNil(
      pciSriovSelectUpstreamBarWindows(
        sizedBars: small, count: 0, systemPageBytes: 4_096, freeWindows: free))
    XCTAssertNil(
      pciSriovSelectUpstreamBarWindows(
        sizedBars: small, count: 1, systemPageBytes: 12_288, freeWindows: free))
  }

  func testEmptyMeasuredSetConsumesNoUpstreamResource() {
    let free = selectionWindows(
      memory: DeviceRange(base: 0x8000_0000, length: 1_048_576), prefetchable: nil)
    let windows = pciSriovSelectUpstreamBarWindows(
      sizedBars: PciSriovSizedBarSet(), count: 4, systemPageBytes: 4_096,
      freeWindows: free)
    XCTAssertNotNil(windows)
    XCTAssertEqual(windows?.count, 0)
  }

  func testUpstreamWindowsRejectOverlapAndMemoryOutside32BitBridgeSpace() {
    XCTAssertNil(
      PciSriovUpstreamFreeWindows(
        memory: DeviceRange(base: 0xffff_f000, length: 0x2_0000), prefetchable: nil))
    XCTAssertNil(
      PciSriovUpstreamFreeWindows(
        memory: DeviceRange(base: 0x8000_0000, length: 1_048_576),
        prefetchable: DeviceRange(base: 0x8008_0000, length: 1_048_576)))
    XCTAssertNil(
      PciSriovUpstreamFreeWindows(
        memory: DeviceRange(base: 0xffff_ffff_ffff_ffff, length: 2), prefetchable: nil))
    XCTAssertNotNil(
      PciSriovUpstreamFreeWindows(
        memory: DeviceRange(base: 0xf000_0000, length: 0x1000_0000),
        prefetchable: DeviceRange(base: 0x1_0000_0000, length: 0x1000_0000)))
  }
}
