import KCore
import TarwinBoot

/// Normalized physical-memory evidence used by the raw-SoC boot composition.
///
/// The span values are physical evidence, not ownership. `memoryBanks`,
/// `reservations` and `pinned` must each be valid, sorted by base and
/// non-overlapping inside each list. `bootSet` is the whole-page pinned extent
/// whose base contains exactly the immutable archive bytes passed to the
/// composition; `bootInformation` is the whole-page pinned extent that will
/// hold one TBIB page followed by its serialized memory map. `deviceTree` is
/// the extent the kernel receives as the tree: a tree `openDeviceTree` wrote
/// at its base, and behind it the room the boot set's overlays may grow it
/// into (the block names the base; the tree's header gives its length). The pinned inventory must cover those three
/// objects piecewise across adjacent pinned extents (the tree may be covered by
/// its outward-rounded page extent) and every other firmware or tarboot
/// allocation before placement begins.
/// `panicRecord` is the panic record region, when the platform has one
/// (decision BO-081): whole pages inside `reservations`, which keeps the
/// kernel's placement off it, published in the map with its own type.
public struct SoCBootMemoryLayout {
  public let memoryBanks: UnsafeBufferPointer<SoCMemorySpan>
  public let reservations: UnsafeBufferPointer<SoCMemorySpan>
  public let pinned: UnsafeBufferPointer<SoCMemorySpan>
  public let deviceTree: SoCMemorySpan
  public let bootSet: SoCMemorySpan
  public let bootInformation: SoCMemorySpan
  public let pageSize: UInt64
  public let positions: KernelPositions
  public let panicRecord: SoCMemorySpan?

  @unsafe public init(
    memoryBanks: UnsafeBufferPointer<SoCMemorySpan>,
    reservations: UnsafeBufferPointer<SoCMemorySpan>,
    pinned: UnsafeBufferPointer<SoCMemorySpan>,
    deviceTree: SoCMemorySpan,
    bootSet: SoCMemorySpan,
    bootInformation: SoCMemorySpan,
    pageSize: UInt64,
    positions: KernelPositions,
    panicRecord: SoCMemorySpan? = nil
  ) {
    self.memoryBanks = memoryBanks
    self.reservations = reservations
    self.pinned = pinned
    self.deviceTree = deviceTree
    self.bootSet = bootSet
    self.bootInformation = bootInformation
    self.pageSize = pageSize
    self.positions = positions
    self.panicRecord = panicRecord
  }
}

/// Proof-carrying result of the raw-payload measured-kernel boot composition.
/// The handoff bytes and memory-map descriptors have already been written in
/// the pinned boot-information extent, and the kernel image has been staged
/// and relocated at the same randomized bases encoded in `bootInfo`.
public struct PreparedSoCKernelBoot {
  public let installed: InstalledMeasuredKernel
  public let bootInfo: BootInfo
  public let bootInformation: SoCMemorySpan
  public let memoryMapCount: Int

  /// The same proof-bound handoff the UEFI path publishes after
  /// ExitBootServices, so the section 6.6 control-transfer compositions
  /// (`transferAArch64MeasuredKernel`, `transferX64MeasuredKernel`,
  /// `transferRV64MeasuredKernel`) validate a raw-payload boot's live entry
  /// state exactly as they validate a firmware boot's. A raw payload owns
  /// physical memory already, so there is no firmware exit between
  /// preparation and transfer.
  public var handoff: PreparedMeasuredKernelHandoff {
    PreparedMeasuredKernelHandoff(
      installed: installed, bootInfo: bootInfo,
      bootInformation: KernelPhysicalAllocation(
        base: bootInformation.base, length: bootInformation.length),
      memoryMapCount: memoryMapCount)
  }

  init(
    installed: InstalledMeasuredKernel, bootInfo: BootInfo,
    bootInformation: SoCMemorySpan, memoryMapCount: Int
  ) {
    self.installed = installed
    self.bootInfo = bootInfo
    self.bootInformation = bootInformation
    self.memoryMapCount = memoryMapCount
  }
}

public enum SoCKernelBootPreparation {
  case prepared(PreparedSoCKernelBoot)
  /// The physical inventory, pinned-extent evidence or fixed TBIB layout is
  /// inconsistent before authentication. Nothing was measured or written.
  case invalidMemoryLayout
  /// The caller's initial handoff state lacks the nonzero boot-entropy seed
  /// or nonempty measured-boot event-log extent this train must publish.
  /// Nothing was authenticated, measured or written.
  case handoffEvidenceUnavailable
  /// Fresh secondary-processor hold evidence is absent or belongs to another
  /// architecture. Nothing was measured or written.
  case processorHoldUnavailable
  case selectionUnavailable
  case authenticationRefused(BootSetAuthenticationRefusal)
  case rollback
  case slotMismatch
  case securityFloorUnavailable
  /// The post-confirmation monotonic-floor transition failed before measurement.
  case securityFloorAdvanceFailed
  /// An authenticated early image failed the section 6.3 native-code,
  /// target, profile, kind or entry-shape contract before measurement.
  case nativeImageRefused(BootSetNativeImageRefusal)
  case measurementFailed
  /// A device-tree overlay of the measured boot set could not be merged into
  /// the platform's tree (section 6.3). No image byte was written; the tree
  /// in `layout.deviceTree` may be partly changed and is not handed over.
  case deviceTreeOverlayRefused
  case kernelGeometryRefused(MeasuredKernelGeometryRefusal)
  /// Entropy, suitable physical memory, or the platform's exact writable view
  /// of the selected physical extent was unavailable after measurement.
  case kernelPlacementUnavailable
  /// The kernel extent, memory map or complete TBIB could not be published
  /// before installation. No image byte was written.
  case handoffPreparationRefused
  case kernelInstallationRefused(MeasuredKernelInstallationRefusal)
}

private func spanEnd(_ span: SoCMemorySpan) -> UInt64 {
  span.base + span.length
}

private func validSoCSpan(_ span: SoCMemorySpan) -> Bool {
  validExtent(span.base, length: span.length)
}

private func normalizedSoCSpans(_ spans: UnsafeBufferPointer<SoCMemorySpan>) -> Bool {
  var first = true
  var end: UInt64 = 0
  for span in spans {
    guard validSoCSpan(span) else { return false }
    if !first { guard span.base >= end else { return false } }
    end = spanEnd(span)
    first = false
  }
  return true
}

private func exclusionCovers(
  _ exclusions: UnsafeBufferPointer<SoCMemorySpan>, _ span: SoCMemorySpan
) -> Bool {
  guard validSoCSpan(span) else { return false }
  // Coverage is extent-covering proof, as BO-101 requires of handoff
  // ownership: adjacent pinned allocations may split an object at allocation
  // boundaries. The sorted disjoint input makes a running covered end exact;
  // any gap before the object's end is missing ownership evidence.
  var covered = span.base
  let end = spanEnd(span)
  for exclusion in exclusions {
    if spanEnd(exclusion) <= covered { continue }
    if exclusion.base > covered { return false }
    covered = max(covered, spanEnd(exclusion))
    if covered >= end { return true }
  }
  return false
}

private func spansIntersect(_ a: SoCMemorySpan, _ b: SoCMemorySpan) -> Bool {
  a.base < spanEnd(b) && b.base < spanEnd(a)
}

private func validSoCBootLayout(
  _ layout: SoCBootMemoryLayout, archiveBytes: UInt64
) -> Bool {
  guard archiveBytes > 0, archiveBytes <= layout.bootSet.length,
    isPowerOfTwo(layout.pageSize), layout.pageSize >= 4096,
    normalizedSoCSpans(layout.memoryBanks), normalizedSoCSpans(layout.reservations),
    normalizedSoCSpans(layout.pinned),
    validSoCSpan(layout.deviceTree), validSoCSpan(layout.bootSet),
    validSoCSpan(layout.bootInformation),
    alignedTo(layout.deviceTree.base, alignment: 8),
    alignedTo(layout.bootSet.base, alignment: layout.pageSize),
    alignedTo(layout.bootSet.length, alignment: layout.pageSize),
    alignedTo(layout.bootInformation.base, alignment: layout.pageSize),
    alignedTo(layout.bootInformation.length, alignment: layout.pageSize),
    layout.bootInformation.length >= 8192,
    !spansIntersect(layout.deviceTree, layout.bootSet),
    !spansIntersect(layout.deviceTree, layout.bootInformation),
    !spansIntersect(layout.bootSet, layout.bootInformation),
    let pinnedTree = soCMemorySpanRoundedOutward(layout.deviceTree, alignment: layout.pageSize),
    !spansIntersect(pinnedTree, layout.bootSet),
    !spansIntersect(pinnedTree, layout.bootInformation),
    exclusionCovers(layout.pinned, pinnedTree),
    exclusionCovers(layout.pinned, layout.bootSet),
    exclusionCovers(layout.pinned, layout.bootInformation)
  else { return false }
  if let record = layout.panicRecord {
    guard validSoCSpan(record), alignedTo(record.base, alignment: layout.pageSize),
      alignedTo(record.length, alignment: layout.pageSize),
      exclusionCovers(layout.reservations, record),
      !spansIntersect(record, pinnedTree), !spansIntersect(record, layout.bootSet),
      !spansIntersect(record, layout.bootInformation)
    else { return false }
  }
  return true
}

/// Authenticate, measure, place, publish and install the kernel of a raw-SoC
/// boot set in the order required by sections 6 and 7.6.
///
/// The security ordering is exact: section 5 platform admission is a required
/// proof token, then protected selection and authentication; measurement comes
/// before either random draw; one fresh entropy word chooses the virtual base
/// among the 2^18 positions and separate fresh
/// words drive unbiased physical rejection sampling; the resulting kernel
/// extent is published as reserved memory in the Appendix A.1 map and the
/// complete TBIB is written before one image byte is installed. Installation
/// still performs the complete ELF, train, target, admission, loader-record
/// and relative-relocation checks of `installMeasuredKernel`.
///
/// `memoryForPhysical` is the raw platform's exact writable memory boundary.
/// On a boot CPU executing with physical memory directly addressable it is
/// ordinarily the identity conversion, but it must return a buffer whose count
/// is exactly the requested byte count and whose first byte is the requested
/// physical base. It must never substitute another extent, allocate a copy or
/// return memory outside the requested physical span. The composition is
/// synchronous, so the returned buffer need only remain owned through it; the
/// underlying physical extents are the pinned evidence in `layout`.
///
/// `platform` must represent the same machine whose firmware supplied the
/// memory inventory and entropy. `processorHold` must be fresh evidence for
/// the same ELF machine as `machine` that the boot CPU is the only running
/// CPU/hart; a missing or wrong-architecture proof fails before any
/// authentication, measurement, entropy draw or write. `afterAdmission` is the
/// same mandatory post-admission anti-rollback composition point as in
/// `prepareMeasuredKernelBoot`; it runs before measurement and a false result
/// leaves the raw payload without a boot. `nativeImageAdmission` is the raw
/// chain's per-member embedded-proof authentication boundary for every early
/// native image and returns the enrolled signer class; the shared preparation
/// then applies the section 25.3 signer matrix. Archive membership proves
/// integrity but not the member's own enrolled, unrevoked section 7.1 proof.
/// `kernelAdmission` remains the stricter kernel
/// boundary. `cuts` is caller-owned scratch for
/// `writeSoCMemoryMap` over the supplied inventories. Placement itself is a
/// constant-memory two-pass sweep and uses no scratch. Entropy words are
/// never reused after `.drawAgain`; at most
/// eight physical draws are consumed.
@unsafe public func prepareMeasuredKernelBootOnSoC(
  platform: PlatformAdmission,
  processorHold: SecondaryProcessorHold,
  selection: ProtectedBootSelection,
  archive: UnsafeRawBufferPointer,
  layout: SoCBootMemoryLayout,
  cuts: UnsafeMutableBufferPointer<UInt64>,
  entropyWord: () -> UInt64?,
  memoryForPhysical: (_ physicalBase: UInt64, _ bytes: UInt64) -> UnsafeMutableRawBufferPointer?,
  initialBootInfo: BootInfo,
  securityFloor: UInt64?,
  driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
  scratch: UnsafeMutableRawBufferPointer,
  digestScratch: inout BootBlake3Scratch,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (UnsafeRawBufferPointer) -> BootSignerClass?,
  measure: (_ bootSet: UnsafeRawBufferPointer, _ configuration: UnsafeRawBufferPointer) -> Bool,
  machine: UInt16,
  currentTrain: LoaderTrainVersion,
  architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer,
  processVScale: UInt8?,
  nativeImageAdmission: (BootSetMemberRole, UnsafeRawBufferPointer, ImageNotes) -> BootSignerClass?,
  kernelAdmission: (UnsafeRawBufferPointer, ImageNotes) -> Bool,
  afterAdmission: (ProtectedBootSetAdmission) -> Bool,
  standardInstallation: () -> Bool = { false },
  overlayScratch: UnsafeMutableRawBufferPointer
) -> SoCKernelBootPreparation {
  guard processorHoldMatches(machine: machine, hold: processorHold)
  else { return .processorHoldUnavailable }
  guard archive.baseAddress != nil,
    validSoCBootLayout(layout, archiveBytes: UInt64(archive.count))
  else { return .invalidMemoryLayout }
  guard bootHandoffMachineEvidencePresent(initialBootInfo)
  else { return .handoffEvidenceUnavailable }

  var publishedInfo: BootInfo?
  var publishedMapCount: Int?
  var overlayRefused = false
  let result = prepareMeasuredKernelBoot(
    platform: platform,
    selection: selection,
    archive: archive,
    securityFloor: securityFloor,
    driverNames: driverNames,
    scratch: scratch,
    digestScratch: &digestScratch,
    allowedKernelOptions: allowedKernelOptions,
    flagBit: flagBit,
    archiveSignature: archiveSignature,
    measure: measure,
    machine: machine,
    currentTrain: currentTrain,
    architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: trustedFeatures,
    processVScale: processVScale,
    developerMode: (initialBootInfo.security & 4) != 0,
    nativeImageAdmission: nativeImageAdmission,
    kernelAdmission: kernelAdmission,
    afterAdmission: afterAdmission,
    beforeKernelInstallation: { measured, geometry, reservation in
      guard geometry.bytes > 0,
        alignedTo(reservation.physicalBase, alignment: layout.pageSize),
        alignedTo(geometry.bytes, alignment: layout.pageSize),
        validExtent(reservation.physicalBase, length: geometry.bytes),
        layout.bootInformation.length <= UInt64(Int.max),
        let handoff = memoryForPhysical(
          layout.bootInformation.base, layout.bootInformation.length),
        handoff.count == Int(layout.bootInformation.length),
        let handoffBase = handoff.baseAddress
      else { return false }

      // Section 6.3: the boot set's device-tree overlays, in member order,
      // merged into the tree the kernel receives. They are part of the
      // archive just measured.
      let overlays = measured.bootSet.inventory.deviceTreeOverlayCount
      if overlays > 0 {
        overlayRefused = true
        guard layout.deviceTree.length <= UInt64(Int.max),
          let tree = memoryForPhysical(layout.deviceTree.base, layout.deviceTree.length),
          tree.count == Int(layout.deviceTree.length)
        else { return false }
        guard mergeMeasuredBootSetDeviceTreeOverlays(
          measured, archive: archive, into: tree, scratch: overlayScratch)
        else { return false }
        overlayRefused = false
      }

      let kernel = SoCMemorySpan(base: reservation.physicalBase, length: geometry.bytes)
      var info = bootInfoForMeasuredKernel(
        initialBootInfo, measured: measured,
        virtualBase: reservation.virtualBase, physicalBase: reservation.physicalBase)
      // Section 25.5 rule 2: the class of the signature the set was admitted under.
      info.security = (info.security & ~UInt8(8)) | (standardInstallation() ? 8 : 0)
      info.bootSet = layout.bootSet.base
      info.bootSetSize = UInt64(archive.count)
      // The fields naming physical objects are ownership evidence. Prove the
      // produced set before the memory map's first output byte can overwrite
      // or republish any object it names.
      guard validProducedSoCHandoffObjects(info, layout: layout, kernel: kernel)
      else { return false }

      let map = UnsafeMutableRawBufferPointer(
        start: handoffBase.advanced(by: 4096), count: handoff.count - 4096)
      guard let mapCount = writeSoCMemoryMap(
        memoryBanks: layout.memoryBanks,
        reservations: layout.reservations,
        deviceTree: layout.deviceTree,
        bootSet: layout.bootSet,
        bootInformation: layout.bootInformation,
        pageSize: layout.pageSize,
        kernel: kernel,
        panicRecord: layout.panicRecord,
        cuts: cuts,
        output: map)
      else { return false }

      info.mapAddress = layout.bootInformation.base + 4096
      info.mapCount = UInt64(mapCount)
      guard validBootInfo(info) else { return false }

      let block = UnsafeMutableRawBufferPointer(start: handoffBase, count: 4096)
      for offset in 0..<4096 {
        block[offset] = bootInfoByte(info, offset: UInt64(offset))
      }
      publishedInfo = info
      publishedMapCount = mapCount
      return true
    },
    reserveKernel: { geometry in
      guard let virtualWord = entropyWord(),
        let virtual = layout.positions.base(bytes: geometry.bytes, alignment: geometry.alignment, word: virtualWord)
      else { return nil }

      var draws = 0
      while draws < 8 {
        draws += 1
        guard let physicalWord = entropyWord() else { return nil }
        switch chooseSoCPhysicalPlacement(
          memoryBanks: layout.memoryBanks,
          reservations: layout.reservations,
          pinned: layout.pinned,
          pageSize: layout.pageSize,
          bytes: geometry.bytes,
          alignment: geometry.alignment,
          randomWord: physicalWord)
        {
        case .placement(let physical)?:
          guard geometry.bytes <= UInt64(Int.max),
            validExtent(physical, length: geometry.bytes),
            let memory = memoryForPhysical(physical, geometry.bytes),
            memory.count == Int(geometry.bytes), memory.baseAddress != nil
          else { return nil }
          return KernelReservation(
            memory: memory, virtualBase: virtual, physicalBase: physical)
        case .drawAgain?:
          continue
        case .unavailable?, .none:
          return nil
        }
      }
      return nil
    })

  if overlayRefused { return .deviceTreeOverlayRefused }
  switch result {
  case .prepared(let installed):
    guard let info = publishedInfo, let mapCount = publishedMapCount,
      info.kernelVirtual == installed.virtualBase,
      info.kernelPhysical == installed.physicalBase
    else { return .handoffPreparationRefused }
    return .prepared(PreparedSoCKernelBoot(
      installed: installed, bootInfo: info,
      bootInformation: layout.bootInformation, memoryMapCount: mapCount))
  case .selectionUnavailable: return .selectionUnavailable
  case .authenticationRefused(let refusal): return .authenticationRefused(refusal)
  case .rollback: return .rollback
  case .slotMismatch: return .slotMismatch
  case .securityFloorUnavailable: return .securityFloorUnavailable
  case .securityFloorAdvanceFailed: return .securityFloorAdvanceFailed
  case .nativeImageRefused(let refusal): return .nativeImageRefused(refusal)
  case .measurementFailed: return .measurementFailed
  case .kernelGeometryRefused(let refusal): return .kernelGeometryRefused(refusal)
  case .kernelReservationUnavailable: return .kernelPlacementUnavailable
  case .handoffPreparationRefused: return .handoffPreparationRefused
  case .kernelInstallationRefused(let refusal): return .kernelInstallationRefused(refusal)
  }
}
