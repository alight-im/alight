import TarwinDevice
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct ConfigBackend: SlotConfigSpace {
  var reads = 0
  var writes = 0
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    // The adapter must replace, not consult, backend policy. Returning an
    // unsafe all-writable policy here proves the delegation direction.
    ConfigPolicy(writable: 0xffff_ffff, plainReadWrite: true)
  }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply {
    reads += 1
    return .value(0x1234)
  }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    writes += 1
    return true
  }
}

final class PciConfigWriteFilterTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func writable(
    _ offset: UInt32, _ width: UInt32, _ mask: UInt32 = 0xffff_ffff
  ) -> PciWritableConfigRegister {
    guard let register = PciWritableConfigRegister(
      offset: offset, width: width, writableMask: mask)
    else {
      XCTFail("writable register rejected")
      fatalError()
    }
    return register
  }

  private func filter(
    headerType: UInt8 = 0,
    security: [PciConfigSecurityCapability] = [],
    writable: [PciWritableConfigRegister]
  ) -> PciConfigWriteFilter {
    guard let filter = PciConfigWriteFilter(
      headerType: headerType, securityCapabilities: security, writableRegisters: writable)
    else {
      XCTFail("filter rejected")
      fatalError()
    }
    return filter
  }

  func testWritableRegisterShapeValidation() {
    XCTAssertNotNil(PciWritableConfigRegister(offset: 0x40, width: 1, writableMask: 0xff))
    XCTAssertNotNil(PciWritableConfigRegister(offset: 0x42, width: 2, writableMask: 0xffff))
    XCTAssertNotNil(PciWritableConfigRegister(offset: 0x44, width: 4, writableMask: 0xffff_ffff))
    XCTAssertNil(PciWritableConfigRegister(offset: 0x41, width: 2, writableMask: 1))
    XCTAssertNil(PciWritableConfigRegister(offset: 0x42, width: 3, writableMask: 1))
    XCTAssertNil(PciWritableConfigRegister(offset: 0x40, width: 1, writableMask: 0))
    XCTAssertNil(PciWritableConfigRegister(offset: 0x40, width: 1, writableMask: 0x100))
    XCTAssertNil(PciWritableConfigRegister(offset: 4096, width: 4, writableMask: 1))
  }

  func testStandardHeaderProtectsBarsAndBusNumbers() {
    let endpoint = filter(writable: [])
    XCTAssertFalse(endpoint.bytesAreOutsideProtectedExtents(offset: 0x10, width: 4))
    XCTAssertFalse(endpoint.bytesAreOutsideProtectedExtents(offset: 0x24, width: 4))
    XCTAssertTrue(endpoint.bytesAreOutsideProtectedExtents(offset: 0x28, width: 4))

    let bridge = filter(headerType: 1, writable: [])
    XCTAssertFalse(bridge.bytesAreOutsideProtectedExtents(offset: 0x10, width: 4))
    XCTAssertFalse(bridge.bytesAreOutsideProtectedExtents(offset: 0x18, width: 1))
    XCTAssertFalse(bridge.bytesAreOutsideProtectedExtents(offset: 0x19, width: 1))
    XCTAssertFalse(bridge.bytesAreOutsideProtectedExtents(offset: 0x1a, width: 1))
  }

  func testSecurityCapabilitiesProtectMediatedRegisterBlocks() {
    guard let acs = PciConfigSecurityCapability(kind: .acs, offset: 0x100),
      let ats = PciConfigSecurityCapability(kind: .ats, offset: 0x120),
      let pri = PciConfigSecurityCapability(kind: .pri, offset: 0x140),
      let pasid = PciConfigSecurityCapability(kind: .pasid, offset: 0x160),
      let aer = PciConfigSecurityCapability(kind: .advancedError, offset: 0x180)
    else { return XCTFail("security capabilities rejected") }
    let filter = filter(security: [acs, ats, pri, pasid, aer], writable: [])
    for offset in [UInt32(0x100), 0x104, 0x120, 0x124, 0x140, 0x144, 0x160, 0x164] {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
    for offset in stride(from: UInt32(0x180), through: 0x1c4, by: 4) {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
    XCTAssertTrue(filter.bytesAreOutsideProtectedExtents(offset: 0x108, width: 4))
    XCTAssertTrue(filter.bytesAreOutsideProtectedExtents(offset: 0x1c8, width: 4))
  }

  func testSriovProtectionCoversTheFixedRegisterBlockExactly() {
    guard let sriov = PciConfigSecurityCapability(kind: .sriov, offset: 0x200)
    else { return XCTFail("SR-IOV capability rejected") }
    XCTAssertEqual(sriov.protectedBytes.length, 0x40)
    XCTAssertNotNil(PciConfigSecurityCapability(kind: .sriov, offset: 0xfc0))
    XCTAssertNil(PciConfigSecurityCapability(kind: .sriov, offset: 0xfc4))

    let filter = filter(security: [sriov], writable: [])
    for offset in stride(from: UInt32(0x200), through: 0x23c, by: 4) {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
    XCTAssertTrue(filter.bytesAreOutsideProtectedExtents(offset: 0x240, width: 4))
  }

  func testL1SubstateProtectionCoversTheFixedRegisterBlockExactly() {
    guard let l1Substate = PciConfigSecurityCapability(kind: .l1Substate, offset: 0x240)
    else { return XCTFail("L1 PM Substates capability rejected") }
    XCTAssertEqual(l1Substate.protectedBytes.length, 0x10)
    XCTAssertNotNil(PciConfigSecurityCapability(kind: .l1Substate, offset: 0xff0))
    XCTAssertNil(PciConfigSecurityCapability(kind: .l1Substate, offset: 0xff4))

    let filter = filter(security: [l1Substate], writable: [])
    for offset in stride(from: UInt32(0x240), through: 0x24c, by: 4) {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
    XCTAssertTrue(filter.bytesAreOutsideProtectedExtents(offset: 0x250, width: 4))
  }

  func testAerProtectionCoversTheFixedTlpPrefixLogBlockExactly() {
    guard let rootAer = PciConfigSecurityCapability(
      kind: .advancedError, offset: 0x180, protectsRootErrorRegisters: true),
      let endpointAer = PciConfigSecurityCapability(kind: .advancedError, offset: 0x180)
    else { return XCTFail("AER capabilities rejected") }
    XCTAssertEqual(rootAer.protectedBytes.length, 0x48)
    XCTAssertEqual(endpointAer.protectedBytes.length, 0x48)
    XCTAssertNil(
      PciConfigSecurityCapability(kind: .acs, offset: 0x100, protectsRootErrorRegisters: true))
    XCTAssertNil(
      PciConfigSecurityCapability(
        kind: .advancedError, offset: 0xfbc, protectsRootErrorRegisters: true))
    XCTAssertNotNil(
      PciConfigSecurityCapability(
        kind: .advancedError, offset: 0xfb8, protectsRootErrorRegisters: true))

    let filter = filter(security: [rootAer], writable: [])
    for offset in stride(from: UInt32(0x180), through: 0x1c4, by: 4) {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
    XCTAssertTrue(filter.bytesAreOutsideProtectedExtents(offset: 0x1c8, width: 4))
  }

  func testScanRejectsAHeaderInsideTheFixedAerRegisterBlock() {
    func header(_ id: UInt32, next: UInt32 = 0) -> UInt32 {
      id | (1 << 16) | (next << 20)
    }
    let chain: (UInt32, UInt32) -> UInt32? = { offset, _ in
      switch offset {
      case 0x100: return header(0x0001, next: 0x130)
      case 0x130: return header(0x000f)
      default: return nil
      }
    }
    // AER's fixed version-one register map owns TLP Prefix Log bytes through
    // 0x147 for this capability; putting another capability header at 0x130
    // is overlapping evidence whether or not root-error registers exist.
    for rootErrorRegisters in [false, true] {
      if case .failure(let rejection) = PciConfigWriteFilter.scanSecurityCapabilities(
        read: chain, rootErrorRegisters: rootErrorRegisters)
      {
        XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
      } else { XCTFail("capability inside the fixed AER register block accepted") }
    }

    switch PciConfigWriteFilter.scanSecurityCapabilities(
      read: { offset, _ in offset == 0x100 ? header(0x0001) : nil },
      rootErrorRegisters: true)
    {
    case .success(let capabilities):
      XCTAssertEqual(capabilities.count, 1)
      XCTAssertTrue(capabilities[0].protectsRootErrorRegisters)
      XCTAssertEqual(capabilities[0].protectedBytes.length, 0x48)
    case .failure(let rejection):
      XCTFail("root-error receiver scan rejected: \(rejection)")
    }
  }

  func testMalformedOrDuplicateSecurityCapabilitiesRejectFilter() {
    XCTAssertNil(PciConfigSecurityCapability(kind: .acs, offset: 0xfc))
    XCTAssertNil(PciConfigSecurityCapability(kind: .acs, offset: 0x101))
    XCTAssertNil(PciConfigSecurityCapability(kind: .acs, offset: 0xffc))
    XCTAssertNil(PciConfigSecurityCapability(kind: .advancedError, offset: 0xff8))
    guard let first = PciConfigSecurityCapability(kind: .acs, offset: 0x100),
      let duplicate = PciConfigSecurityCapability(kind: .ats, offset: 0x100),
      let overlapping = PciConfigSecurityCapability(kind: .pri, offset: 0x104)
    else { return XCTFail("security capabilities rejected") }
    XCTAssertNil(
      PciConfigWriteFilter(
        headerType: 0, securityCapabilities: [first, duplicate], writableRegisters: []))
    XCTAssertNil(
      PciConfigWriteFilter(
        headerType: 0, securityCapabilities: [first, overlapping], writableRegisters: []))
  }

  func testExactClassifiedRegisterIsTheOnlyPlainWritableAccess() {
    let register = writable(0x80, 4, 0x0000_00ff)
    let filter = filter(writable: [register])
    XCTAssertEqual(
      filter.policy(offset: 0x80, width: 4),
      ConfigPolicy(writable: 0x0000_00ff, plainReadWrite: true))
    XCTAssertEqual(filter.policy(offset: 0x80, width: 1), ConfigPolicy(writable: 0, plainReadWrite: false))
    XCTAssertEqual(filter.policy(offset: 0x84, width: 4), ConfigPolicy(writable: 0, plainReadWrite: false))

    XCTAssertTrue(pciConfigWriteAllowed(0x80, 4, 0x12, 0xff, 0, true))
    XCTAssertFalse(pciConfigWriteAllowed(0x80, 4, 0x100, 0xff, 0, true))
    XCTAssertFalse(pciConfigWriteAllowed(0x80, 4, 1, 0xff, 0, false))
  }

  func testSecurityCapabilityScanFindsAndSortsIsolationCapabilities() {
    func header(_ id: UInt32, version: UInt32 = 1, next: UInt32 = 0) -> UInt32 {
      id | (version << 16) | (next << 20)
    }
    let space: [UInt32: UInt32] = [
      0x100: header(0x000f, next: 0x180),  // ATS first in the chain
      0x180: header(0x0001, next: 0x140),  // AER joins the mediated failure-ownership set
      0x140: header(0x000d, next: 0x1c0),  // ACS at a lower later offset
      0x1c0: header(0x001b),  // PASID terminal
    ]
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      XCTAssertEqual(width, 4)
      return space[offset]
    }) {
    case .success(let capabilities):
      XCTAssertEqual(capabilities.map(\.kind), [.ats, .acs, .advancedError, .pasid])
      XCTAssertEqual(capabilities.map(\.offset), [0x100, 0x140, 0x180, 0x1c0])
    case .failure(let rejection):
      XCTFail("scan rejected valid chain: \(rejection)")
    }
  }

  func testSecurityCapabilityScanRejectsUnknownOwnedCapabilityVersion() {
    // Version one is the only register contract the kernel implements. This
    // matters even for ACS, whose control is programmed directly from the
    // scan rather than through a separate feature-body decoder.
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, _ in
      offset == 0x100 ? 0x000d | (2 << 16) : nil
    }) {
    case .failure(.malformedExtendedCapabilityList): break
    case .failure(let rejection): XCTFail("version-two ACS produced \(rejection)")
    case .success: XCTFail("version-two ACS admitted as version-one evidence")
    }
  }

  func testSecurityCapabilityScanRejectsDuplicateOwnedCapabilities() {
    func header(_ id: UInt32, next: UInt32 = 0) -> UInt32 { id | (1 << 16) | (next << 20) }
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, _ in
      switch offset {
      case 0x100: return header(0x000d, next: 0x140)
      case 0x140: return header(0x000d)
      default: return nil
      }
    }) {
    case .failure(.duplicateCapabilities): break
    case .failure(let rejection): XCTFail("duplicate ACS produced \(rejection)")
    case .success: XCTFail("duplicate ACS capabilities admitted")
    }

    // Repetition is not intrinsically malformed for unknown capabilities;
    // only the architecture-unique security capabilities have singleton
    // ownership. Unknown repetition therefore still terminates as an empty
    // protected list.
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, _ in
      switch offset {
      case 0x100: return header(0x000b, next: 0x140)
      case 0x140: return header(0x000b)
      default: return nil
      }
    }) {
    case .success(let capabilities): XCTAssertTrue(capabilities.isEmpty)
    case .failure(let rejection): XCTFail("repeated unknown capabilities rejected: \(rejection)")
    }
  }

  func testSecurityCapabilityScanEmptyMalformedAndCyclicChains() {
    func header(_ id: UInt32, next: UInt32 = 0) -> UInt32 { id | (1 << 16) | (next << 20) }
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { _, _ in 0 }) {
    case .success(let capabilities): XCTAssertTrue(capabilities.isEmpty)
    case .failure(let rejection): XCTFail("empty scan rejected: \(rejection)")
    }
    if case .failure(let rejection) = PciConfigWriteFilter.scanSecurityCapabilities(read: { _, _ in nil }) {
      XCTAssertEqual(rejection, .malformedConfigurationRead)
    } else { XCTFail("missing first header accepted") }

    for next in [UInt32(0x40), 0x101, 0xffd] {
      if case .failure(let rejection) = PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, _ in
        offset == 0x100 ? header(0x000d, next: next) : header(0x000f)
      }) {
        XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
      } else { XCTFail("malformed next \(String(next, radix: 16)) accepted") }
    }

    if case .failure(let rejection) = PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, _ in
      switch offset {
      case 0x100: return header(0x000d, next: 0x140)
      case 0x140: return header(0x000f, next: 0x100)
      default: return nil
      }
    }) {
      XCTAssertEqual(rejection, .capabilityListCycle)
    } else { XCTFail("cyclic chain accepted") }

    if case .failure(let rejection) = PciConfigWriteFilter.scanSecurityCapabilities(read: { _, _ in
      header(0xffff)
    }) {
      XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
    } else { XCTFail("reserved capability ID accepted") }

    if case .failure(let rejection) = PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, _ in
      switch offset {
      case 0x100: return header(0x000d, next: 0x104)
      case 0x104: return header(0x0001)
      default: return nil
      }
    }) {
      XCTAssertEqual(rejection, .malformedExtendedCapabilityList)
    } else { XCTFail("overlapping security capabilities accepted") }
  }

  func testFilteredSlotConfigSpaceSuppliesKernelPolicyAndDelegatesAccess() {
    let register = writable(0x80, 4, 0xff)
    var space = FilteredSlotConfigSpace(
      backend: ConfigBackend(), writeFilter: filter(writable: [register]))
    XCTAssertEqual(
      space.policy(offset: 0x80, width: 4), ConfigPolicy(writable: 0xff, plainReadWrite: true))
    XCTAssertEqual(space.policy(offset: 0x84, width: 4), ConfigPolicy(writable: 0, plainReadWrite: false))
    XCTAssertEqual(space.read(offset: 0x80, width: 4), .value(0x1234))
    XCTAssertTrue(space.write(offset: 0x80, width: 4, value: 1))
    XCTAssertEqual(space.backend.reads, 1)
    XCTAssertEqual(space.backend.writes, 1)
  }

  func testWritableRegisterCannotOverlapProtectedOrAnotherWritableBytes() {
    guard let ats = PciConfigSecurityCapability(kind: .ats, offset: 0x100) else {
      return XCTFail("security capability rejected")
    }
    // Standard BAR protection.
    XCTAssertNil(
      PciConfigWriteFilter(
        headerType: 0, securityCapabilities: [], writableRegisters: [writable(0x24, 4)]))
    // Security-capability protection.
    XCTAssertNil(
      PciConfigWriteFilter(
        headerType: 0, securityCapabilities: [ats], writableRegisters: [writable(0x104, 4)]))
    // Two classified writable registers may be adjacent but never overlap.
    let first = writable(0x80, 4)
    let second = writable(0x84, 4)
    XCTAssertNotNil(
      PciConfigWriteFilter(
        headerType: 0, securityCapabilities: [], writableRegisters: [first, second]))
    XCTAssertNil(
      PciConfigWriteFilter(
        headerType: 0, securityCapabilities: [], writableRegisters: [first, writable(0x82, 2, 0xffff)]))
  }

  func testUnknownHeaderTypeFailsClosedAcrossTypeSpecificHeader() {
    let filter = filter(headerType: 0x7f, writable: [])
    for offset in stride(from: UInt32(0x10), through: 0x3c, by: 4) {
      XCTAssertFalse(filter.bytesAreOutsideProtectedExtents(offset: offset, width: 4))
    }
  }

  /// Configuration writes are rare beside MMIO, but the filter is on a
  /// driver-visible syscall path and must not become a scan of the largest
  /// representable ordinary-register inventory. The start bitmap and its
  /// running counts keep a hit flat as unrelated classified registers grow.
  func testPolicyLookupBenchmarkAtConfigurationScale() {
    func populated(_ count: Int) -> PciConfigWriteFilter {
      var registers: [PciWritableConfigRegister] = []
      registers.reserveCapacity(count)
      for index in 0..<count {
        let offset = UInt32(0x40 + index * 4)
        guard let register = PciWritableConfigRegister(
          offset: offset, width: 4, writableMask: 0xffff_ffff)
        else {
          XCTFail("benchmark register rejected")
          fatalError()
        }
        registers.append(register)
      }
      return filter(writable: registers)
    }
    func measure(_ filter: PciConfigWriteFilter, hitOffset: UInt32, iterations: Int) -> UInt64 {
      var writableHits = 0
      var unprotectedHits = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        if filter.policy(offset: hitOffset, width: 4).writable != 0 { writableHits += 1 }
        if filter.bytesAreOutsideProtectedExtents(offset: hitOffset - 4, width: 4) {
          unprotectedHits += 1
        }
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(writableHits, iterations)
      XCTAssertEqual(unprotectedHits, iterations)
      return end - start
    }

    // 64 and 1,008 contiguous dword classifications are the small and
    // practically complete extents of the 4 KiB configuration page after the
    // standard header. Query the final register in both shapes.
    let iterations = 2_048
    let small = measure(populated(64), hitOffset: 0x40 + 63 * 4, iterations: iterations)
    let large = measure(populated(1008), hitOffset: 0xffc, iterations: iterations)
    print("pci config filter benchmark: \(small) ns small, \(large) ns large for \(iterations) queries")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "configuration policy lookup grew toward a scan of the writable-register inventory")
  }
}
