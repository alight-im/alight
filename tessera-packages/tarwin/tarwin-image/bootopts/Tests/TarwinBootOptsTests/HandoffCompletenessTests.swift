import TarwinBoot
import TarwinBootOpts
import TarwinImage
import Testing

let testImageBytes: UInt64 = 0x8000
let testBlockAddress: UInt64 = 0x2_0000

func testGeometry(_ architecture: KernelImageArchitecture = .x64, alignment: UInt64 = 4096)
  -> KernelImagePlacementGeometry
{
  KernelImagePlacementGeometry(
    architecture: architecture, bytes: testImageBytes, alignment: alignment)!
}

func handoffInfo() -> BootInfo {
  var info = emptyBootInfo()
  let train = TarwinTrainVersion.current
  info.year = train.year
  info.month = train.month
  info.week = train.week
  info.mapAddress = 0x2_1000
  info.deviceTree = 0x3_0000
  info.bootSet = 0x4_0000
  info.bootSetSize = 0x5000
  info.entropy0 = 1
  info.kernelVirtual = kernelImagePosition(.x64, index: 7)!
  info.kernelPhysical = 0x5_0000
  return info
}

func handoffRegions(framebuffer: Bool = false, panic: Bool = false) -> [PhysicalRegion] {
  var regions = [
    PhysicalRegion(base: 0x2_0000, length: 0x3000, kind: 8, attributes: 0),
    PhysicalRegion(base: 0x3_0000, length: 0x1000, kind: 1, attributes: 0),
    PhysicalRegion(base: 0x4_0000, length: 0x5000, kind: 7, attributes: 0),
    PhysicalRegion(base: 0x5_0000, length: testImageBytes, kind: 1, attributes: 0),
  ]
  if framebuffer {
    regions.append(PhysicalRegion(base: 0x6_0000, length: 0x1000, kind: 1, attributes: 0))
  }
  if panic {
    regions.append(PhysicalRegion(base: 0x7_0000, length: 0x1000, kind: 9, attributes: 0))
  }
  return regions.sorted { $0.base < $1.base }
}

private func validate(
  _ info: BootInfo, _ regions: [PhysicalRegion]
) -> Result<KernelHandoffAdmission, KernelHandoffRejection> {
  var copy = info
  copy.mapCount = UInt64(regions.count)
  return validateKernelHandoffStructure(
    info: copy, geometry: testGeometry(),
    blockAddress: testBlockAddress, regionCount: UInt64(regions.count),
    regionAt: { index in index < UInt64(regions.count) ? regions[Int(index)] : nil })
}

@Suite struct HandoffCompletenessTests {
  @Test func aCompleteHandoffAdmitsItsOptionsAndExactKernelPosition() {
    let result = validate(handoffInfo(), handoffRegions())
    switch result {
    case .success(let admission):
      #expect(admission.options == .none)
      #expect(admission.kernelVirtualPosition == 7)
      #expect(admission.framebufferBytes == 0)
      #expect(admission.slot == .a)
      #expect(!admission.security.secureBoot)
      #expect(admission.policy.options == .none)
    case .failure(let rejection):
      Issue.record("complete handoff rejected: \(rejection)")
    }
  }

  @Test func commandOptionsArePartOfHandoffCompleteness() {
    var info = handoffInfo()
    info.options = UInt64(1) << kernelCommandOptionAssignedCount
    #expect(validate(info, handoffRegions()) == .failure(.unassignedCommandOption))

    info = handoffInfo()
    info.options = UInt64(1) << KernelCommandOptionBit.keepEarlyConsole.rawValue
    #expect(validate(info, handoffRegions()) == .failure(.debugCommandOptionOnNonDebugImage))
    info.security = 2
    switch validate(info, handoffRegions()) {
    case .success(let admission):
      #expect(admission.security.debugImage)
      #expect(admission.policy.earlyConsoleRetainedAfterDisplayHandoff)
    case .failure(let rejection):
      Issue.record("a signed debug-image option state was rejected: \(rejection)")
    }
  }

  @Test func validationIsOnePassAcrossLargeMemoryMaps() {
    var regions = handoffRegions()
    regions[0] = PhysicalRegion(base: 0x2_0000, length: 0xa000, kind: 8, attributes: 0)
    for index in 0..<1024 {
      regions.append(
        PhysicalRegion(
          base: 0x10_0000 + UInt64(index) * 0x1000, length: 0x1000, kind: 1, attributes: 0))
    }
    regions.sort { $0.base < $1.base }

    var copy = handoffInfo()
    copy.mapCount = UInt64(regions.count)
    var regionReads = 0
    let result = validateKernelHandoffStructure(
      info: copy, geometry: testGeometry(), blockAddress: testBlockAddress,
      regionCount: UInt64(regions.count),
      regionAt: { index in
        regionReads += 1
        return index < UInt64(regions.count) ? regions[Int(index)] : nil
      })
    guard case .success = result else {
      Issue.record("large valid memory map rejected")
      return
    }
    #expect(regionReads == regions.count)
  }

  @Test func anEmptyEntropySeedIsFatalToTheHandoff() {
    var info = handoffInfo()
    info.entropy0 = 0
    #expect(validate(info, handoffRegions()) == .failure(.emptyEntropySeed))
  }

  @Test func kernelBasesAreTheArchitecturePositionSetAndExactReservation() {
    var info = handoffInfo()
    info.kernelVirtual += KernelImageArchitecture.x64.pageBytes
    #expect(validate(info, handoffRegions()) == .failure(.inadmissibleKernelVirtualBase))

    info = handoffInfo()
    info.kernelPhysical += KernelImageArchitecture.x64.pageBytes
    #expect(validate(info, handoffRegions()) == .failure(.kernelMemoryNotReserved))

    // Strictest segment alignment is part of the measured geometry, not
    // reducible to the architecture page.
    info = handoffInfo()
    info.kernelPhysical = 0x5_1000
    var alignedCopy = info
    alignedCopy.mapCount = UInt64(handoffRegions().count)
    #expect(
      validateKernelHandoffStructure(
        info: alignedCopy, geometry: testGeometry(.x64, alignment: 8192),
        blockAddress: testBlockAddress, regionCount: UInt64(handoffRegions().count),
        regionAt: { index in
          let regions = handoffRegions()
          return index < UInt64(regions.count) ? regions[Int(index)] : nil
        }) == .failure(.inadmissibleKernelPhysicalBase))

    // A base valid to the byte-level 4 KiB check but not to the
    // architecture's page granularity reaches the deeper proof.
    info = handoffInfo()
    info.kernelVirtual = kernelImagePosition(.aarch64, index: 7)!
    info.kernelPhysical = 0x5_1000
    var copy = info
    copy.mapCount = UInt64(handoffRegions().count)
    #expect(
      validateKernelHandoffStructure(
        info: copy,
        geometry: testGeometry(.aarch64, alignment: KernelImageArchitecture.aarch64.pageBytes),
        blockAddress: testBlockAddress, regionCount: UInt64(handoffRegions().count),
        regionAt: { index in
          let regions = handoffRegions()
          return index < UInt64(regions.count) ? regions[Int(index)] : nil
        }) == .failure(.inadmissibleKernelPhysicalBase))
  }

  @Test func framebufferOnlyHasToStayOutOfUsableMemory() {
    var info = handoffInfo()
    info.framebuffer = 0x6_0000
    info.width = 2
    info.height = 2
    info.stride = 2
    info.format = 0
    // An aperture in an MMIO hole has no memory-map entry and is valid: the
    // ownership requirement is only that it never overlaps allocator memory.
    if case .failure(let rejection) = validate(info, handoffRegions()) {
      Issue.record("framebuffer outside memory-map memory rejected: \(rejection)")
    }
    var usable = handoffRegions()
    usable.append(PhysicalRegion(base: 0x6_0000, length: 0x1000, kind: 0, attributes: 0))
    #expect(validate(info, usable) == .failure(.framebufferInUsableMemory))
    if case .failure(let rejection) = validate(info, handoffRegions(framebuffer: true)) {
      Issue.record("framebuffer in non-usable memory rejected: \(rejection)")
    }

    info.framebuffer = 0
    #expect(validate(info, handoffRegions(framebuffer: true)) == .failure(.malformedFramebuffer))

    info = handoffInfo()
    info.framebuffer = 0x6_0001
    info.width = 2
    info.height = 2
    info.stride = 2
    #expect(validate(info, handoffRegions(framebuffer: true)) == .failure(.malformedFramebuffer))

    info = handoffInfo()
    info.framebuffer = 0x6_0000
    info.width = 4
    info.height = 2
    info.stride = 2
    #expect(validate(info, handoffRegions(framebuffer: true)) == .failure(.malformedFramebuffer))

    info = handoffInfo()
    info.framebuffer = 0x6_0000
    info.width = 2
    info.height = 2
    info.stride = 2
    info.format = 2
    #expect(validate(info, handoffRegions(framebuffer: true)) == .failure(.malformedFramebuffer))
  }

  @Test func panicRecordAddressMustBeThePanicRecordRegionBase() {
    var info = handoffInfo()
    info.panicRecord = 0x7_0000
    #expect(validate(info, handoffRegions()) == .failure(.uncoveredPanicRecord))
    info.panicRecord = 0x7_0008
    #expect(validate(info, handoffRegions(panic: true)) == .failure(.uncoveredPanicRecord))
    info.panicRecord = 0x7_0000
    if case .failure(let rejection) = validate(info, handoffRegions(panic: true)) {
      Issue.record("the panic-record region base was rejected: \(rejection)")
    }

    info.framebuffer = 0x7_0008
    info.width = 2
    info.height = 2
    info.stride = 2
    info.format = 0
    #expect(validate(info, handoffRegions(panic: true)) == .failure(.overlappingHandoffExtents))
  }

  @Test func physicalExtentsNamedByTheBlockCannotOverlap() {
    var info = handoffInfo()
    info.bootSet = info.kernelPhysical
    #expect(validate(info, handoffRegions()) == .failure(.overlappingHandoffExtents))
  }

  @Test func theWholePanicRecordIsPairwiseDisjointBeforeBackingEvidence() {
    var info = handoffInfo()
    info.panicRecord = 0x3_0000
    var regions = handoffRegions()
    regions.removeAll { $0.base == 0x3_0000 }
    regions.append(PhysicalRegion(base: 0x3_0000, length: 0x1000, kind: 9, attributes: 0))
    regions.sort { $0.base < $1.base }
    // The panic-record entry itself is the backing-shaped map entry here, so
    // no overlapping memory descriptors exist. The failure must come from the
    // object-disjointness proof, not from map malformation or absent firmware
    // backing underneath the device-tree prefix.
    #expect(validate(info, regions) == .failure(.overlappingHandoffExtents))
  }

  @Test func firmwareTablesCannotLiveInUsableMemory() {
    var info = handoffInfo()
    info.deviceTree = 0x8_0000
    var regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 0, attributes: 0))
    #expect(validate(info, regions) == .failure(.firmwareTableInUsableMemory))
  }

  @Test func firmwareTableIdentityAndAlignmentAreStructural() {
    var info = handoffInfo()
    info.deviceTree += 1
    #expect(validate(info, handoffRegions()) == .failure(.malformedFirmwareTable))

    info = handoffInfo()
    info.deviceTree = 0
    info.rsdp = 0x3_0000
    #expect(validate(info, handoffRegions()) == .failure(.malformedFirmwareTable))

    info.uefiTable = 0x3_0100
    if case .failure(let rejection) = validate(info, handoffRegions()) {
      Issue.record("a complete aligned UEFI table pair was rejected: \(rejection)")
    }

    info.rsdp += 8
    #expect(validate(info, handoffRegions()) == .failure(.malformedFirmwareTable))
    info.rsdp -= 8
    info.uefiTable += 4
    #expect(validate(info, handoffRegions()) == .failure(.malformedFirmwareTable))
  }

  @Test func firmwareTablesNeedReadableUnownedBackingForTheirStructuralPrefix() {
    var info = handoffInfo()
    info.deviceTree = 0x3_0ff8
    #expect(validate(info, handoffRegions()) == .failure(.uncoveredFirmwareTable))

    info = handoffInfo()
    info.deviceTree = 0x8_0000
    var regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 10, attributes: 0))
    #expect(validate(info, regions) == .failure(.uncoveredFirmwareTable))

    regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 2, attributes: 0))
    #expect(validate(info, regions) == .failure(.uncoveredFirmwareTable))

    regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 3, attributes: 0))
    if case .failure(let rejection) = validate(info, regions) {
      Issue.record("firmware-runtime-data backing was rejected: \(rejection)")
    }

    // EFI_MEMORY_RP memory is not readable backing even when its ownership
    // kind would otherwise be suitable firmware data.
    regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 3, attributes: 0x2000))
    #expect(validate(info, regions) == .failure(.uncoveredFirmwareTable))
  }

  @Test func ownershipCoverageMayBeSplitAtMemoryMapBoundaries() {
    var info = handoffInfo()
    info.logAddress = 0x9_0000
    info.logSize = 0x1800
    let regions = [
      PhysicalRegion(base: 0x2_0000, length: 0x1000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x2_1000, length: 0x2000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x3_0000, length: 0x1000, kind: 1, attributes: 0),
      PhysicalRegion(base: 0x4_0000, length: 0x2800, kind: 7, attributes: 0),
      PhysicalRegion(base: 0x4_2800, length: 0x2800, kind: 7, attributes: 0),
      PhysicalRegion(base: 0x5_0000, length: testImageBytes, kind: 1, attributes: 0),
      PhysicalRegion(base: 0x9_0000, length: 0x1000, kind: 1, attributes: 0),
      PhysicalRegion(base: 0x9_1000, length: 0x1000, kind: 1, attributes: 0),
    ]
    if case .failure(let rejection) = validate(info, regions) {
      Issue.record("split ownership coverage rejected: \(rejection)")
    }
  }

  @Test func firmwareTablesEventLogAndFramebufferCannotOverlapEachOther() {
    var info = handoffInfo()
    info.deviceTree = 0
    info.rsdp = 0x3_0000
    info.uefiTable = 0x3_0010
    #expect(validate(info, handoffRegions()) == .failure(.overlappingHandoffExtents))

    info = handoffInfo()
    info.logAddress = 0x3_0008
    info.logSize = 0x100
    #expect(validate(info, handoffRegions()) == .failure(.overlappingHandoffExtents))

    info = handoffInfo()
    info.framebuffer = 0x3_0000
    info.width = 2
    info.height = 2
    info.stride = 2
    info.format = 0
    #expect(validate(info, handoffRegions()) == .failure(.overlappingHandoffExtents))
  }

  @Test func unsortedOverlappingOrUnknownMemoryMapEntriesAreMalformed() {
    var regions = handoffRegions()
    regions.swapAt(0, 1)
    #expect(validate(handoffInfo(), regions) == .failure(.malformedMemoryMap))

    regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x9_0000, length: 0x1000, kind: 11, attributes: 0))
    #expect(validate(handoffInfo(), regions) == .failure(.malformedMemoryMap))

    regions = handoffRegions()
    regions.append(
      PhysicalRegion(
        base: 0x1000, length: UInt64.max - 0x1000 + 1, kind: 1, attributes: 0))
    #expect(validate(handoffInfo(), regions) == .failure(.malformedMemoryMap))
  }

  @Test func handoffValidationReadsEveryMemoryMapEntryOnce() {
    var regions = [
      PhysicalRegion(base: 0x2_0000, length: 0x1_0000, kind: 8, attributes: 0),
      PhysicalRegion(base: 0x3_0000, length: 0x1000, kind: 1, attributes: 0),
      PhysicalRegion(base: 0x4_0000, length: 0x5000, kind: 7, attributes: 0),
      PhysicalRegion(base: 0x5_0000, length: testImageBytes, kind: 1, attributes: 0),
    ]
    for index in 0..<1024 {
      regions.append(
        PhysicalRegion(
          base: 0x10_0000 + UInt64(index) * 0x2000, length: 0x1000, kind: 1, attributes: 0))
    }
    regions.sort { $0.base < $1.base }
    var reads = 0
    var info = handoffInfo()
    info.mapCount = UInt64(regions.count)
    let result = validateKernelHandoffStructure(
      info: info, geometry: testGeometry(),
      blockAddress: testBlockAddress, regionCount: UInt64(regions.count),
      regionAt: { index in
        reads += 1
        return index < UInt64(regions.count) ? regions[Int(index)] : nil
      })
    if case .failure(let rejection) = result {
      Issue.record("large valid memory map rejected: \(rejection)")
    }
    #expect(reads == regions.count)
  }

  @Test func requiredOwnershipCoverageIsComplete() {
    var regions = handoffRegions()
    regions[3] = PhysicalRegion(base: 0x5_0000, length: testImageBytes / 2, kind: 1, attributes: 0)
    #expect(validate(handoffInfo(), regions) == .failure(.kernelMemoryNotReserved))

    // Split or merged reserved descriptors still prove the exact kernel
    // bytes are not allocator memory; exact isolation is the producer's
    // proof, not a wire-layout requirement the kernel can enforce.
    regions = handoffRegions()
    regions[3] = PhysicalRegion(base: 0x5_0000, length: testImageBytes / 2, kind: 1, attributes: 0)
    regions.append(
      PhysicalRegion(
        base: 0x5_0000 + testImageBytes / 2, length: testImageBytes / 2, kind: 1, attributes: 0))
    if case .failure(let rejection) = validate(handoffInfo(), regions) {
      Issue.record("split reserved kernel coverage rejected: \(rejection)")
    }

    regions = handoffRegions()
    regions[3] = PhysicalRegion(
      base: 0x4_f000, length: testImageBytes + 0x1000, kind: 1, attributes: 0)
    if case .failure(let rejection) = validate(handoffInfo(), regions) {
      Issue.record("merged reserved kernel coverage rejected: \(rejection)")
    }

    regions = handoffRegions()
    regions[2] = PhysicalRegion(base: 0x4_0000, length: 0x1000, kind: 7, attributes: 0)
    #expect(validate(handoffInfo(), regions) == .failure(.uncoveredBootSet))
  }
}
