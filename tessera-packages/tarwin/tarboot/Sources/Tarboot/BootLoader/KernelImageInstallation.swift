/// Exact reason kernel-image staging refuses before publishing an entry.
///
/// These cases are installation evidence after ELF structural inspection.
/// They distinguish role/profile mismatch, randomized-placement geometry,
/// loader-record policy and the final copy/relative-relocation transaction.
/// Every refusal is produced before the first byte of the caller's private
/// memory reservation is written; there is no partially staged outcome to
/// inspect or repair.
public enum KernelImageInstallationRefusal: Equatable, Sendable {
  /// The immutable file snapshot or private output reservation is empty,
  /// malformed or otherwise not independently representable.
  case invalidImageOrReservation
  /// The kernel profile note is absent, outside the file or not two bytes.
  case malformedKernelProfileNote
  /// The image is not profile 3, kind 4 (the kernel boot profile). The
  /// actual bytes are evidence, not operator text.
  case wrongKernelProfile(profile: UInt8, kind: UInt8)
  /// The `.tirload` section range is absent or outside the immutable file.
  case malformedLoaderRecordLocation
  /// The ELF program-header table captured by structural inspection no
  /// longer describes aligned whole records inside the same immutable file.
  case malformedProgramHeaderTable
  /// The virtual base, physical base, target page size, reservation extent or
  /// image entry extent cannot represent the requested randomized placement.
  case invalidKernelPlacement
  /// No executable PT_LOAD segment contains the required entry byte.
  case entryOutsideExecutableImage
  /// `.tirload` is not a valid loader-record directory for this reservation.
  case malformedLoaderRecords
  /// The kernel profile carries loader records forbidden for that profile.
  case forbiddenLoaderRecords
  /// A `.tirinit` section is present but is not a well-formed version-one
  /// initializer table for this immutable image.
  case malformedInitializers(BootImageInitializerRefusal)
  /// The kernel profile carries initializers. tarboot enters the kernel only
  /// at its signed kernel entry and has no initializer execution phase, so
  /// such records can never have the meaning their producer encoded.
  case forbiddenInitializers
  /// Segment copying, memory extent or relative-relocation validation failed.
  case stagingValidationRefused
}

/// Stage a kernel-profile image and apply its relative relocations, with
/// exact refusal evidence.
///
/// The caller must authenticate the same immutable `file`, validate its
/// complete metadata and records, and authorize its profile, CPU and
/// placement. The private `memory` reservation must not overlap the file.
/// `virtualBase` is the selected load bias; `physicalBase` identifies the
/// reservation for the returned physical entry address.
///
/// This does not create page tables, establish entry-state registers or
/// transfer control. The caller retains DMA exclusion and must complete
/// those architecture-specific handoff requirements. All policy, extent
/// and relocation checks precede writes; nil leaves memory unchanged and
/// stores the first exact refusal in `refusal`.
public func installKernelImageAdmission(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer,
  virtualBase: UInt64, physicalBase: UInt64,
  refusal: inout KernelImageInstallationRefusal?
) -> UInt64? {
  refusal = nil
  func fail(_ why: KernelImageInstallationRefusal) -> UInt64? {
    refusal = why
    return nil
  }

  guard file.count >= 64, memory.count > 0 else {
    return fail(.invalidImageOrReservation)
  }
  guard let profile = image.notes.profile,
    profile.lowerBound >= 0, profile.upperBound <= file.count,
    profile.count == 2
  else { return fail(.malformedKernelProfileNote) }
  let actualProfile = file[profile.lowerBound]
  let actualKind = file[profile.lowerBound + 1]
  guard actualProfile == 3, actualKind == 4 else {
    return fail(.wrongKernelProfile(profile: actualProfile, kind: actualKind))
  }
  let reader = ELFReader(bytes: file)
  let machine = reader.u16(18)
  var initializerRefusal: BootImageInitializerRefusal?
  guard let initializerCount = bootImageInitializerCount(
    image, file: file, machine: machine, refusal: &initializerRefusal)
  else {
    return fail(.malformedInitializers(initializerRefusal ?? .malformedSection))
  }
  guard initializerCount == 0 else { return fail(.forbiddenInitializers) }
  guard let sectionRange = image.loaderRecords,
    sectionRange.lowerBound >= 0, sectionRange.upperBound <= file.count
  else { return fail(.malformedLoaderRecordLocation) }

  let headers = image.programHeaders
  guard headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return fail(.malformedProgramHeaderTable) }
  let page = imagePage(machine)
  guard page != 0, virtualBase >= 1 << 63, physicalBase % page == 0,
    physicalBase <= UInt64.max - UInt64(memory.count - 1),
    imageContains(UInt64(memory.count), image.entry, 1)
  else { return fail(.invalidKernelPlacement) }

  var entryIsExecutable = false
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let alignment = reader.u64(at + 48)
    guard alignment != 0, alignment.nonzeroBitCount == 1, virtualBase % alignment == 0
    else { return fail(.invalidKernelPlacement) }
    let start = reader.u64(at + 16)
    if reader.u32(at + 4) & 1 != 0, image.entry >= start,
      imageContains(reader.u64(at + 32), image.entry - start, 1)
    {
      entryIsExecutable = true
    }
  }
  guard entryIsExecutable else { return fail(.entryOutsideExecutableImage) }

  let section = UnsafeRawBufferPointer(rebasing: file[sectionRange])
  guard let directory = inspectLoaderRecords(section, addressLimit: UInt64(memory.count)) else {
    return fail(.malformedLoaderRecords)
  }
  let records = ELFReader(bytes: section)
  let gpu = records.u32(directory[.gpu].bytes.lowerBound)
  guard loaderRecordsPermitted(profile: 3, records: directory, gpuEntries: gpu) else {
    return fail(.forbiddenLoaderRecords)
  }
  guard installImageWithRelativeRelocations(
    image, directory: directory, file: file, section: section, memory: memory,
    imageBase: virtualBase)
  else { return fail(.stagingValidationRefused) }
  return physicalBase + image.entry
}

/// Erasing compatibility form of `installKernelImageAdmission`.
///
/// The caller must authenticate the same immutable `file`, validate its
/// complete metadata and records, and authorize its profile, CPU and
/// placement. The private `memory` reservation must not overlap the file.
/// `virtualBase` is the selected load bias; `physicalBase` identifies the
/// reservation for the returned physical entry address. New composition and
/// tests that need deterministic diagnostics should use
/// `installKernelImageAdmission` rather than rediscovering why nil was
/// returned.
public func installKernelImage(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer,
  virtualBase: UInt64, physicalBase: UInt64
) -> UInt64? {
  var refusal: KernelImageInstallationRefusal?
  return installKernelImageAdmission(
    image, file: file, memory: memory,
    virtualBase: virtualBase, physicalBase: physicalBase,
    refusal: &refusal)
}
