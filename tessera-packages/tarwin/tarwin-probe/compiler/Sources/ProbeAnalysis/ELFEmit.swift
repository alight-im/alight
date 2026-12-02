import TarwinProbe

/// Canonical layout facts for the compile service's native probe object. The
/// object is deliberately small and exact: one fully linked executable text
/// load, one immutable `.tarwin.probe` section and one section-name string
/// table. `textOffset` and `textAddress` are identical so the kernel parser can
/// reason about entry file bytes without a relocation or sliding loader.
public struct ProbeELFImagePlan: Equatable, Sendable {
  public let imageBytes: UInt64
  public let textOffset: UInt64
  public let textAddress: UInt64
  public let entry: UInt64
  public let manifestOffset: UInt64
  public let stringTableOffset: UInt64
  public let sectionTableOffset: UInt64

  public init(
    imageBytes: UInt64, textOffset: UInt64, textAddress: UInt64, entry: UInt64,
    manifestOffset: UInt64, stringTableOffset: UInt64, sectionTableOffset: UInt64
  ) {
    self.imageBytes = imageBytes
    self.textOffset = textOffset
    self.textAddress = textAddress
    self.entry = entry
    self.manifestOffset = manifestOffset
    self.stringTableOffset = stringTableOffset
    self.sectionTableOffset = sectionTableOffset
  }
}

func checkedAlignedUp(_ value: UInt64, _ alignment: UInt64) -> UInt64? {
  guard alignment != 0, (alignment & (alignment - 1)) == 0,
    value <= UInt64.max - (alignment - 1)
  else { return nil }
  return (value + alignment - 1) & ~(alignment - 1)
}

/// Plan the canonical probe ELF image before writing anything. `entryOffset`
/// is a file-backed byte offset inside the fully linked text input, not a
/// virtual address chosen by probe source. Manifest size is bounded by the
/// signed-manifest format; exact manifest contents remain the verifier's
/// responsibility.
public func planProbeELFImage(
  codeBytes: UInt64, entryOffset: UInt64, manifestBytes: UInt64
) -> ProbeELFImagePlan? {
  let textOffset = UInt64(0x1000)
  let textAddress = UInt64(0x1000)
  let stringTableBytes = UInt64(31)
  let sectionTableBytes = UInt64(4 * 64)
  guard codeBytes != 0, entryOffset < codeBytes,
    manifestBytes >= ProbeManifestLayout.headerBytes,
    manifestBytes <= ProbeManifestLayout.maxBytes,
    codeBytes <= UInt64.max - textOffset,
    entryOffset <= UInt64.max - textAddress
  else { return nil }
  let textEnd = textOffset + codeBytes
  guard let manifestOffset = checkedAlignedUp(textEnd, 8),
    manifestBytes <= UInt64.max - manifestOffset
  else { return nil }
  let stringTableOffset = manifestOffset + manifestBytes
  guard stringTableBytes <= UInt64.max - stringTableOffset,
    let sectionTableOffset = checkedAlignedUp(stringTableOffset + stringTableBytes, 8),
    sectionTableBytes <= UInt64.max - sectionTableOffset
  else { return nil }
  return ProbeELFImagePlan(
    imageBytes: sectionTableOffset + sectionTableBytes,
    textOffset: textOffset, textAddress: textAddress,
    entry: textAddress + entryOffset,
    manifestOffset: manifestOffset, stringTableOffset: stringTableOffset,
    sectionTableOffset: sectionTableOffset)
}

func writeELF8(_ at: UInt64, _ value: UInt64, _ write: (UInt64, UInt8) -> Bool) -> Bool {
  return write(at, UInt8(value & 255))
}

func writeELFInteger(
  _ at: UInt64, _ value: UInt64, _ bytes: UInt64, _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  var index: UInt64 = 0
  while index < bytes {
    if !writeELF8(at + index, value >> (index * 8), write) { return false }
    index += 1
  }
  return true
}

func writeELFBytes(
  _ at: UInt64, count: UInt64, byte: (UInt64) -> UInt8,
  write: (UInt64, UInt8) -> Bool
) -> Bool {
  var index: UInt64 = 0
  while index < count {
    if !write(at + index, byte(index)) { return false }
    index += 1
  }
  return true
}

func writeELFHeader(
  _ plan: ProbeELFImagePlan, _ architecture: ProbeArchitecture, _ elfFlags: UInt64,
  _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  return writeELF8(0, 0x7f, write) && writeELF8(1, 69, write)
    && writeELF8(2, 76, write) && writeELF8(3, 70, write)
    && writeELF8(4, 2, write) && writeELF8(5, 1, write)
    && writeELF8(6, 1, write)
    && writeELFInteger(16, 3, 2, write)
    && writeELFInteger(18, probeELFMachine(architecture), 2, write)
    && writeELFInteger(20, 1, 4, write)
    && writeELFInteger(24, plan.entry, 8, write)
    && writeELFInteger(32, 64, 8, write)
    && writeELFInteger(40, plan.sectionTableOffset, 8, write)
    && writeELFInteger(48, elfFlags, 4, write)
    && writeELFInteger(52, 64, 2, write)
    && writeELFInteger(54, 56, 2, write)
    && writeELFInteger(56, 1, 2, write)
    && writeELFInteger(58, 64, 2, write)
    && writeELFInteger(60, 4, 2, write)
    && writeELFInteger(62, 3, 2, write)
}

func writeELFProgram(
  _ plan: ProbeELFImagePlan, _ codeBytes: UInt64, _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  return writeELFInteger(64, 1, 4, write)  // PT_LOAD
    && writeELFInteger(68, 5, 4, write)  // PF_R | PF_X, never writable
    && writeELFInteger(72, plan.textOffset, 8, write)
    && writeELFInteger(80, plan.textAddress, 8, write)
    && writeELFInteger(88, 0, 8, write)
    && writeELFInteger(96, codeBytes, 8, write)
    && writeELFInteger(104, codeBytes, 8, write)
    && writeELFInteger(112, 0x1000, 8, write)
}

func writeELFSection(
  _ at: UInt64, name: UInt64, type: UInt64, flags: UInt64, address: UInt64,
  offset: UInt64, size: UInt64, alignment: UInt64, _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  return writeELFInteger(at, name, 4, write)
    && writeELFInteger(at + 4, type, 4, write)
    && writeELFInteger(at + 8, flags, 8, write)
    && writeELFInteger(at + 16, address, 8, write)
    && writeELFInteger(at + 24, offset, 8, write)
    && writeELFInteger(at + 32, size, 8, write)
    && writeELFInteger(at + 48, alignment, 8, write)
}

func writeELFStringTable(_ at: UInt64, _ write: (UInt64, UInt8) -> Bool) -> Bool {
  // NUL, ".text", NUL, ".tarwin.probe", NUL, ".shstrtab", NUL.
  let bytes: [UInt8] = [
    0, 46, 116, 101, 120, 116, 0,
    46, 116, 97, 114, 119, 105, 110, 46, 112, 114, 111, 98, 101, 0,
    46, 115, 104, 115, 116, 114, 116, 97, 98, 0,
  ]
  var index: UInt64 = 0
  while index < UInt64(bytes.count) {
    if !write(at + index, bytes[Int(index)]) { return false }
    index += 1
  }
  return true
}

/// Emit a canonical native probe ELF image around fully linked machine code.
/// The compile service remains responsible for producing that code under the
/// kernel target's code model and hardening, resolving every relocation before
/// this point, and signing the complete emitted bytes with the device key in
/// the probe role. ELF processor/ABI flags are rejected: target hardening is
/// the exact manifest word, not unexamined ELF metadata. This function returns
/// the exact image byte count, or zero for invalid input or a failed output
/// write; callers must treat zero as no image and must not expose any
/// partially written output.
public func emitProbeELFImage(
  architecture: ProbeArchitecture,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64,
  manifestBytes: UInt64, manifestByte: (UInt64) -> UInt8,
  write: (UInt64, UInt8) -> Bool
) -> UInt64 {
  guard elfFlags == 0, let plan = planProbeELFImage(
    codeBytes: codeBytes, entryOffset: entryOffset, manifestBytes: manifestBytes)
  else { return 0 }

  var index: UInt64 = 0
  while index < plan.imageBytes {
    if !write(index, 0) { return 0 }
    index += 1
  }
  guard writeELFHeader(plan, architecture, elfFlags, write),
    writeELFProgram(plan, codeBytes, write),
    writeELFBytes(plan.textOffset, count: codeBytes, byte: codeByte, write: write),
    writeELFBytes(plan.manifestOffset, count: manifestBytes, byte: manifestByte, write: write),
    writeELFStringTable(plan.stringTableOffset, write),
    writeELFSection(
      plan.sectionTableOffset + 64, name: 1, type: 1, flags: 6,
      address: plan.textAddress, offset: plan.textOffset, size: codeBytes,
      alignment: 16, write),
    writeELFSection(
      plan.sectionTableOffset + 128, name: 7, type: 1, flags: 0,
      address: 0, offset: plan.manifestOffset, size: manifestBytes,
      alignment: 8, write),
    writeELFSection(
      plan.sectionTableOffset + 192, name: 21, type: 3, flags: 0,
      address: 0, offset: plan.stringTableOffset, size: 31,
      alignment: 1, write)
  else { return 0 }
  return plan.imageBytes
}

public enum ProbeImageEmission {
  case emitted(cost: UInt64, imageBytes: UInt64)
  case analysisFailed(AnalysisFailure)
  case manifestInvalid
  case imageInvalid
  case writeFailed
}

/// The compile-service pipeline up to the signing boundary: verify the same
/// structured control flow and map declarations whose cost and shapes are
/// encoded, construct the canonical native ELF around the fully linked machine
/// code, and only then hand the exact bytes to the caller's signing step. The
/// signer is deliberately a caller of these bytes rather than an input that can
/// alter cost, hook or map facts after verification.
public func emitVerifiedProbeELFImage(
  terms: [ProbeTerm], hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64,
  write: (UInt64, UInt8) -> Bool
) -> ProbeImageEmission {
  let analysis = worstCase(terms, hook, maps: maps)
  let cost: UInt64
  switch analysis {
  case .failure(let failure): return .analysisFailed(failure)
  case .success(let verified): cost = verified
  }
  guard maps.count <= 64 else { return .manifestInvalid }
  let manifestLength = ProbeManifestLayout.headerBytes
    + UInt64(maps.count) * ProbeManifestLayout.mapBytes
  var manifest = [UInt8](repeating: 0, count: Int(manifestLength))
  guard encodeProbeManifest(
    hook: hook, hookIdentifier: hookIdentifier, architecture: architecture,
    train: train, hardening: hardening, worstCaseCost: cost,
    mapCount: UInt64(maps.count),
    map: { index in index < UInt64(maps.count) ? maps[Int(index)] : nil },
    write: { index, byte in
      manifest[Int(index)] = byte
      return true
    })
  else { return .manifestInvalid }
  guard planProbeELFImage(
    codeBytes: codeBytes, entryOffset: entryOffset, manifestBytes: manifestLength) != nil,
    probeEntryLandingPadValid(
      architecture: architecture, codeBytes: codeBytes,
      entryOffset: entryOffset, byte: codeByte)
  else { return .imageInvalid }
  let imageBytes = emitProbeELFImage(
    architecture: architecture,
    codeBytes: codeBytes, codeByte: codeByte, entryOffset: entryOffset,
    elfFlags: elfFlags,
    manifestBytes: manifestLength, manifestByte: { manifest[Int($0)] },
    write: write)
  if imageBytes == 0 { return .writeFailed }
  return .emitted(cost: cost, imageBytes: imageBytes)
}
