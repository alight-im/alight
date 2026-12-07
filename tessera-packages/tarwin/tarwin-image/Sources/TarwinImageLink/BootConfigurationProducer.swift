import Tarboot

// Production of the signed boot set's canonical `boot.json` member (Tarwin
// §6.3). Tarboot owns the consumer parser and the signer-class allowance;
// this producer deliberately composes those same rules rather than treating
// canonical JSON as convenient text. The emitted bytes are reparsed under the
// exact allowance before they leave the API, so a configuration no boot chain
// of this train could admit never leaves the producer.

/// The slot a canonical boot configuration names.
///
/// The raw values are the Appendix A.1 and `BootConfiguration` wire values:
/// zero for A, one for B and two for recovery. Recovery is a separate boot
/// path, not an update slot, and is spelled out here because confusing it with
/// slot B would create artifacts that pass structural parsing but fail the
/// protected-slot admission they were built for.
public enum BootConfigurationSlot: UInt8, Equatable, Sendable {
  case a = 0
  case b = 1
  case recovery = 2

  /// The exact string the canonical JSON member carries.
  public var wireSpelling: String {
    switch self {
    case .a: return "A"
    case .b: return "B"
    case .recovery: return "recovery"
    }
  }
}

/// Why canonical boot-configuration production refuses its input.
public enum BootConfigurationProductionRejection: Error, Equatable, Sendable {
  /// A flag is empty, longer than the wire limit or contains a byte outside
  /// the closed lowercase-letter/digit/hyphen spelling the consumer accepts.
  case malformedFlag(String)
  /// The same exact flag spelling was requested more than once.
  case duplicateFlag(String)
  /// Two distinct flag spellings claim the same policy bit. The consumer
  /// cannot represent that as one bitset and must not choose between them.
  case flagBitCollision(flag: String, bit: UInt8)
  /// The signer class does not authorize this exact flag spelling.
  case unauthorizedFlag(String)
  /// The requested command-option mask contains a bit train 26.11.1 does not
  /// assign. Such a bit is invalid in the handoff, never forward-compatible
  /// data the kernel may ignore.
  case unassignedKernelOptions(UInt64)
  /// The requested options are assigned but outside the allowance of the
  /// signer class that will authenticate the boot set.
  case kernelOptionsOutsideSignerAllowance(requested: UInt64, allowance: UInt64)
  /// Keeping the early console or verbose bootstrap detail was requested
  /// without the authenticated debug-image flag the security relation needs.
  case debugOptionsWithoutDebugImage
  /// The anti-rollback version cannot be represented as the interoperable
  /// canonical JSON integer the consumer accepts.
  case securityVersionNotCanonicalJSONInteger(UInt64)
  /// The canonical object exceeded the consumer's fixed 4,096-byte member
  /// bound. This is a fail-closed input validation result, not truncation.
  case canonicalFormTooLarge
  /// Internal producer/consumer disagreement: the just-emitted canonical
  /// bytes did not reparse under the same policy to the same configuration.
  /// The API returns no bytes in that case because they are not evidence the
  /// consumer contract admits.
  case producedConfigurationRejected
}

/// The greatest anti-rollback version representable as the interoperable
/// canonical JSON integer tarboot's consumer accepts.
public let bootConfigurationMaximumSecurityVersion: UInt64 = 9_007_199_254_740_991

/// The fixed byte bound tarboot's consumer applies to one canonical
/// boot-configuration member. Production never truncates into this bound: a
/// candidate over it is rejected before emission.
public let bootConfigurationCanonicalMemberByteLimit = 4096

/// A canonical `boot.json` member and the exact configuration tarboot's
/// consumer parser proves from it.
public struct ProducedBootConfiguration: Equatable, Sendable {
  /// The canonical member bytes, with no trailing newline or whitespace.
  public let bytes: [UInt8]
  /// The parsed semantic configuration exactly as tarboot represents it.
  public let configuration: BootConfiguration

  // Internal by design: only the producer may pair bytes with a proven
  // configuration. A public initializer would let callers manufacture false
  // evidence for a pair no consumer reparse established.
  init(bytes: [UInt8], configuration: BootConfiguration) {
    self.bytes = bytes
    self.configuration = configuration
  }
}

private func appendDecimal(_ value: UInt64, to bytes: inout [UInt8]) {
  if value == 0 {
    bytes.append(48)
    return
  }
  var digits: [UInt8] = []
  var remaining = value
  while remaining != 0 {
    digits.append(UInt8(48 + remaining % 10))
    remaining /= 10
  }
  for digit in digits.reversed() { bytes.append(digit) }
}

private func appendASCII(_ text: String, to bytes: inout [UInt8]) {
  bytes.append(contentsOf: text.utf8)
}

private func bootConfigurationFlagByte(_ byte: UInt8) -> Bool {
  (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
}

/// Produce the canonical boot-configuration member for one boot set.
///
/// `flags` are exact policy spellings such as `debug`; they are canonicalized
/// into the consumer's required bytewise order. `kernelOptions` is the mask of
/// train-assigned command-option bits being requested. `signer` is the class
/// whose detached boot-set signature will authenticate the archive, or nil for
/// an explicitly unsigned bring-up archive, because section 6.3's allowance is
/// a property of that verified signer class rather than a fact embedded in the
/// JSON. The producer validates the complete
/// closed spelling and policy relation before writing anything: flag bytes,
/// duplicates, bit collisions, signer authorization, assigned option bits,
/// signer option allowance, the debug-image/security relation and the
/// consumer's canonical integer and member-size bounds.
///
/// The returned bytes are then reparsed with tarboot's production parser under
/// the same signer policy. Equality of that parse with the intended
/// configuration is part of the artifact proof: callers receive either bytes
/// whose canonical meaning is exact or a rejection and no partial artifact.
public func produceBootConfiguration(
  slot: BootConfigurationSlot,
  flags: [String],
  kernelOptions: UInt64,
  securityVersion: UInt64,
  signer: BootSignerClass?
) throws(BootConfigurationProductionRejection) -> ProducedBootConfiguration {
  guard securityVersion <= bootConfigurationMaximumSecurityVersion else {
    throw .securityVersionNotCanonicalJSONInteger(securityVersion)
  }

  var validated: [[UInt8]] = []
  validated.reserveCapacity(flags.count)
  var usedFlagBits: UInt64 = 0
  for flag in flags {
    let flagBytes = Array(flag.utf8)
    let wellFormed = !flagBytes.isEmpty && flagBytes.count <= 32
      && flagBytes.allSatisfy { bootConfigurationFlagByte($0) }
    guard wellFormed else { throw .malformedFlag(flag) }
    guard !validated.contains(where: { $0 == flagBytes }) else {
      throw .duplicateFlag(flag)
    }
    let bit = flagBytes.withUnsafeBytes { raw in
      bootFlagBit(raw, signer: signer)
    }
    guard let bit, bit < 64 else { throw .unauthorizedFlag(flag) }
    let mask = UInt64(1) << bit
    guard usedFlagBits & mask == 0 else {
      throw .flagBitCollision(flag: flag, bit: bit)
    }
    usedFlagBits |= mask
    validated.append(flagBytes)
  }
  validated.sort { $0.lexicographicallyPrecedes($1) }

  guard kernelOptions & ~bootCommandOptionAssignmentMask == 0 else {
    throw .unassignedKernelOptions(kernelOptions & ~bootCommandOptionAssignmentMask)
  }
  let allowance = allowedBootKernelOptions(signer: signer)
  guard kernelOptions & ~allowance == 0 else {
    throw .kernelOptionsOutsideSignerAllowance(requested: kernelOptions, allowance: allowance)
  }
  guard validBootCommandOptionSecurityRelation(flags: usedFlagBits, kernelOptions: kernelOptions)
  else { throw .debugOptionsWithoutDebugImage }

  var bytes: [UInt8] = []
  appendASCII("{\"flags\":[", to: &bytes)
  for (index, flag) in validated.enumerated() {
    if index != 0 { bytes.append(44) }
    bytes.append(34)
    bytes.append(contentsOf: flag)
    bytes.append(34)
  }
  appendASCII("],\"kernelOptions\":[", to: &bytes)
  var wroteOption = false
  for bit in UInt64(0)..<UInt64(64) where kernelOptions & (UInt64(1) << bit) != 0 {
    if wroteOption { bytes.append(44) }
    appendDecimal(bit, to: &bytes)
    wroteOption = true
  }
  appendASCII("],\"securityVersion\":", to: &bytes)
  appendDecimal(securityVersion, to: &bytes)
  appendASCII(",\"slot\":\"", to: &bytes)
  appendASCII(slot.wireSpelling, to: &bytes)
  appendASCII("\"}", to: &bytes)
  guard bytes.count <= bootConfigurationCanonicalMemberByteLimit else {
    throw .canonicalFormTooLarge
  }

  let intended = BootConfiguration(
    slot: slot.rawValue, flags: usedFlagBits, kernelOptions: kernelOptions,
    securityVersion: securityVersion)
  let reparsed = bytes.withUnsafeBytes { raw in
    parseBootConfiguration(
      raw,
      allowedKernelOptions: allowance,
      flagBit: { (rawFlag: UnsafeRawBufferPointer) -> UInt8? in
        bootFlagBit(rawFlag, signer: signer)
      })
  }
  guard reparsed == intended else { throw .producedConfigurationRejected }
  return ProducedBootConfiguration(bytes: bytes, configuration: intended)
}
