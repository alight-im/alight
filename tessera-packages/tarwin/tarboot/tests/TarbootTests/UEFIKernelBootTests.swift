import Testing
@testable import Tarboot

@Test func uefiWholePageCountRoundsOnlyNonemptyRepresentableSizes() {
  #expect(uefiWholePageCount(bytes: 0) == nil)
  for bytes: UInt64 in [1, 4095, 4096, 4097, 8192] {
    guard let pages = uefiWholePageCount(bytes: bytes) else {
      Issue.record("representable file size has no page count")
      continue
    }
    #expect(UInt64(pages) * 4096 >= bytes)
    #expect(UInt64(pages - 1) * 4096 < bytes)
  }
  let maximumCount = UInt64(UInt.max >> 12)
  #expect(uefiWholePageCount(bytes: maximumCount * 4096) == UInt(maximumCount))
  #expect(uefiWholePageCount(bytes: maximumCount * 4096 + 1) == nil)
}

@Test func uefiHandoffAllocationAlwaysCoversTheWorstCasePinnedSplits() {
  #expect(uefiHandoffPageCount(regionCapacity: 0) == nil)
  for capacity in [1, 2, 32, 256, 4096] {
    guard let pages = uefiHandoffPageCount(regionCapacity: capacity) else {
      Issue.record("representable memory-map capacity has no handoff geometry")
      continue
    }
    let allocation = UInt(pages) * 4096
    #expect(allocation >= 8192)
    #expect(allocation - 4096 >= UInt(32 * (capacity + 8)))
  }
  #expect(uefiHandoffPageCount(regionCapacity: (Int.max - 4096) / 32 - 7) == nil)
}

@Test func loaderDataCopyOwnershipMayCrossAdjacentDescriptorsOnly() {
  let p = UInt64(4096)
  func region(_ base: UInt64, type: UInt32 = 2, attributes: UInt64 = 8) -> FirmwareRegion {
    FirmwareRegion(base: base, length: p, type: type, attributes: attributes)
  }
  func covered(_ regions: [FirmwareRegion], base: UInt64 = p, length: UInt64 = 2 * p) -> Bool {
    regions.withUnsafeBufferPointer {
      piecewiseLoaderDataCoverage(base: base, length: length, in: $0)
    }
  }

  let adjacent = [region(p), region(2 * p)]
  #expect(covered(adjacent))
  #expect(covered(adjacent, base: p, length: p))

  var hole = adjacent
  hole[1] = region(3 * p)
  #expect(!covered(hole))

  var conventional = adjacent
  conventional[1] = region(2 * p, type: 7)
  #expect(!covered(conventional))

  var readProtected = adjacent
  readProtected[1] = region(2 * p, attributes: 8 | 0x2000)
  #expect(!covered(readProtected))

  #expect(!covered(adjacent, base: p, length: 0))
  #expect(!covered(adjacent, base: UInt64.max - p + 1, length: p))
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  private typealias BootPairRelease = @convention(c) (UInt64, UInt) -> UInt
  private typealias BootPairMap = @convention(c) (
    UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
    UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
  ) -> UInt
  private typealias BootPairExit = @convention(c) (UnsafeRawPointer, UInt) -> UInt

  nonisolated(unsafe) private var bootPairReleaseCalls: [(base: UInt64, count: UInt)] = []
  nonisolated(unsafe) private var bootPairReleaseRefusedBase: UInt64 = 0

  private let bootPairRelease: BootPairRelease = { base, count in
    bootPairReleaseCalls.append((base, count))
    return base == bootPairReleaseRefusedBase ? 1 : 0
  }
  private let bootPairMap: BootPairMap = { _, _, _, _, _ in 1 }
  private let bootPairExit: BootPairExit = { _, _ in 1 }

  private func bootPairTableHeader(_ bytes: UnsafeMutableRawBufferPointer, _ signature: UInt64) {
    bytes.storeBytes(of: signature, as: UInt64.self)
    bytes.storeBytes(of: UInt32(bytes.count), toByteOffset: 12, as: UInt32.self)
    var crc = UInt32.max
    for byte in bytes {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
    }
    bytes.storeBytes(of: ~crc, toByteOffset: 16, as: UInt32.self)
  }

  private func withBootPairFirmware<R>(
    _ body: (borrowing FirmwareBootServices) throws -> R
  ) rethrows -> R? {
    var boot = [UInt64](repeating: 0, count: 41)
    var system = [UInt64](repeating: 0, count: 15)
    var image: UInt = 0
    return try boot.withUnsafeMutableBytes { bootBytes in
      bootBytes.storeBytes(of: bootPairRelease, toByteOffset: 48, as: BootPairRelease.self)
      bootBytes.storeBytes(of: bootPairMap, toByteOffset: 56, as: BootPairMap.self)
      bootBytes.storeBytes(of: bootPairExit, toByteOffset: 232, as: BootPairExit.self)
      bootPairTableHeader(bootBytes, 0x5652_4553_544f_4f42)
      return try system.withUnsafeMutableBytes { systemBytes in
        systemBytes.storeBytes(
          of: bootBytes.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
        bootPairTableHeader(systemBytes, 0x5453_5953_2049_4249)
        return try withUnsafePointer(to: &image) { imagePointer in
          guard let firmware = FirmwareBootServices(
            image: UnsafeRawPointer(imagePointer), system: systemBytes.baseAddress!)
          else { return nil }
          return try body(firmware)
        }
      }
    }
  }

  private func bootPairForReleaseTest(
    archiveBase: UInt64, signatureBase: UInt64
  ) -> UEFIBootSetPair {
    UEFIBootSetPair(
      archivePages: FirmwareBootServices.LoaderPages(base: archiveBase, count: 2),
      archiveBytes: 5000,
      signaturePages: FirmwareBootServices.LoaderPages(base: signatureBase, count: 1),
      signatureBytes: 300)
  }

  @Test func uefiOverlayRefusalIsExactAndChargeableUnlikeMachinePreparationFailure() {
    for overlayRefused in [false, true] {
      let outcome = uefiMeasuredKernelPreparationFailure(
        .handoffPreparationRefused, deviceTreeOverlayRefused: overlayRefused)
      if overlayRefused {
        guard case .deviceTreeOverlayRefused = outcome else {
          Issue.record("an overlay refusal was erased as generic preparation failure")
          continue
        }
      } else {
        guard case .handoffPreparationRefused = outcome else {
          Issue.record("a machine preparation failure acquired overlay provenance")
          continue
        }
      }
      #expect(
        uefiPreparationChargesRefusedBootSet(
          .handoffPreparationRefused, deviceTreeOverlayRefused: overlayRefused)
          == overlayRefused)
    }

    for preparation in [KernelBootPreparation.rollback, .slotMismatch,
      .authenticationRefused(.archiveSignatureInvalid)]
    {
      #expect(uefiPreparationChargesRefusedBootSet(preparation, deviceTreeOverlayRefused: false))
    }
    #expect(
      !uefiPreparationChargesRefusedBootSet(
        .kernelReservationUnavailable, deviceTreeOverlayRefused: false))
  }

  @Test func rejectedUEFIBootSetPairReturnsBothOwnedReservations() {
    let archiveBase = UInt64(0x20_0000)
    let signatureBase = UInt64(0x40_0000)
    bootPairReleaseCalls = []
    bootPairReleaseRefusedBase = 0
    let released = withBootPairFirmware { firmware in
      releaseUEFIBootSetPair(
        firmware: firmware,
        pair: bootPairForReleaseTest(archiveBase: archiveBase, signatureBase: signatureBase))
    }
    #expect(released == true)
    #expect(bootPairReleaseCalls.count == 2)
    #expect(bootPairReleaseCalls.contains { $0.base == archiveBase && $0.count == 2 })
    #expect(bootPairReleaseCalls.contains { $0.base == signatureBase && $0.count == 1 })
  }

  @Test func rejectedUEFIBootSetPairAttemptsTheSecondReleaseWhenTheFirstFails() {
    let archiveBase = UInt64(0x60_0000)
    let signatureBase = UInt64(0x80_0000)
    bootPairReleaseCalls = []
    bootPairReleaseRefusedBase = signatureBase
    let released = withBootPairFirmware { firmware in
      releaseUEFIBootSetPair(
        firmware: firmware,
        pair: bootPairForReleaseTest(archiveBase: archiveBase, signatureBase: signatureBase))
    }
    #expect(released == false)
    #expect(bootPairReleaseCalls.count == 2)
    #expect(bootPairReleaseCalls.contains { $0.base == archiveBase && $0.count == 2 })
    #expect(bootPairReleaseCalls.contains { $0.base == signatureBase && $0.count == 1 })
  }
#endif
