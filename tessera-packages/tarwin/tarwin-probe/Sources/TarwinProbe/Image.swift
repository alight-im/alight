// §27.4 native probe-image container validation. The compile service emits a
// small ELF64 object under the kernel code model; this parser proves the ELF
// structure before the signature, manifest, entry pin or hook attachment is
// trusted. It deliberately does not use the process-image loader: a probe is
// kernel code in the probe role, not a user executable image.
public struct ProbeImageLayout: Equatable, Sendable {
  public let entry: UInt64
  public let executableBytes: UInt64
  public let manifestOffset: UInt64
  public let manifestLength: UInt64

  public init(entry: UInt64, executableBytes: UInt64, manifestOffset: UInt64, manifestLength: UInt64) {
    self.entry = entry
    self.executableBytes = executableBytes
    self.manifestOffset = manifestOffset
    self.manifestLength = manifestLength
  }
}

func probeELFRange(_ offset: UInt64, _ size: UInt64, _ length: UInt64) -> Bool {
  return offset <= length && size <= length - offset
}

func probeELF16(_ read: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  return UInt64(read(at)) | (UInt64(read(at + 1)) << 8)
}

func probeELF32(_ read: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  return probeELF16(read, at) | (probeELF16(read, at + 2) << 16)
}

func probeELF64(_ read: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  return probeELF32(read, at) | (probeELF32(read, at + 4) << 32)
}

func probeELFPowerOfTwoOrUnit(_ value: UInt64) -> Bool {
  return value <= 1 || (value & (value - 1)) == 0
}

func probeELFAlignedUp(_ value: UInt64, _ alignment: UInt64) -> UInt64? {
  guard alignment != 0, (alignment & (alignment - 1)) == 0,
    value <= UInt64.max - (alignment - 1)
  else { return nil }
  return (value + alignment - 1) & ~(alignment - 1)
}

func probeELFZeroRange(_ read: (UInt64) -> UInt8, _ at: UInt64, _ bytes: UInt64) -> Bool {
  var index: UInt64 = 0
  while index < bytes {
    if read(at + index) != 0 { return false }
    index += 1
  }
  return true
}

func probeELFStringByte(_ index: UInt64) -> UInt8 {
  // NUL, ".text", NUL, ".tarwin.probe", NUL, ".shstrtab", NUL.
  switch index {
  case 0, 6, 20, 30: return 0
  case 1, 7, 21: return 46  // .
  case 2: return 116  // t in .text
  case 3: return 101  // e in .text
  case 4: return 120  // x in .text
  case 5: return 116  // final t in .text
  case 8: return 116  // t in .tarwin.probe
  case 9: return 97  // a
  case 10: return 114  // r
  case 11: return 119  // w
  case 12: return 105  // i
  case 13: return 110  // n
  case 14: return 46  // .
  case 15: return 112  // p
  case 16: return 114  // r
  case 17: return 111  // o
  case 18: return 98  // b
  case 19: return 101  // e
  case 22: return 115  // first s in .shstrtab
  case 23: return 104  // h
  case 24: return 115  // second s in .shstrtab
  case 25: return 116  // t
  case 26: return 114  // r
  case 27: return 116  // t
  case 28: return 97  // a
  case 29: return 98  // b
  default: return 0
  }
}

/// ELF machine number for one Tarwin probe target. This architecture fact is
/// shared by the compile service's image emitter and the kernel's image parser.
public func probeELFMachine(_ architecture: ProbeArchitecture) -> UInt64 {
  switch architecture {
  case .aarch64: return 183
  case .x64: return 62
  case .rv64: return 243
  }
}

/// Locate and validate the signed native probe image's immutable
/// `.tarwin.probe` section. `length` is the exact pinned image byte count and
/// `read` reads only within it. This is intentionally not a general ELF
/// parser: validation accepts only the compile service's canonical artifact —
/// one file-backed read/execute text load at 0x1000, exact null/text/manifest/
/// string-table sections in order, canonical zero padding and no trailing or
/// writable bytes. Dynamic-linker semantics, executable zero-fill, hidden
/// mutable image state, extra metadata, an entry outside file-backed code and
/// an entry without the target's forward-edge landing pad are all rejected.
/// The manifest itself is parsed separately because its
/// train and hardening facts are composition inputs.
public func parseProbeELFImage(
  length: UInt64, architecture: ProbeArchitecture, read: (UInt64) -> UInt8
) -> ProbeImageLayout? {
  if length < 64 || read(0) != 0x7f || read(1) != 69 || read(2) != 76 || read(3) != 70
    || read(4) != 2 || read(5) != 1 || read(6) != 1
  {
    return nil
  }
  var padding: UInt64 = 7
  while padding < 16 {
    if read(padding) != 0 { return nil }
    padding += 1
  }
  let type = probeELF16(read, 16)
  let machine = probeELF16(read, 18)
  let version = probeELF32(read, 20)
  let entry = probeELF64(read, 24)
  let programOffset = probeELF64(read, 32)
  let sectionOffset = probeELF64(read, 40)
  let headerSize = probeELF16(read, 52)
  let programEntrySize = probeELF16(read, 54)
  let programCount = probeELF16(read, 56)
  let sectionEntrySize = probeELF16(read, 58)
  let sectionCount = probeELF16(read, 60)
  let stringIndex = probeELF16(read, 62)
  // ET_DYN, current ELF version, exact ELF64 header and the canonical probe
  // table shape: one program header immediately after the ELF header and the
  // four sections null/.text/.tarwin.probe/.shstrtab. ELF flags are zero: a
  // nonzero target ABI or processor flag would be metadata outside the exact
  // manifest hardening word. A signed probe is not a general ELF artifact;
  // accepting extra memory or metadata would admit behavior the verifier
  // never analyzed.
  if type != 3 || machine != probeELFMachine(architecture) || version != 1 || entry == 0
    || probeELF32(read, 48) != 0
    || headerSize != 64 || programEntrySize != 56 || sectionEntrySize != 64
    || programOffset != 64 || programCount != 1 || sectionCount != 4 || stringIndex != 3
    || sectionOffset > length || 256 > length - sectionOffset
    || sectionOffset + 256 != length
  {
    return nil
  }
  if !probeELFRange(programOffset, UInt64(programCount) * 56, length)
    || !probeELFRange(sectionOffset, UInt64(sectionCount) * 64, length)
  {
    return nil
  }
  // The fixed-size header and the two metadata tables are independent extents.
  // Range checks alone would accept a table overlapping the ELF header or the
  // other table, letting one byte range carry two different structural meanings.
  let programTableBytes = UInt64(programCount) * 56
  let sectionTableBytes = UInt64(sectionCount) * 64
  if programOffset < 64 || sectionOffset < 64
    || programOffset < sectionOffset + sectionTableBytes
      && sectionOffset < programOffset + programTableBytes
  {
    return nil
  }

  let programHeader = programOffset
  let kind = probeELF32(read, programHeader)
  let flags = probeELF32(read, programHeader + 4)
  let loadOffset = probeELF64(read, programHeader + 8)
  let loadAddress = probeELF64(read, programHeader + 16)
  let fileBytes = probeELF64(read, programHeader + 32)
  let memoryBytes = probeELF64(read, programHeader + 40)
  let loadAlignment = probeELF64(read, programHeader + 48)
  // The canonical probe has exactly one read/execute text load. Its file
  // offset and virtual address are both 4 KiB-aligned 0x1000, its physical
  // address field is zero rather than a second loader meaning, there is no
  // executable zero-fill, and no writable load can carry hidden probe state.
  if kind != 1 || flags != 5 || loadOffset != 0x1000 || loadAddress != 0x1000
    || probeELF64(read, programHeader + 24) != 0
    || memoryBytes == 0 || fileBytes != memoryBytes
    || !probeELFRange(loadOffset, fileBytes, length) || loadAlignment != 0x1000
  {
    return nil
  }
  let executableBytes = memoryBytes
  // BSS-style zero fill in an executable segment is not code. The probe entry
  // must denote a byte the signed file actually supplies, and that first byte
  // must be the target's forward-edge landing pad. The compile service performs
  // the same check before signing; the kernel parser does not rely on the signer
  // having done so when it composes the immutable image into a hook attachment.
  if entry < loadAddress || entry - loadAddress >= fileBytes { return nil }
  if !probeEntryLandingPadValid(
    architecture: architecture, codeBytes: fileBytes,
    entryOffset: entry - loadAddress,
    byte: { read(loadOffset + $0) })
  {
    return nil
  }

  let stringsHeader = sectionOffset + UInt64(stringIndex) * 64
  let stringsType = probeELF32(read, stringsHeader + 4)
  let stringsOffset = probeELF64(read, stringsHeader + 24)
  let stringsSize = probeELF64(read, stringsHeader + 32)
  if stringsType != 3 || stringsSize == 0 || !probeELFRange(stringsOffset, stringsSize, length) {
    return nil
  }
  let stringsEnd = stringsOffset + stringsSize

  // The section-name table itself is exact canonical bytes. Checking only
  // that names resolve somewhere in a caller-shaped table would let a signed
  // image carry extra sections or aliases outside the verified probe format.
  if stringsSize != 31 {
    return nil
  }
  var stringByte: UInt64 = 0
  while stringByte < 31 {
    if read(stringsOffset + stringByte) != probeELFStringByte(stringByte) { return nil }
    stringByte += 1
  }

  var manifestOffset: UInt64 = 0
  var manifestLength: UInt64 = 0
  var executableSections: UInt64 = 0
  var section: UInt64 = 0
  while section < sectionCount {
    let at = sectionOffset + section * 64
    let name = probeELF32(read, at)
    let type = probeELF32(read, at + 4)
    let flags = probeELF64(read, at + 8)
    let address = probeELF64(read, at + 16)
    let offset = probeELF64(read, at + 24)
    let size = probeELF64(read, at + 32)
    let alignment = probeELF64(read, at + 48)
    if !probeELFPowerOfTwoOrUnit(alignment)
      || probeELF32(read, at + 40) != 0 || probeELF32(read, at + 44) != 0
      || probeELF64(read, at + 56) != 0
    {
      return nil
    }
    if section != 0 && size != 0 && !probeELFRange(offset, size, length) { return nil }

    if section == 0 {
      if name != 0 || type != 0 || flags != 0 || address != 0 || offset != 0 || size != 0
        || alignment != 0
      {
        return nil
      }
    } else if section == 1 {
      // Exactly one allocated read/execute .text section describing the same
      // file bytes as the single PT_LOAD.
      if name != 1 || type != 1 || flags != 6 || address != 0x1000 || offset != 0x1000
        || size != executableBytes || alignment != 16
      {
        return nil
      }
      executableSections = 1
    } else if section == 2 {
      if name != 7 || type != 1 || flags != 0 || address != 0 || size == 0
        || size > ProbeManifestLayout.maxBytes || alignment != 8
      {
        return nil
      }
      manifestOffset = offset
      manifestLength = size
    } else {
      if name != 21 || type != 3 || flags != 0 || address != 0 || offset != stringsOffset
        || size != 31 || alignment != 1
      {
        return nil
      }
    }
    section += 1
  }
  if executableSections != 1 || manifestLength == 0 { return nil }

  // Canonical byte order and zero padding: ELF/program headers, zero padding
  // to 0x1000, complete text, 8-aligned manifest, exact string table, aligned
  // section table, and no trailing bytes. Padding is part of the signed image
  // and therefore cannot smuggle a second meaning into unused bytes.
  let textEnd = 0x1000 + executableBytes
  guard let expectedManifestOffset = probeELFAlignedUp(textEnd, 8),
    manifestOffset == expectedManifestOffset,
    manifestLength <= UInt64.max - manifestOffset
  else { return nil }
  let expectedStringsOffset = manifestOffset + manifestLength
  guard stringsOffset == expectedStringsOffset,
    let expectedSectionOffset = probeELFAlignedUp(stringsEnd, 8),
    sectionOffset == expectedSectionOffset,
    probeELFZeroRange(read, 0x78, 0x1000 - 0x78),
    probeELFZeroRange(read, textEnd, manifestOffset - textEnd),
    probeELFZeroRange(read, stringsEnd, sectionOffset - stringsEnd)
  else { return nil }
  return ProbeImageLayout(
    entry: entry, executableBytes: executableBytes,
    manifestOffset: manifestOffset, manifestLength: manifestLength)
}

/// Extract the target architecture and train from one complete canonical
/// signed probe image. The image's ELF machine number selects the target;
/// both the canonical ELF container and the complete canonical manifest must
/// validate for that target. The returned train is structural evidence only:
/// callers may use it for admission policy only after the exact image bytes
/// have been cryptographically authenticated, and attachment still performs
/// the full target, hardening and train comparison itself.
///
/// Nil means the bytes are not a canonical probe image whose train fact can
/// be relied upon. This function is deliberately allocation-free and reads
/// through the caller's immutable indexed byte accessor.
public func probeSignedImageTrain(
  length: UInt64, read: (UInt64) -> UInt8
) -> (architecture: ProbeArchitecture, train: ProbeTrainVersion)? {
  guard length >= 64 else { return nil }
  let architecture: ProbeArchitecture
  switch probeELF16(read, 18) {
  case 183: architecture = .aarch64
  case 62: architecture = .x64
  case 243: architecture = .rv64
  default: return nil
  }
  guard let layout = parseProbeELFImage(length: length, architecture: architecture, read: read),
    let manifest = parseSignedProbeManifest(
      layout.manifestLength, { read(layout.manifestOffset + $0) },
      architecture: architecture)
  else { return nil }
  return (architecture, manifest.train)
}

/// Locate and parse the complete canonical manifest of one signed probe image
/// without requiring the caller already to know the target, train or hardening
/// word. The result is structural evidence extracted from the bytes, never
/// authority by itself: compile-service audit and kernel attachment may rely on
/// it only after the exact image byte string has been cryptographically
/// authenticated, and attachment still compares target, train and hardening
/// with the running kernel. Nil means the bytes are not the canonical ELF and
/// manifest pair of any Tarwin probe target.
///
/// The returned layout is the same validated container extent used to locate
/// the manifest, so callers can also compare the embedded text with the compile
/// result without reparsing or trusting a second copy.
public func parseSignedProbeImageManifest(
  length: UInt64, read: (UInt64) -> UInt8
) -> (layout: ProbeImageLayout, manifest: ProbeManifest)? {
  guard length >= 64 else { return nil }
  let architecture: ProbeArchitecture
  switch probeELF16(read, 18) {
  case 183: architecture = .aarch64
  case 62: architecture = .x64
  case 243: architecture = .rv64
  default: return nil
  }
  guard let layout = parseProbeELFImage(length: length, architecture: architecture, read: read),
    let manifest = parseSignedProbeManifest(
      layout.manifestLength, { read(layout.manifestOffset + $0) },
      architecture: architecture)
  else { return nil }
  return (layout, manifest)
}

/// Validate the ELF container and parse the manifest in one immutable read
/// path. This is the shape kernel attachment should consume: there is no
/// separate caller-supplied manifest copy whose bytes can diverge from the
/// pinned signed image.
public func parseProbeImageManifest(
  length: UInt64, architecture: ProbeArchitecture, hardening: UInt64,
  train: ProbeTrainVersion, read: (UInt64) -> UInt8
) -> ProbeManifest? {
  guard let image = parseProbeELFImage(length: length, architecture: architecture, read: read)
  else { return nil }
  return parseProbeManifest(
    image.manifestLength,
    { index in read(image.manifestOffset + index) },
    architecture: architecture, hardening: hardening, train: train)
}
