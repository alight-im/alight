import KCore

/// Why an authenticated release boot configuration could not be produced.
///
/// These are fail-closed loader outcomes, not a recovery shell or a reason to
/// try bytes from another member. The archive-signature and member-digest
/// closures are the platform cryptographic boundary: the first must verify the
/// complete immutable archive against the platform key chain, and the second
/// must calculate the member's BLAKE3 digest and compare all 32 expected bytes
/// in constant time before returning true.
public enum BootSetConfigurationRefusal: Equatable, Sendable {
  case archiveSignatureInvalid
  case invalidArchive
  case missingConfiguration
  case compressedConfiguration
  case malformedConfiguration
  /// The parsed configuration requests a debug-only kernel option without
  /// the authenticated debug-image flag (decision BO-095).
  case debugOnlyKernelOptionsOnNonDebugImage
  case configurationDigestInvalid
  case scratchUnavailable
}

/// The result of authenticating and parsing the release `boot.json` member.
public enum BootSetConfigurationAuthentication: Equatable, Sendable {
  case authenticated(BootConfiguration)
  case refused(BootSetConfigurationRefusal)
}

private struct BootConfigurationMemberName: ByteSource {
  func byteCount() -> UInt64 { 9 }
  func byteAt(_ offset: UInt64) -> UInt8 {
    // "boot.json"; callers are bounded by byteCount. A switch avoids allocating
    // in the no-allocation boot profile.
    switch offset {
    case 0: return 98
    case 1, 2: return 111
    case 3: return 116
    case 4: return 46
    case 5: return 106
    case 6: return 115
    case 7: return 111
    default: return 110
    }
  }
}

/// Authenticate the containing boot set, authenticate the exact `boot.json`
/// member against its archive digest, copy that bounded member once, and only
/// then interpret it as configuration policy.
///
/// The ordering is part of the boot contract: no archive member bytes become
/// configuration merely because they parse. `archiveSignature` runs first and
/// must authorize the complete immutable archive under the platform key chain
/// for this boot path. `memberDigest` receives the same immutable archive, the
/// member payload extent and the 32 digest bytes carried by the already
/// authenticated archive directory; it must perform the BLAKE3 verification of
/// that exact payload. The function itself is algorithm-independent so the UEFI
/// and SoC tarboot compositions link the same policy code with their constant-
/// time cryptographic providers.
///
/// `scratch` is private, exclusive loader storage of at least 4,096 bytes and
/// must be disjoint from the archive. It is not zeroed or retained by this
/// function; only the parsed value is used. A parsed configuration whose
/// debug-only kernel options contradict its debug-image flag is exact
/// refusal evidence, not input tarboot may mask into a valid handoff.
/// A successful result still must be admitted with `admitBootConfiguration`
/// against the protected slot selection and monotonic security floor.
public func authenticateBootSetConfiguration<S: ByteSource>(
  archive: S,
  scratch: UnsafeMutableRawBufferPointer,
  allowedKernelOptions: () -> UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?,
  archiveSignature: (S) -> Bool,
  memberDigest: (S, UInt64, UInt64, UnsafeRawBufferPointer) -> Bool
) -> BootSetConfigurationAuthentication {
  guard archiveSignature(archive) else { return .refused(.archiveSignatureInvalid) }

  let member = findBootMember(archive, name: BootConfigurationMemberName())
  guard member.validArchive else { return .refused(.invalidArchive) }
  guard member.found else { return .refused(.missingConfiguration) }
  guard member.compression == 0 else { return .refused(.compressedConfiguration) }
  guard member.size > 0, member.size <= 4096, member.stored == member.size,
    validExtent(member.offset, length: member.size),
    member.offset + member.size <= archive.byteCount(),
    validExtent(member.digestAt, length: 32),
    member.digestAt + 32 <= archive.byteCount()
  else { return .refused(.malformedConfiguration) }
  guard scratch.count >= 4096, scratch.baseAddress != nil else { return .refused(.scratchUnavailable) }

  var expected = InlineArray<32, UInt8>(repeating: 0)
  withUnsafeMutableBytes(of: &expected) { bytes in
    for i in 0..<32 { bytes[i] = archive.byteAt(member.digestAt + UInt64(i)) }
  }
  let digestOK = withUnsafeBytes(of: expected) { bytes in
    memberDigest(archive, member.offset, member.size, bytes)
  }
  guard digestOK else { return .refused(.configurationDigestInvalid) }

  let count = Int(member.size)
  for i in 0..<count { scratch[i] = archive.byteAt(member.offset + UInt64(i)) }
  let bytes = UnsafeRawBufferPointer(rebasing: scratch[..<count])
  guard let configuration = parseBootConfiguration(
    bytes, allowedKernelOptions: allowedKernelOptions(), flagBit: flagBit)
  else { return .refused(.malformedConfiguration) }
  guard validBootCommandOptionSecurityRelation(
    flags: configuration.flags, kernelOptions: configuration.kernelOptions)
  else { return .refused(.debugOnlyKernelOptionsOnNonDebugImage) }
  return .authenticated(configuration)
}
