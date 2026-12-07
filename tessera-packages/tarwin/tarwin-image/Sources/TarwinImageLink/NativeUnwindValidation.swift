import TarwinImage

// Independent structural and semantic validation of the exception-table
// machinery of an already inspected native image. This pass implements the
// artifact-proof part of LD-016 and LD-069 through LD-073 at the same depth
// as TarwinLoader's registration consumer: presence pairing, read-only
// ownership, DWARF record framing, CIE versions and links, call-frame
// instruction decoding, personality and LSDA references, and the
// binary-search header's encodings, exact decode extent, ordering, target
// membership and complete one-to-one frame coverage. Validation borrows the
// immutable artifact; no byte of these
// tables becomes registration evidence before the complete pass succeeds.

private enum NativeUnwindSectionLookup {
  case absent
  case invalid
  case found(NativeImageSectionHeader)
}

/// Find one uniquely named production section. Repetition or malformed
/// section-name evidence is invalid; complete absence is not a malformed
/// optional table.
private func nativeUnwindSection(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout, name: StaticString
) -> NativeUnwindSectionLookup {
  guard elf.hasSectionTable else { return .absent }
  var found: NativeImageSectionHeader?
  for index in 1..<elf.sectionCount {
    guard let section = elf.sectionHeader(bytes, index: index),
      elf.sectionNameIsWellFormed(bytes, header: section.headerAt)
    else { return .invalid }
    guard elf.sectionNameEquals(bytes, header: section.headerAt, name) else { continue }
    guard found == nil else { return .invalid }
    found = section
  }
  if let found { return .found(found) }
  return .absent
}

/// Whether an exception-table section owns distinct read-only loaded bytes
/// under the same ELF placement rule the execution consumer applies before
/// returning the section to process registration.
private func validNativeUnwindSectionPlacement(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  section: NativeImageSectionHeader
) -> Bool {
  section.type == 1 && section.flags == 2 && section.size != 0 && section.offset >= 64
    && nativeImageExtentContains(UInt64(bytes.count), section.offset, section.size)
    && section.offset <= UInt64(Int.max) && section.size <= UInt64(Int.max)
    && nativeImageSectionContainedInReadOnlyLoad(
      bytes, elf: elf, offset: section.offset, address: section.address, size: section.size)
    && !nativeImageSectionOverlapsForeignProgramBytes(
      bytes, elf: elf, offset: section.offset, size: section.size, loadIsForeign: { $0 & 3 != 0 })
    && !nativeImageSectionOverlapsELFStructure(
      bytes, elf: elf, offset: section.offset, size: section.size)
}

/// Whether one encoding byte is a defined GNU exception-header encoding.
/// `0xff` is the omission marker and is valid only where the format permits
/// omission; the caller makes that distinction.
private func validNativeUnwindEncodingByte(_ encoding: UInt8) -> Bool {
  if encoding == 0xff { return true }
  if (encoding & 0x60) == 0x60 { return false }
  switch encoding & 0x0f {
  case 0x00, 0x01, 0x02, 0x03, 0x04, 0x09, 0x0a, 0x0b, 0x0c: return true
  default: return false
  }
}

private func nativeUnwindFixedSize(_ encoding: UInt8) -> Int? {
  switch encoding & 0x0f {
  case 0x00, 0x04, 0x0c: return 8
  case 0x02, 0x0a: return 2
  case 0x03, 0x0b: return 4
  default: return nil
  }
}

private func nativeUnwindAdding(_ base: UInt64, _ displacement: UInt64) -> UInt64? {
  let (value, overflow) = base.addingReportingOverflow(displacement)
  return overflow ? nil : value
}

/// Decode one GNU exception-header value inside a section. The returned
/// signedness is the encoding's signedness and controls ordering comparison;
/// `start` is the position after any aligned-padding adjustment and is the
/// field address a PC-relative encoding refers to. No host sign or byte order
/// is allowed into the wire interpretation.
private func decodeNativeUnwindValue(
  _ encoding: UInt8, at: Int, end: Int, sectionStart: Int, imageAddress: UInt64,
  bytes: UnsafeRawBufferPointer
) -> (value: UInt64, signed: Bool, start: Int, next: Int)? {
  guard encoding != 0xff else { return nil }
  var pos = at
  let low = encoding & 0x0f
  if let size = nativeUnwindFixedSize(encoding), (encoding & 0x50) == 0x50 {
    guard let memory = nativeUnwindAdding(imageAddress, UInt64(pos - sectionStart)),
      let rounded = nativeUnwindAdding(memory, UInt64(size - 1))
    else { return nil }
    let aligned = rounded / UInt64(size) * UInt64(size)
    pos += Int(aligned - memory)
  }
  if low == 0x01 || low == 0x09 {
    let valueStart = pos
    var value = UInt64(0)
    var shift = 0
    var byte = UInt8(0)
    repeat {
      guard pos < end, shift < 64 else { return nil }
      byte = bytes[pos]
      pos += 1
      value |= UInt64(byte & 0x7f) << shift
      shift += 7
    } while byte & 0x80 != 0
    if low == 0x09, shift < 64, byte & 0x40 != 0 {
      value |= UInt64.max << shift
    }
    return (value, low == 0x09, valueStart, pos)
  }
  guard let size = nativeUnwindFixedSize(encoding), pos + size <= end else { return nil }
  var value = UInt64(0)
  for index in 0..<size { value |= UInt64(bytes[pos + index]) << UInt64(8 * index) }
  let signed = low == 0x0a || low == 0x0b || low == 0x0c
  if signed, size < 8, value & (UInt64(1) << UInt64(size * 8 - 1)) != 0 {
    value |= UInt64.max << UInt64(size * 8)
  }
  return (value, signed, pos, pos + size)
}

/// Whether `rva` is inside the memory extent of one executable PT_LOAD.
/// Exception-table pointers use image RVAs; file offsets are never executable
/// evidence.
private func nativeUnwindExecutableContains(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout, rva: UInt64
) -> Bool {
  for index in 0..<elf.programCount {
    let header = elf.programHeaderAt(index)
    guard NativeImageELFLayout.u32(bytes, header) == 1,
      NativeImageELFLayout.u32(bytes, header + 4) & 1 != 0
    else { continue }
    let virtual = NativeImageELFLayout.u64(bytes, header + 16)
    let memoryBytes = NativeImageELFLayout.u64(bytes, header + 40)
    if rva >= virtual, rva - virtual < memoryBytes { return true }
  }
  return false
}

/// Resolve the target of a non-indirect GNU exception encoding when the
/// application base is architecturally fixed. Other application bases carry
/// implementation-defined evidence the image alone cannot prove.
private func nativeUnwindResolvedTarget(
  encoding: UInt8, value: UInt64, fieldStart: Int, sectionStart: Int,
  imageAddress: UInt64
) -> UInt64?? {
  guard encoding & 0x80 == 0 else { return .some(nil) }
  let application = encoding & 0x70
  if application == 0x00 { return .some(value) }
  if application == 0x10 {
    guard let fieldMemory = nativeUnwindAdding(
      imageAddress, UInt64(fieldStart - sectionStart))
    else { return nil }
    // PC-relative wire arithmetic is modulo 2^64 in the consumer contract;
    // the executable-membership proof below decides whether the resulting
    // image RVA is meaningful.
    return .some(fieldMemory &+ value)
  }
  return .some(nil)
}

/// The mutable decode position of one call-frame instruction stream, with
/// every immutable input the stream was invoked with. This mirrors the
/// execution loader's instruction acceptance exactly; expression blocks are
/// length-delimited and opaque, while location advancement is checked for
/// overflow and for the containing FDE range when that range is known.
private struct NativeUnwindCFAStream {
  let bytes: UnsafeRawBufferPointer
  let end: Int
  let encoding: UInt8
  let factor: UInt64
  let limit: UInt64?
  let sectionStart: Int
  let imageAddress: UInt64
  let functionStart: UInt64?
  var pos: Int
  var location = UInt64(0)

  mutating func advance(_ delta: UInt64) -> Bool {
    if delta == 0 { return true }
    let (product, overflowProduct) = delta.multipliedReportingOverflow(by: factor)
    let (sum, overflowSum) = location.addingReportingOverflow(product)
    guard !overflowProduct, !overflowSum else { return false }
    location = sum
    return limit.map { sum <= $0 } ?? true
  }

  mutating func uleb() -> Bool {
    var shift = 0
    while pos < end {
      let byte = bytes[pos]
      pos += 1
      guard shift < 64 else { return false }
      shift += 7
      if byte & 0x80 == 0 { return true }
    }
    return false
  }

  mutating func skipBytes(_ count: Int) -> Bool {
    guard count >= 0, pos + count <= end else { return false }
    pos += count
    return true
  }

  mutating func block() -> Bool {
    var length = 0
    var shift = 0
    while pos < end {
      let byte = bytes[pos]
      pos += 1
      guard shift < 28 else { return false }
      length |= Int(byte & 0x7f) << shift
      shift += 7
      if byte & 0x80 == 0 { return skipBytes(length) }
    }
    return false
  }

  mutating func address() -> Bool {
    guard let decoded = decodeNativeUnwindValue(
      encoding, at: pos, end: end, sectionStart: sectionStart,
      imageAddress: imageAddress, bytes: bytes)
    else { return false }
    if encoding & 0x80 == 0, let start = functionStart {
      guard let resolved = nativeUnwindResolvedTarget(
        encoding: encoding, value: decoded.value, fieldStart: decoded.start,
        sectionStart: sectionStart, imageAddress: imageAddress)
      else { return false }
      if let target = resolved {
        // DW_CFA_set_loc replaces the row location rather than advancing it.
        // When the format fixes the application base, exactness includes
        // proving that the replacement still names the same function extent.
        guard target >= start, let limit else { return false }
        let displacement = target - start
        guard displacement <= limit else { return false }
        location = displacement
      }
    }
    pos = decoded.next
    return true
  }

  mutating func validate() -> Bool {
    while pos < end {
      let opcode = bytes[pos]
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
        guard skipBytes(1), advance(UInt64(bytes[pos - 1])) else { return false }
      case 0x03:
        guard skipBytes(2),
          advance(UInt64(bytes[pos - 2]) | UInt64(bytes[pos - 1]) << 8)
        else { return false }
      case 0x04:
        guard skipBytes(4),
          advance(
            UInt64(bytes[pos - 4]) | UInt64(bytes[pos - 3]) << 8
              | UInt64(bytes[pos - 2]) << 16 | UInt64(bytes[pos - 1]) << 24)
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
}

/// Validate that a CFI instruction stream decodes as DWARF call-frame
/// operations inside `[at, end)`.
private func validNativeUnwindCFIStream(
  _ bytes: UnsafeRawBufferPointer, at: Int, end: Int, encoding: UInt8,
  factor: UInt64 = 1, limit: UInt64? = nil, sectionStart: Int = 0,
  imageAddress: UInt64 = 0, functionStart: UInt64? = nil
) -> Bool {
  var stream = NativeUnwindCFAStream(
    bytes: bytes, end: end, encoding: encoding, factor: factor, limit: limit,
    sectionStart: sectionStart, imageAddress: imageAddress,
    functionStart: functionStart, pos: at)
  return stream.validate()
}

/// Validate the language-specific data area one FDE references. The check is
/// the execution loader's table proof, not merely section containment:
/// landing pads stay inside the function's range, action and type indexes
/// stay inside their tables, negative action clauses name executable filter
/// functions, and malformed LEB128 never runs past the section.
private func validNativeUnwindLSDA(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  section: NativeImageSectionHeader, target: UInt64, functionRange: UInt64
) -> Bool {
  let sectionStart = Int(section.offset)
  let sectionEnd = sectionStart + Int(section.size)
  guard target >= section.address, target - section.address < section.size else { return false }
  let fileAt = sectionStart + Int(target - section.address)
  guard fileAt + 4 <= sectionEnd, bytes[fileAt] == 1, bytes[fileAt + 1] <= 2,
    bytes[fileAt + 2] == 0, bytes[fileAt + 3] == 0
  else { return false }
  var cursor = fileAt + 4
  var landingCount = UInt64(0)
  var actionCount = UInt64(0)
  var typeCount = UInt64(0)
  for index in 0..<3 {
    guard let count = decodeNativeUnwindValue(
      0x01, at: cursor, end: sectionEnd, sectionStart: sectionStart,
      imageAddress: section.address, bytes: bytes)
    else { return false }
    if index == 0 { landingCount = count.value }
    if index == 1 { actionCount = count.value }
    if index == 2 { typeCount = count.value }
    cursor = count.next
  }
  func uleb(_ at: Int) -> (value: UInt64, next: Int)? {
    decodeNativeUnwindValue(
      0x01, at: at, end: sectionEnd, sectionStart: sectionStart,
      imageAddress: section.address, bytes: bytes)
      .map { ($0.value, $0.next) }
  }
  func sleb(_ at: Int) -> (value: UInt64, next: Int)? {
    decodeNativeUnwindValue(
      0x09, at: at, end: sectionEnd, sectionStart: sectionStart,
      imageAddress: section.address, bytes: bytes)
      .map { ($0.value, $0.next) }
  }
  var previousEnd = UInt64(0)
  for _ in 0..<landingCount {
    guard let start = uleb(cursor), let length = uleb(start.next),
      let pad = uleb(length.next), let action = uleb(pad.next)
    else { return false }
    guard start.value >= previousEnd, start.value <= functionRange,
      length.value <= functionRange - start.value,
      pad.value == 0 || pad.value < functionRange,
      action.value <= actionCount,
      let end = nativeUnwindAdding(start.value, length.value)
    else { return false }
    previousEnd = end
    cursor = action.next
  }
  let actionTablePosition = cursor
  for _ in 0..<actionCount {
    guard let clause = sleb(cursor), let next = sleb(clause.next) else { return false }
    let signed = Int64(bitPattern: clause.value)
    if signed > 0 {
      guard UInt64(signed) <= typeCount else { return false }
    }
    cursor = next.next
  }
  for _ in 0..<typeCount {
    guard cursor + 8 <= sectionEnd else { return false }
    cursor += 8
  }
  let filterTablePosition = cursor

  // Negative action values refer into the filter table, which follows the
  // action and type tables. Re-scan the fixed-size action sequence after
  // reaching that table rather than retaining a growable list of references.
  var actionCursor = actionTablePosition
  for _ in 0..<actionCount {
    guard let clause = sleb(actionCursor), let next = sleb(clause.next) else { return false }
    let signed = Int64(bitPattern: clause.value)
    if signed < 0 {
      let index = UInt64(bitPattern: 0 &- signed) - 1
      let remaining = UInt64(sectionEnd - filterTablePosition)
      guard remaining >= 4, index <= (remaining - 4) / 4 else { return false }
      let entry = filterTablePosition + Int(index * 4)
      let rva = NativeImageELFLayout.u32(bytes, entry)
      guard nativeUnwindExecutableContains(bytes, elf: elf, rva: UInt64(rva)) else { return false }
    }
    actionCursor = next.next
  }
  return true
}

private struct NativeUnwindCIE {
  let start: Int
  let encoding: UInt8
  let augmented: Bool
  let lsda: UInt8?
  let factor: UInt64
}

/// Validate `.eh_frame` and `.eh_frame_hdr` together. The first pass proves
/// every CIE/FDE record, typed encoding, personality reference, LSDA target
/// and CFI stream while retaining compact sorted indexes of record starts;
/// the second proves that the search header's every resolvable function key
/// and FDE target names the executable image and an actual FDE.
private func validNativeUnwindFrameAndHeader(
  _ bytes: UnsafeRawBufferPointer, elf: NativeImageELFLayout,
  architecture: KernelImageArchitecture,
  frameSection: NativeImageSectionHeader, headerSection: NativeImageSectionHeader,
  lsdaSection: NativeImageSectionHeader?
) -> Bool {
  let frameStart = Int(frameSection.offset)
  let frameEnd = frameStart + Int(frameSection.size)
  var fdeStarts: [UInt64] = []
  var cies: [NativeUnwindCIE] = []

  func findCIE(start: Int) -> NativeUnwindCIE? {
    var low = 0
    var high = cies.count
    while low < high {
      let middle = low + (high - low) / 2
      if cies[middle].start < start {
        low = middle + 1
      } else if cies[middle].start > start {
        high = middle
      } else {
        return cies[middle]
      }
    }
    return nil
  }

  var at = frameStart
  while at < frameEnd {
    guard frameEnd - at >= 4 else { return false }
    let length = Int(NativeImageELFLayout.u32(bytes, at))
    if length == 0 {
      guard at + 4 == frameEnd else { return false }
      at = frameEnd
    } else {
      guard length >= 4, length <= frameEnd - at - 4 else { return false }
      let identifier = NativeImageELFLayout.u32(bytes, at + 4)
      let recordEnd = at + 4 + length
      if identifier == 0 {
        guard length >= 5, bytes[at + 8] == 1 else { return false }
        func leb128End(_ start: Int) -> Int? {
          var pos = start
          while pos < recordEnd {
            let byte = bytes[pos]
            pos += 1
            if byte & 0x80 == 0 { return pos }
          }
          return nil
        }
        var augmentationEnd = at + 9
        while augmentationEnd < recordEnd && bytes[augmentationEnd] != 0 {
          augmentationEnd += 1
        }
        if architecture == .aarch64 {
          var scan = at + 9
          var signed = false
          while scan < augmentationEnd {
            if bytes[scan] == 0x42 { signed = true }
            scan += 1
          }
          guard signed else { return false }
        }
        guard augmentationEnd < recordEnd,
          let afterCodeAlignment = leb128End(augmentationEnd + 1),
          let afterDataAlignment = leb128End(afterCodeAlignment),
          let afterReturnRegister = leb128End(afterDataAlignment),
          let codeAlignment = decodeNativeUnwindValue(
            0x01, at: augmentationEnd + 1, end: recordEnd,
            sectionStart: frameStart, imageAddress: frameSection.address, bytes: bytes)
        else { return false }
        var fdeEncoding = UInt8(0)
        var lsdaEncoding: UInt8?
        if bytes[at + 9] == 0x7a {
          guard let dataStart = leb128End(afterReturnRegister) else { return false }
          var lengthEnd = afterReturnRegister
          var shift = 0
          var augmentationBytes = UInt64(0)
          while lengthEnd < dataStart {
            guard shift < 64 else { return false }
            augmentationBytes |= UInt64(bytes[lengthEnd] & 0x7f) << shift
            shift += 7
            lengthEnd += 1
          }
          guard augmentationBytes <= UInt64(recordEnd - dataStart) else { return false }
          let dataEnd = dataStart + Int(augmentationBytes)
          var pos = dataStart
          var scan = at + 10
          var walking = true
          while scan < augmentationEnd, walking {
            switch bytes[scan] {
            case 0x52:
              guard pos < dataEnd, validNativeUnwindEncodingByte(bytes[pos]), bytes[pos] != 0xff
              else { return false }
              fdeEncoding = bytes[pos]
              pos += 1
            case 0x4c:
              guard pos < dataEnd, validNativeUnwindEncodingByte(bytes[pos]), bytes[pos] != 0xff
              else { return false }
              lsdaEncoding = bytes[pos]
              pos += 1
            case 0x50:
              guard pos < dataEnd, validNativeUnwindEncodingByte(bytes[pos]), bytes[pos] != 0xff,
                let personality = decodeNativeUnwindValue(
                  bytes[pos], at: pos + 1, end: dataEnd, sectionStart: frameStart,
                  imageAddress: frameSection.address, bytes: bytes)
              else { return false }
              if let resolved = nativeUnwindResolvedTarget(
                encoding: bytes[pos], value: personality.value, fieldStart: personality.start,
                sectionStart: frameStart, imageAddress: frameSection.address),
                let target = resolved
              {
                guard nativeUnwindExecutableContains(bytes, elf: elf, rva: target)
                else { return false }
              }
              pos = personality.next
            case 0x53, 0x42:
              break
            default:
              walking = false
            }
            scan += 1
          }
        }
        var instructions = afterReturnRegister
        if bytes[at + 9] == 0x7a, let dataStart = leb128End(afterReturnRegister) {
          var lengthEnd = afterReturnRegister
          var shift = 0
          var augmentationBytes = UInt64(0)
          while lengthEnd < dataStart {
            augmentationBytes |= UInt64(bytes[lengthEnd] & 0x7f) << shift
            shift += 7
            lengthEnd += 1
          }
          instructions = dataStart + Int(augmentationBytes)
        }
        guard validNativeUnwindCFIStream(
          bytes, at: instructions, end: recordEnd, encoding: fdeEncoding,
          sectionStart: frameStart, imageAddress: frameSection.address)
        else { return false }
        cies.append(
          NativeUnwindCIE(
            start: at, encoding: fdeEncoding, augmented: bytes[at + 9] == 0x7a,
            lsda: lsdaEncoding, factor: codeAlignment.value))
      } else {
        let identifierAt = at + 4
        guard UInt64(identifier) <= UInt64(identifierAt - frameStart) else { return false }
        let cieStart = identifierAt - Int(identifier)
        guard cieStart >= frameStart, let cie = findCIE(start: cieStart) else { return false }
        guard let location = decodeNativeUnwindValue(
          cie.encoding, at: identifierAt + 4, end: recordEnd,
          sectionStart: frameStart, imageAddress: frameSection.address, bytes: bytes),
          let range = decodeNativeUnwindValue(
            cie.encoding, at: location.next, end: recordEnd,
            sectionStart: frameStart, imageAddress: frameSection.address, bytes: bytes),
          range.next <= recordEnd
        else { return false }
        var functionStart: UInt64?
        if let resolved = nativeUnwindResolvedTarget(
          encoding: cie.encoding, value: location.value, fieldStart: location.start,
          sectionStart: frameStart, imageAddress: frameSection.address)
        {
          functionStart = resolved
        } else {
          return false
        }
        if let target = functionStart,
          !nativeUnwindExecutableContains(bytes, elf: elf, rva: target)
        {
          return false
        }
        let displacement = UInt64(at - frameStart)
        guard let fdeStart = nativeUnwindAdding(frameSection.address, displacement)
        else { return false }
        fdeStarts.append(fdeStart)

        var instructions = range.next
        if cie.augmented {
          guard let dataLength = decodeNativeUnwindValue(
            0x01, at: range.next, end: recordEnd,
            sectionStart: frameStart, imageAddress: frameSection.address, bytes: bytes),
            dataLength.value <= UInt64(recordEnd - dataLength.next)
          else { return false }
          instructions = dataLength.next + Int(dataLength.value)
          if let lsdaByte = cie.lsda {
            let dataEnd = dataLength.next + Int(dataLength.value)
            guard let pointer = decodeNativeUnwindValue(
              lsdaByte, at: dataLength.next, end: dataEnd,
              sectionStart: frameStart, imageAddress: frameSection.address, bytes: bytes),
              pointer.next <= dataEnd
            else { return false }
            if let resolved = nativeUnwindResolvedTarget(
              encoding: lsdaByte, value: pointer.value, fieldStart: pointer.start,
              sectionStart: frameStart, imageAddress: frameSection.address)
            {
              if let target = resolved {
                guard let lsdaSection,
                  validNativeUnwindLSDA(
                    bytes, elf: elf, section: lsdaSection, target: target,
                    functionRange: range.value)
                else { return false }
              }
            } else {
              return false
            }
          }
        }
        guard validNativeUnwindCFIStream(
          bytes, at: instructions, end: recordEnd, encoding: cie.encoding,
          factor: cie.factor == 0 ? 1 : cie.factor, limit: range.value,
          sectionStart: frameStart, imageAddress: frameSection.address,
          functionStart: functionStart)
        else { return false }
      }
      at += 4 + length
    }
  }

  let headerStart = Int(headerSection.offset)
  let headerEnd = headerStart + Int(headerSection.size)
  guard headerSection.size >= 4, bytes[headerStart] == 1 else { return false }
  let pointerEncoding = bytes[headerStart + 1]
  let countEncoding = bytes[headerStart + 2]
  let tableEncoding = bytes[headerStart + 3]
  guard validNativeUnwindEncodingByte(pointerEncoding),
    validNativeUnwindEncodingByte(countEncoding), validNativeUnwindEncodingByte(tableEncoding),
    pointerEncoding != 0xff,
    let pointer = decodeNativeUnwindValue(
      pointerEncoding, at: headerStart + 4, end: headerEnd,
      sectionStart: headerStart, imageAddress: headerSection.address, bytes: bytes)
  else { return false }
  if let resolved = nativeUnwindResolvedTarget(
    encoding: pointerEncoding, value: pointer.value, fieldStart: pointer.start,
    sectionStart: headerStart, imageAddress: headerSection.address)
  {
    if let target = resolved {
      guard target >= frameSection.address,
        target - frameSection.address < frameSection.size
      else { return false }
    }
  } else {
    return false
  }
  if countEncoding == 0xff { return pointer.next == headerEnd }
  guard let count = decodeNativeUnwindValue(
    countEncoding, at: pointer.next, end: headerEnd,
    sectionStart: headerStart, imageAddress: headerSection.address, bytes: bytes)
  else { return false }
  // An index that names only real FDE starts is still not the binary-search
  // index of the frame section when it skips one or indexes another twice.
  // When the count field is present, require exactly one reference to every
  // validated FDE. The omitted-count form therefore remains valid only for a
  // frame with no FDEs; it cannot be a partial index of unwindable functions.
  guard count.value == UInt64(fdeStarts.count) else { return false }
  var indexedFDEs = [Bool](repeating: false, count: fdeStarts.count)
  var pos = count.next
  var previous: (value: UInt64, signed: Bool)?
  for _ in 0..<count.value {
    guard tableEncoding != 0xff,
      let location = decodeNativeUnwindValue(
        tableEncoding, at: pos, end: headerEnd,
        sectionStart: headerStart, imageAddress: headerSection.address, bytes: bytes),
      let target = decodeNativeUnwindValue(
        tableEncoding, at: location.next, end: headerEnd,
        sectionStart: headerStart, imageAddress: headerSection.address, bytes: bytes)
    else { return false }
    if let previous {
      let ordered = previous.signed
        ? Int64(bitPattern: previous.value) <= Int64(bitPattern: location.value)
        : previous.value <= location.value
      guard ordered else { return false }
    }
    previous = (location.value, location.signed)
    if let locationResolved = nativeUnwindResolvedTarget(
      encoding: tableEncoding, value: location.value, fieldStart: location.start,
      sectionStart: headerStart, imageAddress: headerSection.address),
      let targetResolved = nativeUnwindResolvedTarget(
        encoding: tableEncoding, value: target.value, fieldStart: target.start,
        sectionStart: headerStart, imageAddress: headerSection.address)
    {
      if let locationTarget = locationResolved,
        !nativeUnwindExecutableContains(bytes, elf: elf, rva: locationTarget)
      {
        return false
      }
      if let frameTarget = targetResolved {
        var low = 0
        var high = fdeStarts.count
        var found: Int?
        while low < high {
          let middle = low + (high - low) / 2
          if fdeStarts[middle] < frameTarget {
            low = middle + 1
          } else if fdeStarts[middle] > frameTarget {
            high = middle
          } else {
            found = middle
            break
          }
        }
        guard let fdeIndex = found else { return false }
        indexedFDEs[fdeIndex] = true
      }
    } else {
      return false
    }
    pos = target.next
  }
  return pos == headerEnd && indexedFDEs.allSatisfy { $0 }
}

/// Validate the structural and semantic exception-table contract of an
/// artifact whose ELF shape has already passed consumer inspection.
/// `.eh_frame_hdr` and `.eh_frame` are optional exactly as a pair: one
/// without the other is malformed, while a present pair must own read-only
/// image bytes and decode to the depth the execution loader requires before
/// registration. `.tirlsda` is authenticated read-only image content whenever
/// present and is additionally proven for every resolvable LSDA reference.
/// True means either the valid paired structure or valid absence; false is
/// never a reportable partial unwind table.
func validNativeUnwindStructure(
  _ bytes: UnsafeRawBufferPointer, architecture: KernelImageArchitecture
) -> Bool {
  guard let elf = NativeImageELFLayout(bytes) else { return false }
  let header = nativeUnwindSection(bytes, elf: elf, name: ".eh_frame_hdr")
  let frame = nativeUnwindSection(bytes, elf: elf, name: ".eh_frame")
  let lsda = nativeUnwindSection(bytes, elf: elf, name: ".tirlsda")
  if case .invalid = header { return false }
  if case .invalid = frame { return false }
  if case .invalid = lsda { return false }
  var lsdaSection: NativeImageSectionHeader?
  if case .found(let section) = lsda {
    guard validNativeUnwindSectionPlacement(bytes, elf: elf, section: section)
    else { return false }
    lsdaSection = section
  }
  switch (header, frame) {
  case (.absent, .absent):
    return true
  case (.found(let headerSection), .found(let frameSection)):
    guard validNativeUnwindSectionPlacement(bytes, elf: elf, section: headerSection),
      validNativeUnwindSectionPlacement(bytes, elf: elf, section: frameSection),
      validNativeUnwindFrameAndHeader(
        bytes, elf: elf, architecture: architecture,
        frameSection: frameSection, headerSection: headerSection,
        lsdaSection: lsdaSection)
    else { return false }
    return true
  default:
    return false
  }
}
