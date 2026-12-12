import TarwinDevice
import TarwinDeviceKit
import XCTest

final class DeviceKitPciExpressFeaturesTests: XCTestCase {
  private func capability(
    migration: Bool = false, initial: UInt16 = 8, total: UInt16 = 8,
    pages: UInt32 = 0x1
  ) -> PciSriovCapability? {
    let layout = PciSriovBarLayout(
      bars: PciSriovBarFacts(bar0: 0, bar1: 0, bar2: 0, bar3: 0, bar4: 0, bar5: 0))!
    return PciSriovCapability(
      migrationCapable: migration, initialVFs: initial, totalVFs: total,
      vfDeviceID: 0xbeef, supportedPageSizes: pages, vfBarLayout: layout)
  }

  func testSriovCapabilityRejectsMalformedTotalsAndPageBits() {
    XCTAssertNil(capability(initial: 0, total: 0))
    XCTAssertNil(capability(initial: 9, total: 8))
    XCTAssertNil(capability(initial: 7, total: 8))
    XCTAssertNotNil(capability(migration: true, initial: 7, total: 8))
    XCTAssertNil(capability(pages: 0))
    XCTAssertNotNil(capability(pages: 1 << 21))
    XCTAssertNotNil(capability(pages: 1 << 20))
  }

  func testSriovSystemPageSelectsSmallestUsableOneHotWord() {
    let c = capability(pages: 1 | (1 << 3) | (1 << 20))!
    XCTAssertEqual(c.systemPageSizeWord(hostPageBytes: 4_096), 1)
    XCTAssertEqual(c.systemPageSizeWord(hostPageBytes: 16_384), 1 << 3)
    XCTAssertEqual(c.systemPageSizeWord(hostPageBytes: UInt64(1) << 32), 1 << 20)
    XCTAssertEqual(capability(pages: 1 << 21)!.systemPageSizeWord(hostPageBytes: UInt64(1) << 33), 1 << 21)
    XCTAssertEqual(capability(pages: 1 << 31)!.systemPageSizeWord(hostPageBytes: UInt64(1) << 43), 1 << 31)
    XCTAssertNil(c.systemPageSizeWord(hostPageBytes: UInt64(1) << 33))
    XCTAssertNil(c.systemPageSizeWord(hostPageBytes: 12_288))
    XCTAssertNil(capability(pages: 1)!.systemPageSizeWord(hostPageBytes: 16_384))
  }

  func testSriovGeometryUsesRereadOffsetAndStrideExactly() {
    let c = capability()!
    let pf: UInt16 = 0x0308
    let geometry = PciSriovGeometry(
      capability: c, physicalFunction: pf, count: 3,
      firstVFOffset: 0x10, vfStride: 2)
    XCTAssertEqual(geometry?.requesters, [0x0318, 0x031a, 0x031c])
    XCTAssertEqual(geometry?.highestBus, 3)
    XCTAssertEqual(geometry?.fitsBusWindow(subordinateBus: 3), true)
    XCTAssertEqual(geometry?.fitsBusWindow(subordinateBus: 2), false)

    XCTAssertNotNil(
      PciSriovGeometry(
        capability: c, physicalFunction: pf, count: 1,
        firstVFOffset: 1, vfStride: 0))
    XCTAssertNil(
      PciSriovGeometry(
        capability: c, physicalFunction: pf, count: 2,
        firstVFOffset: 1, vfStride: 0))
    XCTAssertNil(
      PciSriovGeometry(
        capability: c, physicalFunction: pf, count: 1,
        firstVFOffset: 0, vfStride: 1))
    XCTAssertNil(
      PciSriovGeometry(
        capability: c, physicalFunction: pf, count: 9,
        firstVFOffset: 1, vfStride: 1))
    XCTAssertNil(
      PciSriovGeometry(
        capability: c, physicalFunction: 0xfffe, count: 1,
        firstVFOffset: 2, vfStride: 1))
  }

  func testNonMigratingSriovCannotEnableMoreThanInitialVfs() {
    let migrating = capability(migration: true, initial: 2, total: 8)!
    XCTAssertNotNil(
      PciSriovGeometry(
        capability: migrating, physicalFunction: 0x0100, count: 3,
        firstVFOffset: 1, vfStride: 1))
    let fixed = capability(migration: false, initial: 2, total: 2)!
    XCTAssertNotNil(
      PciSriovGeometry(
        capability: fixed, physicalFunction: 0x0100, count: 2,
        firstVFOffset: 1, vfStride: 1))
  }

  func testSriovBarsRequireAlignedExactCapacity() {
    XCTAssertNil(PciSriovBar(barIndex: 6, prefetchable: false, perVirtualFunctionBytes: 4_096, assignedApertureBytes: 4_096))
    XCTAssertNil(PciSriovBar(barIndex: 0, prefetchable: false, perVirtualFunctionBytes: 0, assignedApertureBytes: 4_096))
    XCTAssertNil(PciSriovBar(barIndex: 0, prefetchable: false, perVirtualFunctionBytes: 4_097, assignedApertureBytes: 8_192))
    let bar = PciSriovBar(barIndex: 0, prefetchable: false, perVirtualFunctionBytes: 4_096, assignedApertureBytes: 12_288)!
    XCTAssertTrue(bar.fits(count: 3))
    XCTAssertFalse(bar.fits(count: 4))
    let huge = PciSriovBar(
      barIndex: 0, prefetchable: false, perVirtualFunctionBytes: UInt64.max - 4_095,
      assignedApertureBytes: UInt64.max - 4_095)
    XCTAssertNotNil(huge)
    XCTAssertFalse(huge!.fits(count: 2))
  }

  func testSriovBarWindowsValidateAndSliceExactVirtualFunctionRanges() {
    XCTAssertNil(
      PciSriovBarWindow(
        barIndex: 6, prefetchable: false, aperture: DeviceRange(base: 0x8000_0000, length: 4_096),
        perVirtualFunctionBytes: 4_096, systemPageBytes: 4_096))
    XCTAssertNil(
      PciSriovBarWindow(
        barIndex: 0, prefetchable: false, aperture: DeviceRange(base: 0x8000_0800, length: 4_096),
        perVirtualFunctionBytes: 4_096, systemPageBytes: 4_096))
    XCTAssertNil(
      PciSriovBarWindow(
        barIndex: 0, prefetchable: false, aperture: DeviceRange(base: 0x8000_0000, length: 4_097),
        perVirtualFunctionBytes: 4_096, systemPageBytes: 4_096))
    XCTAssertNil(
      PciSriovBarWindow(
        barIndex: 0, prefetchable: false, aperture: DeviceRange(base: 0x8000_0000, length: 4_096),
        perVirtualFunctionBytes: 8_192, systemPageBytes: 4_096))
    XCTAssertNil(
      PciVirtualFunctionBarAssignment(
        barIndex: 6, prefetchable: false, range: DeviceRange(base: 0x8000_0000, length: 4_096)))
    XCTAssertNil(
      PciVirtualFunctionBarAssignment(
        barIndex: 0, prefetchable: false, range: DeviceRange(base: 0x8000_0000, length: 0)))

    XCTAssertNil(
      PciSriovBarWindow(
        barIndex: 0, prefetchable: false, aperture: DeviceRange(base: 0x8000_0000, length: 8_192),
        perVirtualFunctionBytes: 8_192, systemPageBytes: 16_384))

    let window = PciSriovBarWindow(
      barIndex: 2, prefetchable: false, aperture: DeviceRange(base: 0x8000_0000, length: 24_576),
      perVirtualFunctionBytes: 8_192, systemPageBytes: 4_096)!
    XCTAssertEqual(
      window.range(forVirtualFunction: 0, count: 2),
      DeviceRange(base: 0x8000_0000, length: 8_192))
    XCTAssertEqual(
      window.range(forVirtualFunction: 1, count: 2),
      DeviceRange(base: 0x8000_2000, length: 8_192))
    XCTAssertNil(window.range(forVirtualFunction: 2, count: 2))
    XCTAssertNil(window.range(forVirtualFunction: 0, count: 4))
  }

  func testSriovVirtualFunctionBarAssignmentsAreExactAndDeterministic() {
    let plans = [
      PciVirtualFunctionNodePlan(index: 0, requester: 0x0318, deviceID: 0xbeef),
      PciVirtualFunctionNodePlan(index: 1, requester: 0x0319, deviceID: 0xbeef),
      PciVirtualFunctionNodePlan(index: 2, requester: 0x031a, deviceID: 0xbeef),
    ]
    let bar2 = PciSriovBarWindow(
      barIndex: 2, prefetchable: false, aperture: DeviceRange(base: 0x8000_0000, length: 16_384),
      perVirtualFunctionBytes: 4_096, systemPageBytes: 4_096)!
    let bar0 = PciSriovBarWindow(
      barIndex: 0, prefetchable: true, aperture: DeviceRange(base: 0x9000_0000, length: 24_576),
      perVirtualFunctionBytes: 8_192, systemPageBytes: 4_096)!

    guard let assigned = pciSriovAssignVirtualFunctionBars(plans, windows: [bar2, bar0])
    else { return XCTFail("valid VF BAR windows rejected") }
    XCTAssertEqual(assigned.count, 3)
    for (position, function) in assigned.enumerated() {
      XCTAssertEqual(function.index, UInt16(position))
      XCTAssertEqual(function.requester, plans[position].requester)
      XCTAssertEqual(function.deviceID, plans[position].deviceID)
      XCTAssertEqual(
        function.bars,
        [
          PciVirtualFunctionBarAssignment(
            barIndex: 0, prefetchable: true,
            range: DeviceRange(
              base: 0x9000_0000 + UInt64(position) * 8_192, length: 8_192))!,
          PciVirtualFunctionBarAssignment(
            barIndex: 2, prefetchable: false,
            range: DeviceRange(
              base: 0x8000_0000 + UInt64(position) * 4_096, length: 4_096))!,
        ])
    }

    let firstMmio = pciSriovVirtualFunctionMmioApertures(assigned[0], displayController: false)
    XCTAssertEqual(firstMmio?.count, 2)
    XCTAssertEqual(firstMmio?[0].range, DeviceRange(base: 0x9000_0000, length: 8_192))
    XCTAssertEqual(firstMmio?[1].range, DeviceRange(base: 0x8000_0000, length: 4_096))
    XCTAssertEqual(firstMmio?[0].frameBuffer, false)
    XCTAssertEqual(firstMmio?[1].frameBuffer, false)
    let displayMmio = pciSriovVirtualFunctionMmioApertures(assigned[0], displayController: true)
    XCTAssertEqual(displayMmio?[0].frameBuffer, true)
    XCTAssertEqual(displayMmio?[1].frameBuffer, false)
    XCTAssertEqual(pciSriovVirtualFunctionMmioApertures(plans[0], displayController: false)?.count, 0)
    var reorderedPlan = assigned[0]
    reorderedPlan = PciVirtualFunctionNodePlan(
      index: reorderedPlan.index, requester: reorderedPlan.requester,
      deviceID: reorderedPlan.deviceID, bars: [reorderedPlan.bars[1], reorderedPlan.bars[0]])
    XCTAssertNil(pciSriovVirtualFunctionMmioApertures(reorderedPlan, displayController: false))
    let duplicatePlan = PciVirtualFunctionNodePlan(
      index: 0, requester: assigned[0].requester, deviceID: assigned[0].deviceID,
      bars: [assigned[0].bars[0], assigned[0].bars[0]])
    XCTAssertNil(pciSriovVirtualFunctionMmioApertures(duplicatePlan, displayController: false))
    let overlappingAssignment = PciVirtualFunctionBarAssignment(
      barIndex: 1, prefetchable: false, range: DeviceRange(base: 0x9000_1000, length: 4_096))!
    let overlappingPlan = PciVirtualFunctionNodePlan(
      index: 0, requester: assigned[0].requester, deviceID: assigned[0].deviceID,
      bars: [assigned[0].bars[0], overlappingAssignment])
    XCTAssertNil(pciSriovVirtualFunctionMmioApertures(overlappingPlan, displayController: false))

    XCTAssertEqual(
      pciSriovAssignVirtualFunctionBars(plans, windows: [])?.map(\.bars), [[], [], []])
    XCTAssertNil(pciSriovAssignVirtualFunctionBars([], windows: [bar0]))
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(plans, windows: [bar0, bar0]))

    let shortWindow = PciSriovBarWindow(
      barIndex: 1, prefetchable: false, aperture: DeviceRange(base: 0xa000_0000, length: 8_192),
      perVirtualFunctionBytes: 4_096, systemPageBytes: 4_096)!
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(plans, windows: [shortWindow]))
    let differentPageWindow = PciSriovBarWindow(
      barIndex: 1, prefetchable: false, aperture: DeviceRange(base: 0xa000_0000, length: 49_152),
      perVirtualFunctionBytes: 16_384, systemPageBytes: 16_384)!
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(plans, windows: [bar0, differentPageWindow]))
    let overlappingWindow = PciSriovBarWindow(
      barIndex: 1, prefetchable: false, aperture: DeviceRange(base: 0x9000_1000, length: 12_288),
      perVirtualFunctionBytes: 4_096, systemPageBytes: 4_096)!
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(plans, windows: [bar0, overlappingWindow]))

    var wrongOrder = plans
    let first = wrongOrder[0]
    wrongOrder[0] = wrongOrder[1]
    wrongOrder[1] = first
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(wrongOrder, windows: [bar0]))
    var duplicate = plans
    duplicate[1] = PciVirtualFunctionNodePlan(index: 1, requester: 0x0318, deviceID: 0xbeef)
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(duplicate, windows: [bar0]))
    var mixedIdentity = plans
    mixedIdentity[2] = PciVirtualFunctionNodePlan(index: 2, requester: 0x031a, deviceID: 0xbee0)
    XCTAssertNil(pciSriovAssignVirtualFunctionBars(mixedIdentity, windows: [bar0]))
  }

  func testSriovEnablementReturnsExactOrderedEvidenceOrRefuses() {
    let c = capability()!
    let bar = PciSriovBar(barIndex: 0, prefetchable: false, perVirtualFunctionBytes: 4_096, assignedApertureBytes: 16_384)!
    let decision = pciSriovEnablement(
      capability: c, physicalFunction: 0x0308, count: 4,
      firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
      subordinateBus: 4, bars: [bar])
    XCTAssertEqual(
      decision,
      .enable(
        systemPageSize: 1, count: 4, bars: [bar],
        virtualFunctions: [
          PciVirtualFunctionNodePlan(index: 0, requester: 0x0318, deviceID: 0xbeef),
          PciVirtualFunctionNodePlan(index: 1, requester: 0x0319, deviceID: 0xbeef),
          PciVirtualFunctionNodePlan(index: 2, requester: 0x031a, deviceID: 0xbeef),
          PciVirtualFunctionNodePlan(index: 3, requester: 0x031b, deviceID: 0xbeef),
        ]))

    XCTAssertEqual(
      pciSriovEnablement(
        capability: c, physicalFunction: 0x0308, count: 4,
        firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
        subordinateBus: 2, bars: [bar]),
      .refuse)
    XCTAssertEqual(
      pciSriovEnablement(
        capability: c, physicalFunction: 0x0308, count: 5,
        firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
        subordinateBus: 4, bars: [bar]),
      .refuse)

    let bar2 = PciSriovBar(barIndex: 2, prefetchable: false, perVirtualFunctionBytes: 4_096, assignedApertureBytes: 16_384)!
    switch pciSriovEnablement(
      capability: c, physicalFunction: 0x0308, count: 4,
      firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
      subordinateBus: 4, bars: [bar2, bar])
    {
    case .enable(systemPageSize: _, count: _, bars: let admittedBars, virtualFunctions: _):
      XCTAssertEqual(admittedBars, [bar, bar2])
    case .refuse:
      XCTFail("distinct VF BAR evidence rejected")
    }
    XCTAssertEqual(
      pciSriovEnablement(
        capability: c, physicalFunction: 0x0308, count: 4,
        firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
        subordinateBus: 4, bars: [bar, bar]),
      .refuse)
    let wrongMemoryType = PciSriovBar(
      barIndex: 0, prefetchable: true, perVirtualFunctionBytes: 4_096,
      assignedApertureBytes: 16_384)!
    XCTAssertEqual(
      pciSriovEnablement(
        capability: c, physicalFunction: 0x0308, count: 4,
        firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
        subordinateBus: 4, bars: [wrongMemoryType]),
      .refuse)
    let wideLayout = PciSriovBarLayout(
      bars: PciSriovBarFacts(bar0: 4, bar1: 0x43, bar2: 0, bar3: 0, bar4: 0, bar5: 0))!
    let wideCapability = PciSriovCapability(
      migrationCapable: false, initialVFs: 8, totalVFs: 8,
      vfDeviceID: 0xbeef, supportedPageSizes: 1, vfBarLayout: wideLayout)!
    let highDwordBar = PciSriovBar(
      barIndex: 1, prefetchable: false, perVirtualFunctionBytes: 4_096,
      assignedApertureBytes: 16_384)!
    XCTAssertEqual(
      pciSriovEnablement(
        capability: wideCapability, physicalFunction: 0x0308, count: 4,
        firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 4_096,
        subordinateBus: 4, bars: [highDwordBar]),
      .refuse)

    let c16 = capability(pages: 1 << 2)!
    XCTAssertEqual(
      pciSriovEnablement(
        capability: c16, physicalFunction: 0x0308, count: 4,
        firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 16_384,
        subordinateBus: 4, bars: [bar]),
      .refuse)
    let aligned16 = PciSriovBar(
      barIndex: 0, prefetchable: false, perVirtualFunctionBytes: 16_384, assignedApertureBytes: 65_536)!
    switch pciSriovEnablement(
      capability: c16, physicalFunction: 0x0308, count: 4,
      firstVFOffset: 0x10, vfStride: 1, hostPageBytes: 16_384,
      subordinateBus: 4, bars: [aligned16])
    {
    case .enable(
      systemPageSize: let page, count: _, bars: let admittedBars, virtualFunctions: _):
      XCTAssertEqual(page, 1 << 2)
      XCTAssertEqual(admittedBars, [aligned16])
    case .refuse:
      XCTFail("system-page-aligned VF BAR evidence rejected")
    }
  }

  func testResizableBarEncodingAndValidationAreExact() {
    XCTAssertNil(PciResizableBar(barIndex: 6, supportedSizes: 1))
    XCTAssertNil(PciResizableBar(barIndex: 0, supportedSizes: 0))
    XCTAssertNotNil(PciResizableBar(barIndex: 0, supportedSizes: 1 << 20))
    XCTAssertNil(PciResizableBar(barIndex: 0, supportedSizes: 1 << 28))
    let bar = PciResizableBar(barIndex: 2, supportedSizes: 1 | (1 << 3) | (1 << 5))!
    XCTAssertEqual(PciResizableBar.bytes(forEncoding: 0), 1 << 20)
    XCTAssertEqual(PciResizableBar.bytes(forEncoding: 19), UInt64(1) << 39)
    XCTAssertEqual(PciResizableBar.bytes(forEncoding: 20), UInt64(1) << 40)
    XCTAssertEqual(PciResizableBar.bytes(forEncoding: 27), UInt64(1) << 47)
    XCTAssertNil(PciResizableBar.bytes(forEncoding: 28))
    XCTAssertEqual(PciResizableBar.encoding(forBytes: 8 << 20), 3)
    XCTAssertNil(PciResizableBar.encoding(forBytes: 3 << 20))
    XCTAssertEqual(PciResizableBar.encoding(forBytes: UInt64(1) << 47), 27)
    XCTAssertNil(PciResizableBar.encoding(forBytes: UInt64(1) << 48))
    XCTAssertTrue(bar.supports(bytes: 32 << 20))
    XCTAssertFalse(bar.supports(bytes: 2 << 20))
    let largestArchitected = PciResizableBar(barIndex: 0, supportedSizes: 1 << 27)!
    XCTAssertTrue(largestArchitected.supports(bytes: UInt64(1) << 47))
    XCTAssertFalse(largestArchitected.supports(bytes: UInt64(1) << 48))
  }

  func testResizableBarChoosesLargestPlatformSupportedGrowth() {
    let bar = PciResizableBar(barIndex: 2, supportedSizes: 1 | (1 << 3) | (1 << 5))!
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: bar, currentBytes: 8 << 20,
        platformMaximumBytes: 64 << 20, duringEnumeration: true),
      .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: bar, currentBytes: 8 << 20,
        platformMaximumBytes: (48 << 20) + 1, duringEnumeration: true),
      .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: bar, currentBytes: 32 << 20,
        platformMaximumBytes: 64 << 20, duringEnumeration: true),
      .alreadyLargest(bytes: 32 << 20))
    let wide = PciResizableBar(barIndex: 1, supportedSizes: 1 << 19)!
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: wide, currentBytes: 1 << 20,
        platformMaximumBytes: UInt64(1) << 40, duringEnumeration: true),
      .resize(barIndex: 1, encoding: 19, bytes: UInt64(1) << 39))
  }

  func testResizableBarShrinksToPlatformMaximumButNeverChangesAfterEnumeration() {
    let bar = PciResizableBar(barIndex: 2, supportedSizes: 1 | (1 << 3) | (1 << 5))!
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: bar, currentBytes: 64 << 20,
        platformMaximumBytes: 32 << 20, duringEnumeration: true),
      .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: bar, currentBytes: 8 << 20,
        platformMaximumBytes: 64 << 20, duringEnumeration: false),
      .leaveUnchanged)
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: bar, currentBytes: 7 << 20,
        platformMaximumBytes: 64 << 20, duringEnumeration: true),
      .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    let small = PciResizableBar(barIndex: 0, supportedSizes: 1 << 10)!
    XCTAssertEqual(
      pciResizableBarDecision(
        capability: small, currentBytes: 1 << 20,
        platformMaximumBytes: 1 << 20, duringEnumeration: true),
      .leaveUnchanged)
  }

  func testResizableBarDecisionConsumesTrustedEnumerationFactsExactly() {
    var entries = PciResizableBarEntrySet()
    XCTAssertTrue(entries.insert(PciResizableBarEntryFacts(
      controlOffset: 0x108,
      capabilityRawValue: 0x29 << 4,
      controlRawValue: 2 | 1 << 5 | 3 << 8,
      firstEntry: true, entryCount: 1)!))
    let capability = PciResizableBarCapabilityFacts(offset: 0x100, entries: entries)!
    let facts = PciResizableBarConfigurationFacts(capability: capability)

    XCTAssertEqual(
      pciResizableBarDecision(
        facts: facts, barIndex: 2, platformMaximumBytes: 64 << 20,
        duringEnumeration: true),
      .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    XCTAssertEqual(
      pciResizableBarDecision(
        facts: facts, barIndex: 1, platformMaximumBytes: 64 << 20,
        duringEnumeration: true),
      .leaveUnchanged)
    XCTAssertEqual(
      pciResizableBarDecision(
        facts: facts, barIndex: 2, platformMaximumBytes: 64 << 20,
        duringEnumeration: false),
      .leaveUnchanged)
    XCTAssertNil(PciResizableBarConfigurationFacts(capability: nil).capability)

    let vfCapability = PciResizableBarCapabilityFacts(
      offset: 0x100, entries: entries, virtualFunctions: true)!
    let vfFacts = PciResizableBarConfigurationFacts(
      capability: nil, vfCapability: vfCapability)
    XCTAssertEqual(
      pciVfResizableBarDecision(
        facts: vfFacts, barIndex: 2, platformMaximumBytes: 64 << 20,
        duringEnumeration: true),
      .resize(barIndex: 2, encoding: 5, bytes: 32 << 20))
    XCTAssertEqual(
      pciVfResizableBarDecision(
        facts: facts, barIndex: 2, platformMaximumBytes: 64 << 20,
        duringEnumeration: true),
      .leaveUnchanged)
  }
}

final class DeviceKitPciL12TimingTests: XCTestCase {
  private func capability(
    common: UInt8, powerScale: UInt8, powerValue: UInt8, supported: Bool = true
  ) -> UInt32 {
    (supported ? UInt32(0x10) : 0) | UInt32(common) << 8 | UInt32(powerScale) << 16
      | UInt32(powerValue) << 19
  }

  func testCapabilityRequiresL1SubstateSupportAndRejectsReservedPowerScale() {
    XCTAssertNil(PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 1, powerScale: 0, powerValue: 1, supported: false)))
    XCTAssertNil(PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 1, powerScale: 3, powerValue: 1)))
    let exact = PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 17, powerScale: 2, powerValue: 3))
    XCTAssertEqual(exact?.commonModeRestoreMicroseconds, 17)
    XCTAssertEqual(exact?.powerOnScale, 2)
    XCTAssertEqual(exact?.powerOnValue, 3)
    XCTAssertEqual(exact?.powerOnMicroseconds, 300)
  }

  func testTimingUsesLargestCommonModeAndPowerWithRoundedThreshold() {
    let upstream = PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 20, powerScale: 1, powerValue: 10))!
    let downstream = PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 35, powerScale: 2, powerValue: 1))!
    guard let program = pciL12TimingProgram(upstream: upstream, downstream: downstream)
    else { return XCTFail() }
    XCTAssertEqual(program.commonModeRestoreMicroseconds, 35)
    XCTAssertEqual(program.powerOnMicroseconds, 100)
    XCTAssertEqual(program.thresholdNanoseconds, 141_000)
    // Equal T_POWER_ON times choose the downstream encoding (scale 2,
    // value 1); 141 µs rounds up to 138 × 1024 ns at threshold scale 2.
    XCTAssertEqual(program.control2, 2 | 1 << 3)
    XCTAssertEqual(program.control1, 35 << 8 | 138 << 16 | 2 << 29)
  }

  func testThresholdEncodingUsesExactScaleBoundariesAndRounding() {
    let zero = PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 0, powerScale: 0, powerValue: 0))!
    guard let zeroProgram = pciL12TimingProgram(upstream: zero, downstream: zero)
    else { return XCTFail() }
    // 6 µs is above the 1 ns scale's 1023 ns range, so it rounds upward
    // into 188 × 32 ns at scale 1.
    XCTAssertEqual(zeroProgram.control1, 188 << 16 | 1 << 29)

    let maximum = PciL1SubstateTimingCapability(capabilityWord: capability(
      common: 255, powerScale: 2, powerValue: 31))!
    guard let maximumProgram = pciL12TimingProgram(upstream: maximum, downstream: maximum)
    else { return XCTFail() }
    XCTAssertEqual(maximumProgram.thresholdNanoseconds, 3_361_000)
    // 3,361 µs exceeds the 1024 ns scale's range and rounds upward to
    // 103 × 32,768 ns at scale 3.
    XCTAssertEqual(maximumProgram.control1, 255 << 8 | 103 << 16 | 3 << 29)
  }
}

final class DeviceKitPciSvaFeatureTests: XCTestCase {
  private func capabilities(
    ats: Bool = true, pri: Bool = true, pasid: Bool = true,
    pasidWidth: UInt8 = 20, priCapacity: UInt32 = 32
  ) -> PciSvaCapabilities {
    PciSvaCapabilities(
      ats: ats ? PciAtsCapability() : nil,
      pri: pri ? PciPriCapability(outstandingPageRequestCapacity: priCapacity) : nil,
      pasid: pasid ? PciPasidCapability(maximumWidthBits: pasidWidth) : nil)
  }

  private func platform(
    ats: Bool = true, pri: Bool = true, pasidWidth: UInt8 = 20,
    acsBlocks: Bool = false
  ) -> PciSvaPlatformSupport {
    guard let platform = PciSvaPlatformSupport(
      supportsAts: ats, supportsPri: pri, pasidWidthBits: pasidWidth,
      acsBlocksTranslation: acsBlocks)
    else { fatalError("malformed test platform") }
    return platform
  }

  func testCapabilityValidationRejectsZeroOrOversizedEvidence() {
    XCTAssertNil(PciPriCapability(outstandingPageRequestCapacity: 0))
    XCTAssertNotNil(PciPriCapability(outstandingPageRequestCapacity: 1))
    XCTAssertNil(PciPasidCapability(maximumWidthBits: 0))
    XCTAssertNotNil(PciPasidCapability(maximumWidthBits: 1))
    XCTAssertNotNil(PciPasidCapability(maximumWidthBits: 20))
    XCTAssertNil(PciPasidCapability(maximumWidthBits: 21))
    XCTAssertNil(
      PciSvaPlatformSupport(
        supportsAts: true, supportsPri: true, pasidWidthBits: 21,
        acsBlocksTranslation: false))
    XCTAssertNil(PciSvaEnablement(pasidWidthBits: 0, outstandingPageRequests: 1))
    XCTAssertNil(PciSvaEnablement(pasidWidthBits: 21, outstandingPageRequests: 1))
    XCTAssertNil(PciSvaEnablement(pasidWidthBits: 1, outstandingPageRequests: 0))
    XCTAssertNotNil(PciSvaEnablement(pasidWidthBits: 1, outstandingPageRequests: 1))
  }

  func testFamilyWithoutSvaNeedDoesNotRequireCapabilities() {
    XCTAssertEqual(
      pciSvaFeatureDecision(
        familyNeedsSva: false,
        capabilities: capabilities(ats: false, pri: false, pasid: false),
        platform: platform(ats: false, pri: false, pasidWidth: 0),
        requestedOutstandingPageRequests: 0),
      .notRequired)
  }

  func testEnablementChoosesWidestCommonPasidWidthAndExactSteps() {
    let decision = pciSvaFeatureDecision(
      familyNeedsSva: true,
      capabilities: capabilities(pasidWidth: 20, priCapacity: 64),
      platform: platform(pasidWidth: 16),
      requestedOutstandingPageRequests: 17)
    XCTAssertEqual(
      decision,
      .enable(
        PciSvaEnablement(pasidWidthBits: 16, outstandingPageRequests: 17)!))
    guard case .enable(let plan) = decision else { return XCTFail("not enabled") }
    XCTAssertEqual(
      plan.enableSteps,
      [.programPasidWidth, .enablePasid, .allocatePageRequests, .enablePageRequests,
       .enableAddressTranslation])
    XCTAssertEqual(
      plan.disableSteps,
      [.disableAddressTranslation, .disablePageRequests, .releasePageRequestAllocation,
       .disablePasid])
  }

  func testEveryIndependentDefectIsReportedInCanonicalOrder() {
    XCTAssertEqual(
      pciSvaFeatureDecision(
        familyNeedsSva: true,
        capabilities: capabilities(ats: false, pri: false, pasid: false),
        platform: platform(ats: false, pri: false, pasidWidth: 0, acsBlocks: true),
        requestedOutstandingPageRequests: 0),
      .unavailable([
        .missingAts, .atsUnsupportedByPlatform,
        .missingPri, .priUnsupportedByPlatform,
        .missingPasid, .pasidUnsupportedByPlatform,
        .acsBlocksTranslation, .invalidPageRequestAllocation,
      ]))
  }

  func testMalformedPageAllocationIsRejectedAgainstExactCapacity() {
    let exact = capabilities(priCapacity: 8)
    XCTAssertEqual(
      pciSvaFeatureDecision(
        familyNeedsSva: true, capabilities: exact, platform: platform(),
        requestedOutstandingPageRequests: 0),
      .unavailable([.invalidPageRequestAllocation]))
    XCTAssertEqual(
      pciSvaFeatureDecision(
        familyNeedsSva: true, capabilities: exact, platform: platform(),
        requestedOutstandingPageRequests: 9),
      .unavailable([.invalidPageRequestAllocation]))
    guard case .enable(let plan) = pciSvaFeatureDecision(
      familyNeedsSva: true, capabilities: exact, platform: platform(),
      requestedOutstandingPageRequests: 8)
    else { return XCTFail("capacity exactly refused") }
    XCTAssertEqual(plan.outstandingPageRequests, 8)
  }
}
