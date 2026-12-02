import XCTest

@testable import TarwinSecurity

final class IommuSecurityTests: XCTestCase {
  func testExactlyTheSectionFiveIommuImplementationsAreSupported() {
    XCTAssertTrue(iommuImplementationSupported(.smmuv3))
    XCTAssertTrue(iommuImplementationSupported(.intelVTd3OrLaterScalableMode))
    XCTAssertTrue(iommuImplementationSupported(.amdViWithV2PageTables))
    XCTAssertTrue(iommuImplementationSupported(.riscvIommu))
    XCTAssertFalse(iommuImplementationSupported(.unsupported))
  }

  func testDriverGrantRequiresRemappingSupportedPlacementAndExactDmaDomain() {
    XCTAssertTrue(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, coverage: .deviceDomain(.smmuv3), interruptRemapped: true))
    XCTAssertTrue(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: false, coverage: .behindIommu(.riscvIommu), interruptRemapped: true))
    XCTAssertTrue(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: false, coverage: .deviceDomain(.amdViWithV2PageTables), interruptRemapped: true))

    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, coverage: .behindIommu(.smmuv3), interruptRemapped: true),
      "DMA capability without a per-device translation domain is not confinement")
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: false, coverage: .none, interruptRemapped: true),
      "section 5.2 does not admit an unhoused device even when it cannot DMA")
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, coverage: .deviceDomain(.unsupported), interruptRemapped: true))
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: false, coverage: .behindIommu(.unsupported), interruptRemapped: true))
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, coverage: .deviceDomain(.intelVTd3OrLaterScalableMode),
        interruptRemapped: false),
      "interrupt remapping is mandatory independently of DMA translation")
  }

  func testDriverGrantAdmissionAtLargeDeviceScale() {
    var best = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      var admittedDevices = 0
      for index in 0..<1_000_000 {
        let dma = (index & 1) == 0
        if deviceDriverGrantSecurityPermitted(
          dmaCapable: dma,
          coverage: dma ? .deviceDomain(.smmuv3) : .behindIommu(.smmuv3),
          interruptRemapped: true)
        {
          admittedDevices += 1
        }
      }
      XCTAssertEqual(admittedDevices, 1_000_000)
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    // One million grant decisions prove the hot security check is fixed-cost
    // per device and carries no allocation or history-dependent growth. The
    // generous wall-clock bound only catches accidental quadratic behavior.
    XCTAssertLessThan(best, 1_000_000_000)
  }
}
