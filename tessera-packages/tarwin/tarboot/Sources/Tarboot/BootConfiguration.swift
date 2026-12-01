/// Release boot-configuration parser for the canonical JSON member of a boot set.
///
/// The schema is intentionally closed and exactly ordered:
/// `{"flags":[...],"kernelOptions":[...],"securityVersion":N,"slot":S}`. Canonical object order,
/// absent whitespace and the tiny string/integer subsets below are part of the
/// format, so a byte-for-byte measurement is also the only accepted spelling.
/// Parsing never allocates and never trusts the input merely because it parses:
/// the containing archive and the flag/option policy must be authenticated
/// against the kernel image's signature before use.
public struct BootConfiguration: Equatable, Sendable {
  /// 0 for A, 1 for B and 2 for recovery, matching TBIB's slot encoding.
  public let slot: UInt8
  /// Signature-policy-assigned flag bits. No bit has a loader meaning by itself.
  public let flags: UInt64
  /// Requested kernel command-option bits, already checked against the signed allowance.
  public let kernelOptions: UInt64
  /// Anti-rollback version carried by the authenticated boot set.
  public let securityVersion: UInt64

  public init(slot: UInt8, flags: UInt64, kernelOptions: UInt64, securityVersion: UInt64) {
    self.slot = slot
    self.flags = flags
    self.kernelOptions = kernelOptions
    self.securityVersion = securityVersion
  }
}

/// How an authenticated release boot configuration relates to the protected
/// slot selection already made for this boot.
public enum BootConfigurationAdmission: Equatable, Sendable {
  case normal(BootSlot)
  case recovery
  case rollback
  case slotMismatch
  case securityFloorUnavailable
  case selectionUnavailable
}

/// Admit a release boot configuration only for the exact boot path selected
/// through protected state. The archive, signer chain, image notes and flag
/// policy must already have been authenticated; this function does not make
/// ESP bytes trustworthy. Equality with the anti-rollback floor is a valid
/// boot, while every lower version is `TARWIN-B0002`. A missing counter or an
/// uncertain protected-state write is no boot at all, never a fallback to a
/// lesser proof.
public func admitBootConfiguration(
  _ configuration: BootConfiguration,
  selection: ProtectedBootSelection,
  securityFloor: UInt64?
) -> BootConfigurationAdmission {
  guard let securityFloor else { return .securityFloorUnavailable }
  guard configuration.securityVersion >= securityFloor else { return .rollback }
  switch selection {
  case .persistenceUncertain:
    return .selectionUnavailable
  case .recovery:
    return configuration.slot == 2 ? .recovery : .slotMismatch
  case .slot(let slot):
    guard configuration.slot == slot.rawValue else { return .slotMismatch }
    return .normal(slot)
  }
}

private func consumeBootToken(_ token: StaticString, in bytes: UnsafeRawBufferPointer, at pos: inout Int)
  -> Bool
{
  guard token.utf8CodeUnitCount <= bytes.count - pos else { return false }
  for i in 0..<token.utf8CodeUnitCount where bytes[pos + i] != token.utf8Start[i] {
    return false
  }
  pos += token.utf8CodeUnitCount
  return true
}

private func bootFlagByte(_ byte: UInt8) -> Bool {
  (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
}

private func bootBytesBefore(_ bytes: UnsafeRawBufferPointer, _ a: Range<Int>, _ b: Range<Int>) -> Bool {
  let common = min(a.count, b.count)
  for i in 0..<common {
    let x = bytes[a.lowerBound + i]
    let y = bytes[b.lowerBound + i]
    if x != y { return x < y }
  }
  return a.count < b.count
}

/// Parse and policy-check a release boot configuration.
///
/// `flagBit` is the image-signature policy: it returns the bit number assigned
/// to an exact flag spelling, or nil when the flag is not allowed. Returning a
/// bit number does not itself authorize duplicates or noncanonical ordering.
/// `allowedKernelOptions` is the kernel image signature's bitmask. Any
/// requested bit outside it invalidates the whole configuration.
///
/// Flags are ASCII lowercase letters, digits and hyphens, at most 32 bytes,
/// sorted bytewise with no duplicates. Kernel options are decimal bit numbers
/// 0 through 63 in strictly increasing order. The security version is a
/// canonical JSON integer no larger than 2^53−1. Inputs over 4,096 bytes are
/// not boot configurations.
public func parseBootConfiguration(
  _ bytes: UnsafeRawBufferPointer,
  allowedKernelOptions: UInt64,
  flagBit: (UnsafeRawBufferPointer) -> UInt8?
) -> BootConfiguration? {
  guard bytes.count > 0, bytes.count <= 4096 else { return nil }
  var pos = 0
  guard consumeBootToken("{\"flags\":[", in: bytes, at: &pos) else { return nil }

  var flags: UInt64 = 0
  var previousFlag: Range<Int>?
  if pos < bytes.count, bytes[pos] != 93 {
    while true {
      guard pos < bytes.count, bytes[pos] == 34 else { return nil }
      pos += 1
      let start = pos
      while pos < bytes.count, bootFlagByte(bytes[pos]) { pos += 1 }
      let end = pos
      guard end > start, end - start <= 32, pos < bytes.count, bytes[pos] == 34 else { return nil }
      pos += 1
      if let previous = previousFlag, !bootBytesBefore(bytes, previous, start..<end) { return nil }
      previousFlag = start..<end
      guard let bit = flagBit(UnsafeRawBufferPointer(rebasing: bytes[start..<end])), bit < 64 else {
        return nil
      }
      let flagMask = UInt64(1) << bit
      guard flags & flagMask == 0 else { return nil }
      flags |= flagMask
      guard pos < bytes.count else { return nil }
      if bytes[pos] == 93 { break }
      guard bytes[pos] == 44 else { return nil }
      pos += 1
    }
  }
  guard pos < bytes.count, bytes[pos] == 93 else { return nil }
  pos += 1
  guard consumeBootToken(",\"kernelOptions\":[", in: bytes, at: &pos) else { return nil }

  var options: UInt64 = 0
  var previousOption = -1
  if pos < bytes.count, bytes[pos] != 93 {
    while true {
      guard pos < bytes.count else { return nil }
      var value = 0
      if bytes[pos] == 48 {
        pos += 1
        guard pos >= bytes.count || bytes[pos] < 48 || bytes[pos] > 57 else { return nil }
      } else {
        guard bytes[pos] >= 49, bytes[pos] <= 57 else { return nil }
        while pos < bytes.count, bytes[pos] >= 48, bytes[pos] <= 57 {
          value = value * 10 + Int(bytes[pos] - 48)
          guard value <= 63 else { return nil }
          pos += 1
        }
      }
      guard value > previousOption else { return nil }
      previousOption = value
      options |= UInt64(1) << value
      guard pos < bytes.count else { return nil }
      if bytes[pos] == 93 { break }
      guard bytes[pos] == 44 else { return nil }
      pos += 1
    }
  }
  guard pos < bytes.count, bytes[pos] == 93 else { return nil }
  pos += 1
  guard options & ~allowedKernelOptions == 0 else { return nil }
  guard consumeBootToken(",\"securityVersion\":", in: bytes, at: &pos) else { return nil }

  var version: UInt64 = 0
  guard pos < bytes.count else { return nil }
  if bytes[pos] == 48 {
    pos += 1
    guard pos >= bytes.count || bytes[pos] < 48 || bytes[pos] > 57 else { return nil }
  } else {
    guard bytes[pos] >= 49, bytes[pos] <= 57 else { return nil }
    while pos < bytes.count, bytes[pos] >= 48, bytes[pos] <= 57 {
      version = version * 10 + UInt64(bytes[pos] - 48)
      // Larger values cannot be expressed as interoperable canonical JSON integers.
      guard version <= 9_007_199_254_740_991 else { return nil }
      pos += 1
    }
  }
  guard consumeBootToken(",\"slot\":\"", in: bytes, at: &pos) else { return nil }

  let slot: UInt8
  if consumeBootToken("A\"", in: bytes, at: &pos) {
    slot = 0
  } else if consumeBootToken("B\"", in: bytes, at: &pos) {
    slot = 1
  } else if consumeBootToken("recovery\"", in: bytes, at: &pos) {
    slot = 2
  } else {
    return nil
  }
  guard consumeBootToken("}", in: bytes, at: &pos), pos == bytes.count else { return nil }
  return BootConfiguration(slot: slot, flags: flags, kernelOptions: options, securityVersion: version)
}
