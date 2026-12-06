// §27.4 signed probe metadata. This is the canonical contents of the
// `.tarwin.probe` section in the native ELF image produced by the compile
// service; it is not a second executable container. Every integer is little
// endian. The section is exact canonical binary bytes, so two semantically
// identical probes cannot have different signed metadata spellings.
public enum ProbeArchitecture: UInt8, Sendable {
  case aarch64 = 1
  case x64 = 2
  case rv64 = 3
}

public struct ProbeTrainVersion: Equatable, Sendable {
  public let year: UInt8
  public let month: UInt8
  public let week: UInt8

  public init(year: UInt8, month: UInt8, week: UInt8) {
    self.year = year
    self.month = month
    self.week = week
  }
}

public enum ProbeManifestLayout {
  public static let headerBytes: UInt64 = 40
  public static let mapBytes: UInt64 = 24
  public static let maxBytes: UInt64 = headerBytes + 64 * mapBytes
}

public struct ProbeManifest: Equatable, Sendable {
  public let hook: ProbeHook
  public let hookIdentifier: UInt64
  public let architecture: ProbeArchitecture
  public let train: ProbeTrainVersion
  public let hardening: UInt64
  public let worstCaseCost: UInt64
  public let mapCount: UInt64
  public let byteCount: UInt64

  // ProbeManifest values are constructed only by parseProbeManifest. The map
  // entries themselves are reread from the immutable signed bytes so this
  // value cannot become a writable copy detached from the authenticated image.
  public func map(_ index: UInt64, read: (UInt64) -> UInt8) -> ProbeMapShape? {
    if index >= mapCount { return nil }
    let at = ProbeManifestLayout.headerBytes + index * ProbeManifestLayout.mapBytes
    guard let kind = ProbeMapKind(rawValue: read(at)) else { return nil }
    return ProbeMapShape(
      kind: kind, capacity: probeLittleEndian(read, at + 8, 8),
      elementSize: probeLittleEndian(read, at + 16, 8))
  }
}

func probeLittleEndian(_ read: (UInt64) -> UInt8, _ at: UInt64, _ bytes: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < bytes {
    value |= UInt64(read(at + index)) << (index * 8)
    index += 1
  }
  return value
}

func probeReservedZero(_ read: (UInt64) -> UInt8, _ at: UInt64, _ bytes: UInt64) -> Bool {
  var index: UInt64 = 0
  while index < bytes {
    if read(at + index) != 0 { return false }
    index += 1
  }
  return true
}

func validManifestTrain(_ train: ProbeTrainVersion) -> Bool {
  // Year is the two-digit train year and may wrap to zero; it is not validity
  // evidence by itself. Exact equality with the running train is checked above.
  return train.month >= 1 && train.month <= 12 && train.week >= 1 && train.week <= 5
}

func validManifestShape(_ shape: ProbeMapShape) -> Bool {
  return validProbeMapShape(shape)
}

func validManifestMap(_ read: (UInt64) -> UInt8, _ at: UInt64) -> Bool {
  guard let kind = ProbeMapKind(rawValue: read(at)), probeReservedZero(read, at + 1, 7) else {
    return false
  }
  return validManifestShape(
    ProbeMapShape(
      kind: kind, capacity: probeLittleEndian(read, at + 8, 8),
      elementSize: probeLittleEndian(read, at + 16, 8)))
}

func writeProbeByte(_ at: UInt64, _ value: UInt8, _ write: (UInt64, UInt8) -> Bool) -> Bool {
  return write(at, value)
}

func writeProbeInteger(
  _ at: UInt64, _ value: UInt64, _ bytes: UInt64, _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  var index: UInt64 = 0
  while index < bytes {
    if !writeProbeByte(at + index, UInt8((value >> (index * 8)) & 255), write) { return false }
    index += 1
  }
  return true
}

/// Emit the canonical `.tarwin.probe` section. The compile service calls this
/// only after the verifier accepts the module for `hook`; the emitted cost and
/// map list are therefore the facts the kernel later compares, not annotations
/// chosen by probe source. The caller must validate the complete boolean result
/// before exposing the output buffer as signing input.
public func encodeProbeManifest(
  hook: ProbeHook, hookIdentifier: UInt64, architecture: ProbeArchitecture,
  train: ProbeTrainVersion, hardening: UInt64, worstCaseCost: UInt64,
  mapCount: UInt64, map: (UInt64) -> ProbeMapShape?,
  write: (UInt64, UInt8) -> Bool
) -> Bool {
  if !validManifestTrain(train) || hookIdentifier == 0 || worstCaseCost == 0
    || worstCaseCost > ProbeLimit.instructions || mapCount > 64
    || !ProbeHardeningPolicy.validWord(hardening, architecture: architecture)
  {
    return false
  }
  let length = ProbeManifestLayout.headerBytes + mapCount * ProbeManifestLayout.mapBytes
  var index: UInt64 = 0
  while index < length {
    if !writeProbeByte(index, 0, write) { return false }
    index += 1
  }
  if !writeProbeByte(0, 84, write) || !writeProbeByte(1, 80, write)
    || !writeProbeByte(2, 77, write) || !writeProbeByte(3, 70, write)
    || !writeProbeByte(4, 1, write) || !writeProbeByte(5, hook.rawValue, write)
    || !writeProbeByte(6, architecture.rawValue, write) || !writeProbeByte(7, UInt8(mapCount), write)
    || !writeProbeByte(8, train.year, write) || !writeProbeByte(9, train.month, write)
    || !writeProbeByte(10, train.week, write)
    || !writeProbeInteger(12, hardening, 8, write)
    || !writeProbeInteger(20, worstCaseCost, 8, write)
    || !writeProbeInteger(28, hookIdentifier, 8, write)
  {
    return false
  }
  index = 0
  while index < mapCount {
    guard let shape = map(index), validManifestShape(shape) else { return false }
    let at = ProbeManifestLayout.headerBytes + index * ProbeManifestLayout.mapBytes
    if !writeProbeByte(at, shape.kind.rawValue, write)
      || !writeProbeInteger(at + 8, shape.capacity, 8, write)
      || !writeProbeInteger(at + 16, shape.elementSize, 8, write)
    {
      return false
    }
    index += 1
  }
  return true
}

/// Parse the complete canonical manifest carried by one target architecture,
/// without yet comparing its train or hardening word with the running kernel.
/// This is internal evidence extraction for authenticated bytes; attach uses
/// the public comparison entry point below.
func parseSignedProbeManifest(
  _ length: UInt64, _ read: (UInt64) -> UInt8,
  architecture requiredArchitecture: ProbeArchitecture
) -> ProbeManifest? {
  if length < ProbeManifestLayout.headerBytes || length > ProbeManifestLayout.maxBytes {
    return nil
  }
  if read(0) != 84 || read(1) != 80 || read(2) != 77 || read(3) != 70 {  // TPMF
    return nil
  }
  if read(4) != 1 { return nil }
  guard let hook = ProbeHook(rawValue: read(5)),
    let architecture = ProbeArchitecture(rawValue: read(6)), architecture == requiredArchitecture
  else { return nil }
  let mapCount = UInt64(read(7))
  if mapCount > 64
    || length != ProbeManifestLayout.headerBytes + mapCount * ProbeManifestLayout.mapBytes
  {
    return nil
  }
  let train = ProbeTrainVersion(year: read(8), month: read(9), week: read(10))
  if !validManifestTrain(train) || read(11) != 0 { return nil }
  let hardening = probeLittleEndian(read, 12, 8)
  let cost = probeLittleEndian(read, 20, 8)
  let hookIdentifier = probeLittleEndian(read, 28, 8)
  if cost == 0 || cost > ProbeLimit.instructions
    || hookIdentifier == 0 || !probeReservedZero(read, 36, 4)
    || !ProbeHardeningPolicy.validWord(hardening, architecture: architecture)
  {
    return nil
  }
  var index: UInt64 = 0
  while index < mapCount {
    if !validManifestMap(read, ProbeManifestLayout.headerBytes + index * ProbeManifestLayout.mapBytes)
    {
      return nil
    }
    index += 1
  }
  return ProbeManifest(
    hook: hook, hookIdentifier: hookIdentifier, architecture: architecture, train: train,
    hardening: hardening, worstCaseCost: cost, mapCount: mapCount, byteCount: length)
}

/// Parse and authenticate the structural facts the kernel compares at attach.
/// The bytes must be the immutable `.tarwin.probe` section of the same pinned
/// image whose hybrid device-key/probe-role signature the caller verifies.
/// Architecture and train match exactly: kernel hook layouts and probe machine
/// code are train-private. `requiredHardening` is also exact; it is the
/// composition's complete kernel-probe code-model word, not a caller-chosen
// subset.
public func parseProbeManifest(
  _ length: UInt64, _ read: (UInt64) -> UInt8,
  architecture requiredArchitecture: ProbeArchitecture,
  hardening requiredHardening: UInt64,
  train requiredTrain: ProbeTrainVersion
) -> ProbeManifest? {
  guard let manifest = parseSignedProbeManifest(
    length, read, architecture: requiredArchitecture),
    manifest.hardening == requiredHardening, manifest.train == requiredTrain
  else { return nil }
  return manifest
}
