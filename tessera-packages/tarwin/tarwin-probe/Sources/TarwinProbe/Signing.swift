// §27.4 device-key probe authentication. The signature object is detached
// from the immutable ELF image because the kernel image parser deliberately
// accepts no signature or key metadata as ELF content. Its canonical bytes are
// exactly one Ed25519 signature followed by one ML-DSA-65 signature; object
// type and fixed length supply the meaning, so there is no self-describing
// header whose fields could diverge. Both halves sign one domain-separated
// input naming the probe purpose and the exact image bytes.
public enum ProbeDeviceSignatureLayout {
  public static let ed25519Bytes: UInt64 = 64
  public static let mldsa65Bytes: UInt64 = 3309
  public static let bytes: UInt64 = ed25519Bytes + mldsa65Bytes
}

public enum ProbeSigningInputLayout {
  // "Tarwin probe image v1" followed by NUL, then the image length as u64le.
  public static let domainBytes: UInt64 = 22
  public static let lengthBytes: UInt64 = 8
  public static let fixedBytes: UInt64 = domainBytes + lengthBytes
}

func probeSigningDomainByte(_ index: UInt64) -> UInt8 {
  switch index {
  case 0: return 84  // T
  case 1, 15: return 97  // a
  case 2, 8: return 114  // r
  case 3: return 119  // w
  case 4, 13: return 105  // i
  case 5: return 110  // n
  case 6, 12, 18: return 32  // space
  case 7: return 112  // p
  case 9: return 111  // o
  case 10: return 98  // b
  case 11, 17: return 101  // e
  case 14: return 109  // m
  case 16: return 103  // g
  case 19: return 118  // v
  case 20: return 49  // 1
  case 21: return 0
  default: return 0
  }
}

func probeSigningLittleEndian(_ value: UInt64, _ index: UInt64) -> UInt8 {
  return UInt8((value >> (index * 8)) & 255)
}

/// Total bytes of the canonical signing input for an image of `imageLength`
/// bytes, or nil when the length addition overflows.
public func probeSigningInputBytes(_ imageLength: UInt64) -> UInt64? {
  guard imageLength <= UInt64.max - ProbeSigningInputLayout.fixedBytes else { return nil }
  return ProbeSigningInputLayout.fixedBytes + imageLength
}

/// Byte `index` of the canonical signing input: the purpose domain, exact
/// image length, then exact immutable image bytes. The explicit length keeps
/// the encoding unambiguous if a future probe artifact contains an embedded
/// length-like byte pattern; it is not a compression or truncation point.
public func probeSigningInputByte(
  _ index: UInt64, imageLength: UInt64, imageByte: (UInt64) -> UInt8
) -> UInt8 {
  if index < ProbeSigningInputLayout.domainBytes { return probeSigningDomainByte(index) }
  if index < ProbeSigningInputLayout.fixedBytes {
    return probeSigningLittleEndian(imageLength, index - ProbeSigningInputLayout.domainBytes)
  }
  return imageByte(index - ProbeSigningInputLayout.fixedBytes)
}

/// Write exactly the canonical signing input. The writer returns false and no
/// input exists if any output byte cannot be written.
public func writeProbeSigningInput(
  imageLength: UInt64, imageByte: (UInt64) -> UInt8,
  write: (UInt64, UInt8) -> Bool
) -> Bool {
  guard let total = probeSigningInputBytes(imageLength) else { return false }
  var index: UInt64 = 0
  while index < total {
    if !write(index, probeSigningInputByte(index, imageLength: imageLength, imageByte: imageByte)) {
      return false
    }
    index += 1
  }
  return true
}
