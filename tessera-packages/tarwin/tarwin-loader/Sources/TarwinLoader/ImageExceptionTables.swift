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


private func validEHEncodingByte(_ encoding: UInt8) -> Bool {
  if encoding == 0xff { return true }
  if encoding & 0x60 == 0x60 { return false }
  switch encoding & 0x0f {
  case 0x00, 0x01, 0x02, 0x03, 0x04, 0x09, 0x0a, 0x0b, 0x0c: return true
  default: return false
  }
}

private func ehFixedSize(_ encoding: UInt8) -> Int? {
  switch encoding & 0x0f {
  case 0x00, 0x04, 0x0c: return 8
  case 0x02, 0x0a: return 2
  case 0x03, 0x0b: return 4
  default: return nil
  }
}

/// Decode one GNU exception-header encoded value. Returns the raw value, whether
/// it is signed, and the position after it, or nil when truncated or omitted.
private func decodeEHValue(
  _ encoding: UInt8, at: Int, end: Int, sectionStart: Int, imageAddress: UInt64,
  file: UnsafeRawBufferPointer
) -> (value: UInt64, signed: Bool, start: Int, next: Int)? {
  guard encoding != 0xff else { return nil }
  var pos = at
  let low = encoding & 0x0f
  if let size = ehFixedSize(encoding), encoding & 0x50 == 0x50 {
    let memory = imageAddress + UInt64(pos - sectionStart)
    let aligned = (memory + UInt64(size) - 1) / UInt64(size) * UInt64(size)
    pos += Int(aligned - memory)
  }
  if low == 0x01 || low == 0x09 {
    let valueStart = pos
    var value = UInt64(0)
    var shift = 0
    var byte = UInt8(0)
    repeat {
      guard pos < end, shift < 64 else { return nil }
      byte = file[pos]
      pos += 1
      value |= UInt64(byte & 0x7f) << shift
      shift += 7
    } while byte & 0x80 != 0
    if low == 0x09, shift < 64, byte & 0x40 != 0 {
      value |= UInt64.max << shift
    }
    return (value, low == 0x09, valueStart, pos)
  }
  guard let size = ehFixedSize(encoding), pos + size <= end else { return nil }
  var value = UInt64(0)
  for i in 0..<size { value |= UInt64(file[pos + i]) << UInt64(8 * i) }
  let signed = low == 0x0a || low == 0x0b || low == 0x0c
  if signed, size < 8, value & (UInt64(1) << UInt64(size * 8 - 1)) != 0 {
    value |= UInt64.max << UInt64(size * 8)
  }
  return (value, signed, pos, pos + size)
}

private func executableLoadContains(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, rva: UInt64
) -> Bool {
  let headers = image.programHeaders
  guard headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return false }
  let reader = ELFReader(bytes: file)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 && reader.u32(at + 4) & 1 != 0 {
    let virtual = reader.u64(at + 16)
    let memoryBytes = reader.u64(at + 40)
    if rva >= virtual, rva - virtual < memoryBytes { return true }
  }
  return false
}

/// Validate that a CFI instruction stream decodes as DWARF call-frame
/// operations inside `[at, end)`. Expression blocks are length-delimited and
/// treated as opaque. `encoding` sizes `DW_CFA_set_loc` addresses.
private func validCFIStream(
  _ file: UnsafeRawBufferPointer, at: Int, end: Int, encoding: UInt8,
  factor: UInt64 = 1, limit: UInt64? = nil
) -> Bool {
  var pos = at
  var location = UInt64(0)
  func advance(_ delta: UInt64) -> Bool {
    if delta == 0 { return true }
    let (product, overflowProduct) = delta.multipliedReportingOverflow(by: factor)
    let (sum, overflowSum) = location.addingReportingOverflow(product)
    guard !overflowProduct, !overflowSum else { return false }
    location = sum
    return limit.map { sum <= $0 } ?? true
  }
  func uleb() -> Bool {
    var shift = 0
    while pos < end {
      let byte = file[pos]
      pos += 1
      guard shift < 64 else { return false }
      shift += 7
      if byte & 0x80 == 0 { return true }
    }
    return false
  }
  func bytes(_ count: Int) -> Bool {
    guard pos + count <= end else { return false }
    pos += count
    return true
  }
  func block() -> Bool {
    var length = 0
    var shift = 0
    while pos < end {
      let byte = file[pos]
      pos += 1
      guard shift < 28 else { return false }
      length |= Int(byte & 0x7f) << shift
      shift += 7
      if byte & 0x80 == 0 { return bytes(length) }
    }
    return false
  }
  func address() -> Bool {
    if let size = ehFixedSize(encoding) { return bytes(size) }
    return uleb()
  }
  while pos < end {
    let opcode = file[pos]
    pos += 1
    if opcode & 0xc0 == 0x40 {
      guard advance(UInt64(opcode & 0x3f)) else { return false }
      continue
    }
    if opcode & 0xc0 == 0xc0 { continue }
    if opcode & 0xc0 == 0x80 {
      guard uleb() else { return false }
      continue
    }
    switch opcode & 0x3f {
    case 0x00, 0x0a, 0x0b, 0x2d:
      break
    case 0x01:
      guard address() else { return false }
    case 0x02:
      guard bytes(1), advance(UInt64(file[pos - 1])) else { return false }
    case 0x03:
      guard bytes(2), advance(UInt64(file[pos - 2]) | UInt64(file[pos - 1]) << 8)
      else { return false }
    case 0x04:
      guard bytes(4),
        advance(
          UInt64(file[pos - 4]) | UInt64(file[pos - 3]) << 8
            | UInt64(file[pos - 2]) << 16 | UInt64(file[pos - 1]) << 24)
      else { return false }
    case 0x05, 0x09, 0x0c, 0x14:
      guard uleb(), uleb() else { return false }
    case 0x06, 0x07, 0x08, 0x0d, 0x0e:
      guard uleb() else { return false }
    case 0x0f:
      guard block() else { return false }
    case 0x10, 0x16:
      guard uleb(), block() else { return false }
    case 0x11, 0x12, 0x15:
      guard uleb(), uleb() else { return false }
    case 0x13:
      guard uleb() else { return false }
    default:
      return false
    }
  }
  return true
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
  var tableTargets: [UInt64] = []
  var fdeStarts: Set<UInt64> = []
  if let section = unwindIndex {
    let start = section.fileRange.lowerBound
    let end = section.fileRange.upperBound
    guard section.fileRange.count >= 4, file[start] == 1 else { return nil }
    let pointerEncoding = file[start + 1]
    let countEncoding = file[start + 2]
    let tableEncoding = file[start + 3]
    guard validEHEncodingByte(pointerEncoding), validEHEncodingByte(countEncoding),
      validEHEncodingByte(tableEncoding), pointerEncoding != 0xff,
      let pointer = decodeEHValue(
        pointerEncoding, at: start + 4, end: end, sectionStart: start,
        imageAddress: section.imageAddress, file: file)
    else { return nil }
    if let frame = unwindFrame, pointerEncoding & 0x80 == 0 {
      let application = pointerEncoding & 0x70
      var target: UInt64?
      if application == 0x00 {
        target = pointer.value
      } else if application == 0x10 {
        let fieldMemory = section.imageAddress + UInt64(pointer.start - start)
        target = fieldMemory &+ pointer.value
      }
      if let target {
        let frameStart = frame.imageAddress
        let frameEnd = frameStart + UInt64(frame.fileRange.count)
        guard target >= frameStart, target < frameEnd else { return nil }
      }
    }
    if countEncoding == 0xff {
      guard pointer.next == end else { return nil }
    } else {
      guard let count = decodeEHValue(
        countEncoding, at: pointer.next, end: end, sectionStart: start,
        imageAddress: section.imageAddress, file: file)
      else { return nil }
      var pos = count.next
      var previous: (value: UInt64, signed: Bool)?
      for _ in 0..<count.value {
        guard tableEncoding != 0xff,
          let location = decodeEHValue(
            tableEncoding, at: pos, end: end, sectionStart: start,
            imageAddress: section.imageAddress, file: file),
          let target = decodeEHValue(
            tableEncoding, at: location.next, end: end, sectionStart: start,
            imageAddress: section.imageAddress, file: file)
        else { return nil }
        if let previous {
          let ordered = previous.signed
            ? Int64(bitPattern: previous.value) <= Int64(bitPattern: location.value)
            : previous.value <= location.value
          guard ordered else { return nil }
        }
        previous = (location.value, location.signed)
        if tableEncoding & 0x80 == 0 {
          let application = tableEncoding & 0x70
          var locationTarget: UInt64?
          if application == 0x00 {
            tableTargets.append(target.value)
            locationTarget = location.value
          } else if application == 0x10 {
            tableTargets.append(
              (section.imageAddress + UInt64(target.start - start)) &+ target.value)
            locationTarget =
              (section.imageAddress + UInt64(location.start - start)) &+ location.value
          }
          if let locationTarget, !executableLoadContains(image, file: file, rva: locationTarget) {
            return nil
          }
        }
        pos = target.next
      }
      guard pos == end else { return nil }
    }
  }
  if let section = unwindFrame {
    var at = section.fileRange.lowerBound
    let end = section.fileRange.upperBound
    var cieStarts: Set<Int> = []
    var cieEncodings: [Int: (encoding: UInt8, augmented: Bool, lsda: UInt8?, factor: UInt64)] = [:]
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
          if machine == ElfMachine.aarch64 {
            var scan = at + 9
            var signed = false
            while scan < augEnd {
              if file[scan] == 0x42 { signed = true }
              scan += 1
            }
            guard signed else { return nil }
          }
          guard augEnd < recordEnd,
            let afterCode = leb128End(augEnd + 1),
            let afterData = leb128End(afterCode),
            let afterRegister = leb128End(afterData),
            let codeAlignment = decodeEHValue(
              0x01, at: augEnd + 1, end: recordEnd, sectionStart: section.fileRange.lowerBound,
              imageAddress: section.imageAddress, file: file)
          else { return nil }
          var fdeEncoding = UInt8(0)
          var lsdaEncoding: UInt8?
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
            let dataEnd = dataStart + Int(augBytes)
            var pos = dataStart
            var scan = at + 10
            var walking = true
            while scan < augEnd, walking {
              switch file[scan] {
              case 0x52:
                guard pos < dataEnd, validEHEncodingByte(file[pos]), file[pos] != 0xff
                else { return nil }
                fdeEncoding = file[pos]
                pos += 1
              case 0x4c:
                guard pos < dataEnd, validEHEncodingByte(file[pos]), file[pos] != 0xff
                else { return nil }
                lsdaEncoding = file[pos]
                pos += 1
              case 0x50:
                guard pos < dataEnd, validEHEncodingByte(file[pos]), file[pos] != 0xff,
                  let personality = decodeEHValue(
                    file[pos], at: pos + 1, end: dataEnd, sectionStart: section.fileRange.lowerBound,
                    imageAddress: section.imageAddress, file: file)
                else { return nil }
                if file[pos] & 0x80 == 0 {
                  let application = file[pos] & 0x70
                  var target: UInt64?
                  if application == 0x00 {
                    target = personality.value
                  } else if application == 0x10 {
                    let fieldMemory = section.imageAddress
                      + UInt64(personality.start - section.fileRange.lowerBound)
                    target = fieldMemory &+ personality.value
                  }
                  if let target, !executableLoadContains(image, file: file, rva: target) {
                    return nil
                  }
                }
                pos = personality.next
              case 0x53, 0x54, 0x42, 0x47:
                break
              default:
                walking = false
              }
              scan += 1
            }
          }
          var instructions = afterRegister
          if file[at + 9] == 0x7a, let dataStart = leb128End(afterRegister) {
            var lengthEnd = afterRegister
            var shift = 0
            var augBytes = UInt64(0)
            while lengthEnd < dataStart {
              augBytes |= UInt64(file[lengthEnd] & 0x7f) << shift
              shift += 7
              lengthEnd += 1
            }
            instructions = dataStart + Int(augBytes)
          }
          guard validCFIStream(file, at: instructions, end: recordEnd, encoding: fdeEncoding)
          else { return nil }
          cieStarts.insert(at)
          cieEncodings[at] = (fdeEncoding, file[at + 9] == 0x7a, lsdaEncoding, codeAlignment.value)
        } else {
          fdeStarts.insert(section.imageAddress + UInt64(at - section.fileRange.lowerBound))
          let idPosition = at + 4
          let cieStart = idPosition - Int(identifier)
          guard UInt64(identifier) <= UInt64(idPosition - section.fileRange.lowerBound),
            cieStarts.contains(cieStart), let cie = cieEncodings[cieStart]
          else { return nil }
          let recordEnd = at + 4 + length
          guard let location = decodeEHValue(
            cie.encoding, at: idPosition + 4, end: recordEnd, sectionStart: section.fileRange.lowerBound,
            imageAddress: section.imageAddress, file: file),
            let range = decodeEHValue(
              cie.encoding, at: location.next, end: recordEnd, sectionStart: section.fileRange.lowerBound,
              imageAddress: section.imageAddress, file: file),
            range.next <= recordEnd
          else { return nil }
          if cie.encoding & 0x80 == 0 {
            let application = cie.encoding & 0x70
            var target: UInt64?
            if application == 0x00 {
              target = location.value
            } else if application == 0x10 {
              let fieldMemory = section.imageAddress
                + UInt64(location.start - section.fileRange.lowerBound)
              target = fieldMemory &+ location.value
            }
            if let target, !executableLoadContains(image, file: file, rva: target) {
              return nil
            }
          }
          var instructions = range.next
          if cie.augmented {
            guard let dataLength = decodeEHValue(
              0x01, at: range.next, end: recordEnd, sectionStart: section.fileRange.lowerBound,
              imageAddress: section.imageAddress, file: file),
              dataLength.value <= UInt64(recordEnd - dataLength.next)
            else { return nil }
            instructions = dataLength.next + Int(dataLength.value)
            if let lsdaByte = cie.lsda {
              let dataEnd = dataLength.next + Int(dataLength.value)
              guard let pointer = decodeEHValue(
                lsdaByte, at: dataLength.next, end: dataEnd, sectionStart: section.fileRange.lowerBound,
                imageAddress: section.imageAddress, file: file),
                pointer.next <= dataEnd
              else { return nil }
              if lsdaByte & 0x80 == 0 {
                let application = lsdaByte & 0x70
                var target: UInt64?
                if application == 0x00 {
                  target = pointer.value
                } else if application == 0x10 {
                  let fieldMemory = section.imageAddress
                    + UInt64(pointer.start - section.fileRange.lowerBound)
                  target = fieldMemory &+ pointer.value
                }
                if let target {
                  guard let lsdaSection = lsda else { return nil }
                  let lsdaStart = lsdaSection.imageAddress
                  let lsdaEnd = lsdaStart + UInt64(lsdaSection.fileRange.count)
                  guard target >= lsdaStart, target < lsdaEnd else { return nil }
                  let fileAt = lsdaSection.fileRange.lowerBound + Int(target - lsdaStart)
                  let sectionEnd = lsdaSection.fileRange.upperBound
                  guard fileAt + 4 <= sectionEnd, file[fileAt] == 1, file[fileAt + 1] <= 2,
                    file[fileAt + 2] == 0, file[fileAt + 3] == 0
                  else { return nil }
                  var cursor = fileAt + 4
                  var counts = [UInt64]()
                  for _ in 0..<3 {
                    guard let count = decodeEHValue(
                      0x01, at: cursor, end: sectionEnd, sectionStart: lsdaSection.fileRange.lowerBound,
                      imageAddress: lsdaSection.imageAddress, file: file)
                    else { return nil }
                    counts.append(count.value)
                    cursor = count.next
                  }
                  func sleb(_ at: Int) -> (value: UInt64, next: Int)? {
                    decodeEHValue(
                      0x09, at: at, end: sectionEnd, sectionStart: lsdaSection.fileRange.lowerBound,
                      imageAddress: lsdaSection.imageAddress, file: file)
                      .map { ($0.value, $0.next) }
                  }
                  func uleb(_ at: Int) -> (value: UInt64, next: Int)? {
                    decodeEHValue(
                      0x01, at: at, end: sectionEnd, sectionStart: lsdaSection.fileRange.lowerBound,
                      imageAddress: lsdaSection.imageAddress, file: file)
                      .map { ($0.value, $0.next) }
                  }
                  var previousEnd = UInt64(0)
                  for _ in 0..<counts[0] {
                    guard let start = uleb(cursor), let length = uleb(start.next),
                      let pad = uleb(length.next), let action = uleb(pad.next)
                    else { return nil }
                    guard start.value >= previousEnd, start.value <= range.value,
                      length.value <= range.value - start.value,
                      pad.value == 0 || pad.value < range.value,
                      action.value <= counts[1]
                    else { return nil }
                    previousEnd = start.value &+ length.value
                    cursor = action.next
                  }
                  var filterReferences = [UInt64]()
                  for _ in 0..<counts[1] {
                    guard let clause = sleb(cursor), let next = sleb(clause.next) else { return nil }
                    let signed = Int64(bitPattern: clause.value)
                    if signed > 0 {
                      guard UInt64(signed) <= counts[2] else { return nil }
                    } else if signed < 0 {
                      filterReferences.append(UInt64(0 &- signed) - 1)
                    }
                    cursor = next.next
                  }
                  for _ in 0..<counts[2] {
                    guard cursor + 8 <= sectionEnd else { return nil }
                    cursor += 8
                  }
                  for index in filterReferences {
                    guard index <= (UInt64.max - UInt64(cursor)) / 4 else { return nil }
                    let entry = cursor + Int(index) * 4
                    guard entry + 4 <= sectionEnd else { return nil }
                    var rva = UInt64(0)
                    for i in 0..<4 { rva |= UInt64(file[entry + i]) << UInt64(8 * i) }
                    guard executableLoadContains(image, file: file, rva: rva) else { return nil }
                  }
                }
              }
            }
          }
          guard validCFIStream(
            file, at: instructions, end: recordEnd, encoding: cie.encoding,
            factor: cie.factor == 0 ? 1 : cie.factor, limit: range.value)
          else { return nil }
        }
        at += 4 + length
      }
    }
  }
  for target in tableTargets where !fdeStarts.contains(target) {
    return nil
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
