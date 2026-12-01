// DICE compound identity derivation for the measurements tarboot makes before
// kernel entry. The current CDI is a secret platform input; the two digests
// are public measurements. This fixed-input HMAC-SHA256 construction allocates
// no heap storage and erases every intermediate key block before returning.
@available(macOS 26, *)
private func clear32(_ bytes: inout InlineArray<32, UInt8>) {
  for i in 0..<32 { bytes[i] = 0 }
}

@available(macOS 26, *)
private func clear64(_ bytes: inout InlineArray<64, UInt8>) {
  for i in 0..<64 { bytes[i] = 0 }
}

@available(macOS 26, *)
private func clear96(_ bytes: inout InlineArray<96, UInt8>) {
  for i in 0..<96 { bytes[i] = 0 }
}

@available(macOS 26, *)
private func clear145(_ bytes: inout InlineArray<145, UInt8>) {
  for i in 0..<145 { bytes[i] = 0 }
}

/// Derive the next compound device identifier from the current CDI and the
/// exact authenticated SHA-256 measurements of the selected boot set and boot
/// configuration.
///
/// The measurement input is the fixed, unambiguous byte string
/// `Tarwin DICE CDI 1` followed by the 32-byte boot-set digest and then the
/// 32-byte boot-configuration digest. HMAC-SHA256 uses the current CDI as its
/// key, padded with zeroes to the SHA-256 block size as RFC 2104 specifies.
/// This function only derives bytes. The platform owner must keep the current
/// CDI secret, expose only the derived identity required by its DICE chain,
/// and erase its copy when the chain no longer needs it.
@available(macOS 26, *)
public func deriveDiceCompoundID(
  current: borrowing InlineArray<32, UInt8>,
  bootSetDigest: borrowing InlineArray<32, UInt8>,
  bootConfigurationDigest: borrowing InlineArray<32, UInt8>
) -> InlineArray<32, UInt8> {
  var innerPad = InlineArray<64, UInt8>(repeating: 0x36)
  var outerPad = InlineArray<64, UInt8>(repeating: 0x5c)
  for i in 0..<32 {
    innerPad[i] ^= current[i]
    outerPad[i] ^= current[i]
  }

  var inner = InlineArray<145, UInt8>(repeating: 0)
  for i in 0..<64 { inner[i] = innerPad[i] }
  let domain = StaticString("Tarwin DICE CDI 1")
  for i in 0..<17 { inner[64 + i] = domain.utf8Start[i] }
  for i in 0..<32 {
    inner[81 + i] = bootSetDigest[i]
    inner[113 + i] = bootConfigurationDigest[i]
  }
  var innerDigest = withUnsafeBytes(of: &inner) { firmwareSHA256($0) }

  var outer = InlineArray<96, UInt8>(repeating: 0)
  for i in 0..<64 { outer[i] = outerPad[i] }
  for i in 0..<32 { outer[64 + i] = innerDigest[i] }
  let next = withUnsafeBytes(of: &outer) { firmwareSHA256($0) }

  clear64(&innerPad)
  clear64(&outerPad)
  clear145(&inner)
  clear32(&innerDigest)
  clear96(&outer)
  return next
}
