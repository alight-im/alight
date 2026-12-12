import TarwinDevice
@testable import TarwinDeviceKit
import XCTest

private func compositionSizedBars() -> PciSriovSizedBarSet {
  var bars = PciSriovSizedBarSet()
  XCTAssertTrue(
    bars.insert(
      PciSriovSizedBar(barIndex: 0, wide: false, prefetchable: true, bytes: 65_536)!))
  XCTAssertTrue(
    bars.insert(
      PciSriovSizedBar(barIndex: 1, wide: true, prefetchable: false, bytes: 1_048_576)!))
  return bars
}

private func compositionWindows() -> [PciSriovBarWindow] {
  [
    PciSriovBarWindow(
      barIndex: 1, prefetchable: false,
      aperture: DeviceRange(base: 0x1_0000_0000, length: 4 * 1_048_576),
      perVirtualFunctionBytes: 1_048_576, systemPageBytes: 4_096)!,
    PciSriovBarWindow(
      barIndex: 0, prefetchable: true,
      aperture: DeviceRange(base: 0x8000_0000, length: 4 * 65_536),
      perVirtualFunctionBytes: 65_536, systemPageBytes: 4_096)!,
  ]
}

final class PciSriovResourceCompositionTests: XCTestCase {
  func testCapacityEvidenceJoinsMeasuredBarsAndWindowsInCanonicalOrder() {
    let evidence = pciSriovCapacityEvidence(
      windows: compositionWindows(), sizedBars: compositionSizedBars(),
      count: 3, systemPageBytes: 4_096)
    XCTAssertEqual(evidence?.count, 2)
    XCTAssertEqual(evidence?[0].barIndex, 0)
    XCTAssertEqual(evidence?[0].prefetchable, true)
    XCTAssertEqual(evidence?[0].perVirtualFunctionBytes, 65_536)
    XCTAssertEqual(evidence?[0].assignedApertureBytes, 4 * 65_536)
    XCTAssertEqual(evidence?[1].barIndex, 1)
    XCTAssertEqual(evidence?[1].perVirtualFunctionBytes, 1_048_576)
    XCTAssertEqual(evidence?[1].assignedApertureBytes, 4 * 1_048_576)
  }

  func testApertureConversionUsesTheSameExactCoverageAsCapacityEvidence() {
    let apertures = pciSriovBarApertures(
      windows: compositionWindows(), sizedBars: compositionSizedBars(),
      count: 3, systemPageBytes: 4_096)
    XCTAssertEqual(apertures?.count, 2)
    XCTAssertEqual(
      apertures?.aperture(for: 0)?.range,
      DeviceRange(base: 0x8000_0000, length: 4 * 65_536))
    XCTAssertEqual(
      apertures?.aperture(for: 1)?.range,
      DeviceRange(base: 0x1_0000_0000, length: 4 * 1_048_576))
  }

  func testMissingExtraMismatchedOverlappingOrUndersizedWindowsHaveNoAuthority() {
    let bars = compositionSizedBars()
    let windows = compositionWindows()

    XCTAssertNil(
      pciSriovCapacityEvidence(
        windows: [windows[0]], sizedBars: bars, count: 3, systemPageBytes: 4_096))

    var wrongSize = windows
    wrongSize[0] = PciSriovBarWindow(
      barIndex: 1, prefetchable: false,
      aperture: DeviceRange(base: 0x1_0000_0000, length: 4 * 1_048_576),
      perVirtualFunctionBytes: 2 * 1_048_576, systemPageBytes: 4_096)!
    XCTAssertNil(
      pciSriovCapacityEvidence(
        windows: wrongSize, sizedBars: bars, count: 3, systemPageBytes: 4_096))

    var wrongType = windows
    wrongType[0] = PciSriovBarWindow(
      barIndex: 1, prefetchable: true,
      aperture: DeviceRange(base: 0x1_0000_0000, length: 4 * 1_048_576),
      perVirtualFunctionBytes: 1_048_576, systemPageBytes: 4_096)!
    XCTAssertNil(
      pciSriovCapacityEvidence(
        windows: wrongType, sizedBars: bars, count: 3, systemPageBytes: 4_096))

    var misaligned = windows
    misaligned[0] = PciSriovBarWindow(
      barIndex: 1, prefetchable: false,
      aperture: DeviceRange(base: 0x1_0000_1000, length: 4 * 1_048_576),
      perVirtualFunctionBytes: 1_048_576, systemPageBytes: 4_096)!
    XCTAssertNil(
      pciSriovCapacityEvidence(
        windows: misaligned, sizedBars: bars, count: 3, systemPageBytes: 4_096))

    var overlapping = windows
    overlapping[0] = PciSriovBarWindow(
      barIndex: 1, prefetchable: false,
      aperture: DeviceRange(base: 0x8001_0000, length: 4 * 1_048_576),
      perVirtualFunctionBytes: 1_048_576, systemPageBytes: 4_096)!
    XCTAssertNil(
      pciSriovBarApertures(
        windows: overlapping, sizedBars: bars, count: 3, systemPageBytes: 4_096))

    var undersized = windows
    undersized[1] = PciSriovBarWindow(
      barIndex: 0, prefetchable: true,
      aperture: DeviceRange(base: 0x8000_0000, length: 2 * 65_536),
      perVirtualFunctionBytes: 65_536, systemPageBytes: 4_096)!
    XCTAssertNil(
      pciSriovCapacityEvidence(
        windows: undersized, sizedBars: bars, count: 3, systemPageBytes: 4_096))
  }
}
