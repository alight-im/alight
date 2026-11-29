/// Stage a kernel-profile image and apply its relative relocations.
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
/// and relocation checks precede writes; nil leaves memory unchanged.
public func installKernelImage(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, memory: UnsafeMutableRawBufferPointer,
  virtualBase: UInt64, physicalBase: UInt64
) -> UInt64? {
  guard file.count >= 64, memory.count > 0,
    let profile = image.notes.profile, profile.lowerBound >= 0, profile.upperBound <= file.count,
    profile.count == 2, file[profile.lowerBound] == 3, file[profile.lowerBound + 1] == 4,
    let sectionRange = image.loaderRecords, sectionRange.lowerBound >= 0,
    sectionRange.upperBound <= file.count
  else { return nil }
  let headers = image.programHeaders
  guard headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return nil }
  let reader = ELFReader(bytes: file)
  let page = imagePage(reader.u16(18))
  guard page != 0, virtualBase >= 1 << 63, physicalBase % page == 0,
    physicalBase <= UInt64.max - UInt64(memory.count - 1),
    imageContains(UInt64(memory.count), image.entry, 1)
  else { return nil }
  var entryIsExecutable = false
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let alignment = reader.u64(at + 48)
    guard alignment != 0, alignment.nonzeroBitCount == 1, virtualBase % alignment == 0
    else { return nil }
    let start = reader.u64(at + 16)
    if reader.u32(at + 4) & 1 != 0, image.entry >= start,
      imageContains(reader.u64(at + 32), image.entry - start, 1)
    {
      entryIsExecutable = true
    }
  }
  guard entryIsExecutable else { return nil }
  let section = UnsafeRawBufferPointer(rebasing: file[sectionRange])
  guard let directory = inspectLoaderRecords(section, addressLimit: UInt64(memory.count)) else {
    return nil
  }
  let records = ELFReader(bytes: section)
  let gpu = records.u32(directory[.gpu].bytes.lowerBound)
  guard loaderRecordsPermitted(profile: 3, records: directory, gpuEntries: gpu),
    installImageWithRelativeRelocations(
      image, directory: directory, file: file, section: section, memory: memory,
      imageBase: virtualBase)
  else { return nil }
  return physicalBase + image.entry
}
