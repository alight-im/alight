/// Kernel-side reader of the canonical boot-configuration member of a measured
/// boot set.
///
/// The release boot set carries `boot.json` as canonical JSON because that is
/// an existing boot-protocol wire contract. Its object keys, array ordering,
/// absence of whitespace and integer spellings are part of the measured bytes,
/// not presentation choices. This reader validates that closed revision-one
/// schema without allocating. It deliberately does not assign meanings to flag
/// names: flag and option authorization belongs to the image-signature policy
/// already enforced by the loader before handoff. The kernel uses the parsed
/// slot and requested kernel-option bits only to prove that TBIB describes the
/// same measured configuration rather than a substituted second opinion.
public struct KernelBootConfiguration: Equatable, Sendable {
  /// TBIB slot encoding: zero for A, one for B and two for recovery.
  public let slot: UInt8
  /// Kernel command-option bits requested by the measured configuration.
  public let kernelOptions: UInt64
  /// Anti-rollback version carried by the measured boot set.
  public let securityVersion: UInt64

  public init(slot: UInt8, kernelOptions: UInt64, securityVersion: UInt64) {
    self.slot = slot
    self.kernelOptions = kernelOptions
    self.securityVersion = securityVersion
  }
}

/// Why bytes named `boot.json` are not the closed canonical boot
/// configuration of this train. These cases are format evidence only; the
/// archive digest and platform signature remain separate proofs.
public enum KernelBootConfigurationParseFailure: Error, Equatable, Sendable {
  /// The member is empty, exceeds the fixed 4 KiB configuration bound or is
  /// not exactly the closed key sequence and object shape of this train.
  case invalidSchema
  /// A flag is empty, overlong, unterminated or outside the train's ASCII
  /// lowercase-letter, digit and hyphen spelling set.
  case invalidFlag
  /// Flags are not sorted bytewise without duplicates.
  case nonCanonicalFlags
  /// A kernel-option bit number is malformed, outside zero through 63 or not
  /// in strictly increasing canonical order.
  case invalidKernelOptions
  /// The anti-rollback version is not a canonical JSON integer representable
  /// by the interoperable 53-bit integer contract.
  case invalidSecurityVersion
  /// The slot is not exactly `A`, `B` or `recovery`.
  case invalidSlot
}

private func consumeKernelBootToken(
  _ token: StaticString, in bytes: UnsafeRawBufferPointer, at position: inout Int
) -> Bool {
  guard token.utf8CodeUnitCount <= bytes.count - position else { return false }
  for index in 0..<token.utf8CodeUnitCount
  where bytes[position + index] != token.utf8Start[index] {
    return false
  }
  position += token.utf8CodeUnitCount
  return true
}

private func kernelBootFlagByte(_ byte: UInt8) -> Bool {
  (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte == 45
}

private func kernelBootBytesBefore(
  _ bytes: UnsafeRawBufferPointer, _ left: Range<Int>, _ right: Range<Int>
) -> Bool {
  let common = min(left.count, right.count)
  for index in 0..<common {
    let x = bytes[left.lowerBound + index]
    let y = bytes[right.lowerBound + index]
    if x != y { return x < y }
  }
  return left.count < right.count
}

/// Parse the measured `boot.json` member without copying or allocating.
///
/// Inputs over 4,096 bytes are not boot configurations. Flags must be ASCII
/// lowercase letters, digits and hyphens, at most 32 bytes, sorted bytewise
/// with no duplicates. Kernel options are decimal bit numbers zero through
/// 63 in strictly increasing order and are returned as a bitmask. The
/// security version is a canonical JSON integer no larger than 2^53−1. The
/// result is structural evidence only: it is not signature authorization,
/// anti-rollback admission or permission to use any individual option bit.
public func parseKernelBootConfiguration(
  _ bytes: UnsafeRawBufferPointer
) -> Result<KernelBootConfiguration, KernelBootConfigurationParseFailure> {
  guard bytes.count > 0, bytes.count <= 4096, bytes.baseAddress != nil
  else { return .failure(.invalidSchema) }
  var position = 0
  guard consumeKernelBootToken("{\"flags\":[", in: bytes, at: &position)
  else { return .failure(.invalidSchema) }

  var previousFlag: Range<Int>?
  if position < bytes.count, bytes[position] != 93 {
    while true {
      guard position < bytes.count, bytes[position] == 34 else { return .failure(.invalidFlag) }
      position += 1
      let start = position
      while position < bytes.count, kernelBootFlagByte(bytes[position]) { position += 1 }
      let end = position
      guard end > start, end - start <= 32, position < bytes.count, bytes[position] == 34
      else { return .failure(.invalidFlag) }
      position += 1
      if let previous = previousFlag, !kernelBootBytesBefore(bytes, previous, start..<end) {
        return .failure(.nonCanonicalFlags)
      }
      previousFlag = start..<end
      guard position < bytes.count else { return .failure(.invalidSchema) }
      if bytes[position] == 93 { break }
      guard bytes[position] == 44 else { return .failure(.invalidSchema) }
      position += 1
    }
  }
  guard position < bytes.count, bytes[position] == 93 else { return .failure(.invalidSchema) }
  position += 1
  guard consumeKernelBootToken(",\"kernelOptions\":[", in: bytes, at: &position)
  else { return .failure(.invalidSchema) }

  var options: UInt64 = 0
  var previousOption = -1
  if position < bytes.count, bytes[position] != 93 {
    while true {
      guard position < bytes.count else { return .failure(.invalidKernelOptions) }
      var value = 0
      if bytes[position] == 48 {
        position += 1
        guard position >= bytes.count || bytes[position] < 48 || bytes[position] > 57
        else { return .failure(.invalidKernelOptions) }
      } else {
        guard bytes[position] >= 49, bytes[position] <= 57
        else { return .failure(.invalidKernelOptions) }
        while position < bytes.count, bytes[position] >= 48, bytes[position] <= 57 {
          value = value * 10 + Int(bytes[position] - 48)
          guard value <= 63 else { return .failure(.invalidKernelOptions) }
          position += 1
        }
      }
      guard value > previousOption else { return .failure(.invalidKernelOptions) }
      previousOption = value
      options |= UInt64(1) << value
      guard position < bytes.count else { return .failure(.invalidSchema) }
      if bytes[position] == 93 { break }
      guard bytes[position] == 44 else { return .failure(.invalidSchema) }
      position += 1
    }
  }
  guard position < bytes.count, bytes[position] == 93 else { return .failure(.invalidSchema) }
  position += 1
  guard consumeKernelBootToken(",\"securityVersion\":", in: bytes, at: &position)
  else { return .failure(.invalidSchema) }

  var version: UInt64 = 0
  guard position < bytes.count else { return .failure(.invalidSecurityVersion) }
  if bytes[position] == 48 {
    position += 1
    guard position >= bytes.count || bytes[position] < 48 || bytes[position] > 57
    else { return .failure(.invalidSecurityVersion) }
  } else {
    guard bytes[position] >= 49, bytes[position] <= 57
    else { return .failure(.invalidSecurityVersion) }
    while position < bytes.count, bytes[position] >= 48, bytes[position] <= 57 {
      let (timesTen, multiplicationOverflow) = version.multipliedReportingOverflow(by: 10)
      let (next, additionOverflow) = timesTen.addingReportingOverflow(UInt64(bytes[position] - 48))
      guard !multiplicationOverflow, !additionOverflow, next <= 9_007_199_254_740_991
      else { return .failure(.invalidSecurityVersion) }
      version = next
      position += 1
    }
  }
  guard consumeKernelBootToken(",\"slot\":\"", in: bytes, at: &position)
  else { return .failure(.invalidSchema) }

  let slot: UInt8
  if consumeKernelBootToken("A\"", in: bytes, at: &position) {
    slot = 0
  } else if consumeKernelBootToken("B\"", in: bytes, at: &position) {
    slot = 1
  } else if consumeKernelBootToken("recovery\"", in: bytes, at: &position) {
    slot = 2
  } else {
    return .failure(.invalidSlot)
  }
  guard consumeKernelBootToken("}", in: bytes, at: &position), position == bytes.count
  else { return .failure(.invalidSchema) }
  return .success(
    KernelBootConfiguration(slot: slot, kernelOptions: options, securityVersion: version))
}
