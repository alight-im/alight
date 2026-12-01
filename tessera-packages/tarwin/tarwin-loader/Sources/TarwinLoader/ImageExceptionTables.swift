/// One validated `.tirtrap` entry.
public struct ImageTrapEntry: Sendable {
  public let offset: UInt32
  public let code: UInt16
}

/// Iterate a `.tirtrap` table after validating every entry and target byte.
///
/// The table is authoritative under TVISA section 17.10. Construction checks
/// exact length, strictly increasing offsets, zero padding and that each entry
/// points at the architecture's trap instruction in file-backed executable
/// PT_LOAD data. No entry is exposed from a malformed table.
public struct ImageTrapCursor {
  private let file: UnsafeRawBufferPointer
  private var nextEntry: Int
  private let end: Int
  public let count: Int

  init?(section: Range<Int>, image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16) {
    guard section.lowerBound >= 0, section.upperBound <= file.count, section.count >= 4,
      relocationExtent(file.baseAddress, file.count) != nil
    else { return nil }
    let reader = ELFReader(bytes: file)
    let count = reader.u32(section.lowerBound)
    guard UInt64(section.count) == 4 + UInt64(count) * 8 else { return nil }
    var previous: UInt32?
    for at in stride(from: section.lowerBound + 4, to: section.upperBound, by: 8) {
      let offset = reader.u32(at)
      let code = reader.u16(at + 4)
      guard reader.u16(at + 6) == 0, previous.map({ offset > $0 }) ?? true,
        Self.validTrapInstruction(
          image: image, file: file, machine: machine, offset: offset, code: code)
      else { return nil }
      previous = offset
    }
    self.file = file
    self.count = Int(count)
    self.nextEntry = section.lowerBound + 4
    self.end = section.upperBound
  }

  /// Return entries in sorted image-offset order, or nil at the end.
  public mutating func next() -> ImageTrapEntry? {
    guard nextEntry < end else { return nil }
    let reader = ELFReader(bytes: file)
    let entry = ImageTrapEntry(offset: reader.u32(nextEntry), code: reader.u16(nextEntry + 4))
    nextEntry += 8
    return entry
  }

  private static func executableFileOffset(
    image: InspectedImage, file: UnsafeRawBufferPointer, rva: UInt32, bytes: UInt64
  ) -> Int? {
    let headers = image.programHeaders
    guard headers.lowerBound >= 64, headers.upperBound <= file.count,
      headers.count > 0, headers.count % 56 == 0
    else { return nil }
    let reader = ELFReader(bytes: file)
    for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
    where reader.u32(at) == 1 && reader.u32(at + 4) & 1 != 0 {
      let virtual = reader.u64(at + 16)
      let fileBytes = reader.u64(at + 32)
      let fileOffset = reader.u64(at + 8)
      let address = UInt64(rva)
      guard address >= virtual else { continue }
      let displacement = address - virtual
      if imageContains(fileBytes, displacement, bytes),
        fileOffset <= UInt64.max - displacement,
        imageContains(UInt64(file.count), fileOffset + displacement, bytes)
      {
        return Int(fileOffset + displacement)
      }
    }
    return nil
  }

  private static func validTrapInstruction(
    image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
    offset: UInt32, code: UInt16
  ) -> Bool {
    let reader = ELFReader(bytes: file)
    if machine == ElfMachine.aarch64 {
      guard let at = executableFileOffset(image: image, file: file, rva: offset, bytes: 4)
      else { return false }
      return reader.u32(at) == 0xd420_0000 | (UInt32(code) << 5)
    }
    if machine == ElfMachine.x64 {
      guard let at = executableFileOffset(image: image, file: file, rva: offset, bytes: 7)
      else { return false }
      return file[at] == 0x0f && file[at + 1] == 0xb9 && file[at + 2] == 0x80
        && reader.u32(at + 3) == UInt32(code)
    }
    if machine == ElfMachine.rv64 {
      let c = UInt32(code)
      if c < 2048 {
        guard offset >= 4,
          let at = executableFileOffset(image: image, file: file, rva: offset - 4, bytes: 8)
        else { return false }
        return reader.u32(at) == (c << 20 | 0x293)
          && reader.u32(at + 4) == 0x0010_0073
      }
      guard offset >= 8,
        let at = executableFileOffset(image: image, file: file, rva: offset - 8, bytes: 12)
      else { return false }
      let high = (c + 0x800) >> 12
      let low = c &- (high << 12)
      return reader.u32(at) == (high << 12 | 0x2b7)
        && reader.u32(at + 4) == ((low & 0xfff) << 20 | 5 << 15 | 0x29b)
        && reader.u32(at + 8) == 0x0010_0073
    }
    return false
  }
}

/// One loaded read-only section's file bytes and image-relative address.
public struct ImageSectionExtent: Sendable {
  public let fileRange: Range<Int>
  public let imageAddress: UInt64
}

/// Trap and unwind tables discovered for registration with the process.
///
/// `.eh_frame_hdr` and `.eh_frame` are a pair: either both are present or both
/// are absent. An absent trap table is represented by `trap == nil`; malformed
/// present tables make inspection fail. The caller authenticates the image and
/// adds the final load bias when registering the image addresses.
public struct ImageExceptionTables {
  public let trap: ImageTrapCursor?
  public let unwindIndex: ImageSectionExtent?
  public let unwindFrame: ImageSectionExtent?
  public let lsda: ImageSectionExtent?
}

private func imageSection(
  _ reader: ELFReader, _ name: StaticString, image: InspectedImage
) -> ImageSectionExtent?? {
  switch reader.findSection(name, programs: image.programHeaders, use: .metadata) {
  case .invalid: return nil
  case .absent: return .some(nil)
  case .found(let section):
    return .some(ImageSectionExtent(fileRange: section.file, imageAddress: section.address))
  }
}

private func containedInReadOnlyLoad(
  _ section: ImageSectionExtent, image: InspectedImage, file: UnsafeRawBufferPointer
) -> Bool {
  let headers = image.programHeaders
  guard headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return false }
  let reader = ELFReader(bytes: file)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 && reader.u32(at + 4) == 4 {
    let fileOffset = reader.u64(at + 8)
    let virtual = reader.u64(at + 16)
    let fileBytes = reader.u64(at + 32)
    let memoryBytes = reader.u64(at + 40)
    let sectionFile = UInt64(section.fileRange.lowerBound)
    let length = UInt64(section.fileRange.count)
    guard sectionFile >= fileOffset, section.imageAddress >= virtual else { continue }
    let fileDisplacement = sectionFile - fileOffset
    let virtualDisplacement = section.imageAddress - virtual
    if fileDisplacement == virtualDisplacement,
      imageContains(fileBytes, fileDisplacement, length),
      imageContains(memoryBytes, virtualDisplacement, length)
    {
      return true
    }
  }
  return false
}

/// Inspect trap and unwind table sections without copying them.
///
/// Section lookup requires ordinary production sections in non-writable,
/// non-executable load data or non-loaded metadata. Nil means malformed or
/// inconsistent layout; absent optional members mean the architecture profile
/// legitimately has no such table.
public func inspectImageExceptionTables(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16
) -> ImageExceptionTables? {
  guard file.count >= 64, relocationExtent(file.baseAddress, file.count) != nil else { return nil }
  let reader = ELFReader(bytes: file)
  guard let trapSection = imageSection(reader, ".tirtrap", image: image),
    let unwindIndex = imageSection(reader, ".eh_frame_hdr", image: image),
    let unwindFrame = imageSection(reader, ".eh_frame", image: image),
    let lsda = imageSection(reader, ".tirlsda", image: image),
    (unwindIndex == nil) == (unwindFrame == nil)
  else { return nil }
  if let section = trapSection, !containedInReadOnlyLoad(section, image: image, file: file) {
    return nil
  }
  if let section = unwindIndex, !containedInReadOnlyLoad(section, image: image, file: file) {
    return nil
  }
  if let section = unwindFrame, !containedInReadOnlyLoad(section, image: image, file: file) {
    return nil
  }
  if let section = unwindIndex {
    guard section.fileRange.count >= 4, file[section.fileRange.lowerBound] == 1 else { return nil }
  }
  if let section = unwindFrame {
    var at = section.fileRange.lowerBound
    let end = section.fileRange.upperBound
    var cieStarts: Set<Int> = []
    while at < end {
      guard end - at >= 4 else { return nil }
      let length = Int(reader.u32(at))
      if length == 0 {
        guard at + 4 == end else { return nil }
        at = end
      } else {
        guard length >= 4, length <= end - at - 4 else { return nil }
        let identifier = reader.u32(at + 4)
        if identifier == 0 {
          guard length >= 5, file[at + 8] == 1 else { return nil }
          let recordEnd = at + 4 + length
          func leb128End(_ start: Int) -> Int? {
            var pos = start
            while pos < recordEnd {
              let byte = file[pos]
              pos += 1
              if byte & 0x80 == 0 { return pos }
            }
            return nil
          }
          var augEnd = at + 9
          while augEnd < recordEnd && file[augEnd] != 0 { augEnd += 1 }
          guard augEnd < recordEnd,
            let afterCode = leb128End(augEnd + 1),
            let afterData = leb128End(afterCode),
            let afterRegister = leb128End(afterData)
          else { return nil }
          if file[at + 9] == 0x7a {
            guard let dataStart = leb128End(afterRegister) else { return nil }
            var lengthEnd = afterRegister
            var shift = 0
            var augBytes = UInt64(0)
            while lengthEnd < dataStart {
              guard shift < 64 else { return nil }
              augBytes |= UInt64(file[lengthEnd] & 0x7f) << shift
              shift += 7
              lengthEnd += 1
            }
            guard augBytes <= UInt64(recordEnd - dataStart) else { return nil }
          }
          cieStarts.insert(at)
        } else {
          let idPosition = at + 4
          guard UInt64(identifier) <= UInt64(idPosition - section.fileRange.lowerBound),
            cieStarts.contains(idPosition - Int(identifier))
          else { return nil }
        }
        at += 4 + length
      }
    }
  }
  if let section = lsda, !containedInReadOnlyLoad(section, image: image, file: file) {
    return nil
  }
  var trap: ImageTrapCursor?
  if let section = trapSection {
    guard let cursor = ImageTrapCursor(
      section: section.fileRange, image: image, file: file, machine: machine)
    else { return nil }
    trap = cursor
  }
  return ImageExceptionTables(
    trap: trap, unwindIndex: unwindIndex, unwindFrame: unwindFrame, lsda: lsda)
}
