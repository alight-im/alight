// §23.3 "CPU feature set" on x64 (decision HV-030): the word of
// `VirtualMachine.create` that says which instruction-set groups the guest
// has. A group is everything CPUID reports for one generation of the
// instruction set and the processor state it needs; a machine created
// without a group has none of its CPUID bits and cannot enable its state.
// What no group names (the base instruction set, and whatever else the
// hypervisor virtualizes) every guest has.

public struct X64GuestFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// SSE3, SSSE3, SSE4.1, SSE4.2, POPCNT, CMPXCHG16B and LAHF in long mode.
  public static let sse4 = X64GuestFeatures(rawValue: 1 << 0)
  /// AES and carry-less multiplication.
  public static let aes = X64GuestFeatures(rawValue: 1 << 1)
  /// AVX, FMA and F16C, with the AVX register state.
  public static let avx = X64GuestFeatures(rawValue: 1 << 2)
  /// AVX2, BMI1, BMI2, LZCNT and MOVBE, and the AVX2 extensions. Needs `avx`.
  public static let avx2 = X64GuestFeatures(rawValue: 1 << 3)
  /// AVX-512 and AVX10 in every part the host has, with their register
  /// state. Needs `avx2`.
  public static let avx512 = X64GuestFeatures(rawValue: 1 << 4)
  /// The SHA extensions.
  public static let sha = X64GuestFeatures(rawValue: 1 << 5)

  // Spelled as raw values: an option set written as an array literal
  // allocates, which the kernel profile forbids.
  public static let all = X64GuestFeatures(
    rawValue: sse4.rawValue | aes.rawValue | avx.rawValue | avx2.rawValue | avx512.rawValue
      | sha.rawValue)

  /// The features a create word names, or nil when it names a group that
  /// does not exist or one without the group it needs.
  public init?(word: UInt64) {
    let value = X64GuestFeatures(rawValue: word)
    guard Self.all.contains(value), !value.contains(.avx2) || value.contains(.avx),
      !value.contains(.avx512) || value.contains(.avx2)
    else { return nil }
    self = value
  }

  /// What a create word asks of a host: the features, `.invalid` for a word
  /// that names no feature set, `.featureUnavailable` for one this host
  /// does not have.
  public static func admit(word: UInt64, host: X64GuestFeatures) -> Result<X64GuestFeatures, HvError>
  {
    guard let features = X64GuestFeatures(word: word) else { return .failure(.invalid) }
    return host.contains(features) ? .success(features) : .failure(.featureUnavailable)
  }

  /// Whether CPUID supplies coherent usable AVX10 instruction evidence.
  /// CPUID.7.1:EDX[19] is only the architecture enumeration: the version in
  /// CPUID.24.0:EBX[7:0] and at least one vector length in EBX[18:16] must
  /// also be present. A malformed or unreachable leaf-24 row is absence of
  /// the feature, never a version-one guess. Even the narrower vector
  /// lengths use the architectural opmask/ZMM state encoding, so state
  /// admission is checked separately rather than weakened by width.
  static func coherentAVX10Evidence(host cpuid: (UInt32, UInt32) -> X64CpuidResult) -> Bool {
    guard cpuid(0, 0).eax >= 0x24 else { return false }
    let leaf70 = cpuid(7, 0)
    guard leaf70.eax >= 1 else { return false }
    guard cpuid(7, 1).edx & (1 << 19) != 0 else { return false }
    let row = cpuid(0x24, 0).ebx
    return row & 0xff != 0 && row & (7 << 16) != 0
  }

  /// The groups one processor has, from its CPUID. A machine's host set is
  /// the intersection of this over every processor it may run on.
  public static func host(_ cpuid: (UInt32, UInt32) -> X64CpuidResult) -> X64GuestFeatures {
    var features = X64GuestFeatures(rawValue: 0)
    let limit = cpuid(0, 0).eax
    let leaf1 = limit >= 1 ? cpuid(1, 0) : .zero
    let leaf7 = limit >= 7 ? cpuid(7, 0) : .zero
    let extendedLimit = cpuid(0x8000_0000, 0).eax
    let extended1 = extendedLimit >= 0x8000_0001 ? cpuid(0x8000_0001, 0) : .zero
    // XCR0 components exist only with XSAVE.
    let state = limit >= 0xd && leaf1.ecx >> 26 & 1 != 0 ? cpuid(0xd, 0).eax : 0
    func has(_ word: UInt32, _ bits: UInt32) -> Bool { word & bits == bits }
    // LAHF in long mode is part of the same scalar generation but is
    // enumerated in the extended leaf; a host cannot satisfy the group from
    // leaf one alone.
    if has(leaf1.ecx, 1 << 0 | 1 << 9 | 1 << 13 | 1 << 19 | 1 << 20 | 1 << 23),
      has(extended1.ecx, 1 << 0)
    {
      features.insert(.sse4)
    }
    if has(leaf1.ecx, 1 << 1 | 1 << 25) { features.insert(.aes) }
    // AVX's foundation bit does not imply the FMA or F16C members of the
    // generation. They are separate CPUID bits but one machine feature
    // group, as is their shared YMM register state.
    // XCR0's AVX component is not independently usable: the architecture
    // requires the SSE state component beside it before YMM instructions are
    // enabled. x87 state is architectural bit zero and cannot be absent.
    if has(leaf1.ecx, 1 << 12 | 1 << 28 | 1 << 29), has(state, 1 << 1 | 1 << 2) {
      features.insert(.avx)
    }
    // MOVBE and LZCNT are enumerated apart from AVX2/BMI1/BMI2. All five
    // instructions are one group: omitting either side here would create a
    // machine whose CPUID promises instructions the creation admission had
    // not proved on every host processor.
    if features.contains(.avx), has(leaf7.ebx, 1 << 3 | 1 << 5 | 1 << 8),
      has(leaf1.ecx, 1 << 22), has(extended1.ecx, 1 << 5)
    {
      features.insert(.avx2)
    }
    // Legacy AVX-512 and coherent AVX10 are alternative instruction
    // enumerations over the same opmask/ZMM state closure. AVX10-only
    // processors are not demoted to scalar guests merely because they lack
    // the legacy AVX512F bit.
    if features.contains(.avx2), has(state, 1 << 1 | 1 << 2 | 0xe0),
      has(leaf7.ebx, 1 << 16) || coherentAVX10Evidence(host: cpuid)
    {
      features.insert(.avx512)
    }
    if has(leaf7.ebx, 1 << 29) { features.insert(.sha) }
    return features
  }

  /// XCR0 components a guest may not enable because it lacks their group.
  public var withheldExtendedState: UInt64 {
    (contains(.avx) ? 0 : 1 << 2) | (contains(.avx512) ? 0 : 0xe0)
  }

  /// The CPUID bits of `leaf`, `subleaf` a guest does not see because it
  /// lacks their group. Only feature-flag leaves have any; what the
  /// extended-state leaf says follows from `withheldExtendedState`.
  public func withheld(leaf: UInt32, subleaf: UInt32) -> X64CpuidResult {
    var r = X64CpuidResult.zero
    let sse4 = !contains(.sse4), aes = !contains(.aes), avx = !contains(.avx)
    let avx2 = !contains(.avx2), avx512 = !contains(.avx512), sha = !contains(.sha)
    switch (leaf, subleaf) {
    case (1, _):
      if sse4 { r.ecx |= 1 << 0 | 1 << 9 | 1 << 13 | 1 << 19 | 1 << 20 | 1 << 23 }
      if aes { r.ecx |= 1 << 1 | 1 << 25 }
      if avx { r.ecx |= 1 << 12 | 1 << 28 | 1 << 29 }
      if avx2 { r.ecx |= 1 << 22 }
    case (7, 0):
      if avx2 { r.ebx |= 1 << 3 | 1 << 5 | 1 << 8 }
      if avx512 {
        r.ebx |= 1 << 16 | 1 << 17 | 1 << 21 | 0xdc00_0000
        r.ecx |= 1 << 1 | 1 << 6 | 1 << 11 | 1 << 12 | 1 << 14
        r.edx |= 1 << 2 | 1 << 3 | 1 << 8 | 1 << 23
      }
      if sha { r.ebx |= 1 << 29 }
      // The vector forms of AES and carry-less multiplication.
      if aes || avx { r.ecx |= 1 << 9 | 1 << 10 }
    case (7, 1):
      // AVX-VNNI, AVX-IFMA; AVX-VNNI-INT8, AVX-NE-CONVERT, AVX-VNNI-INT16.
      if avx2 {
        r.eax |= 1 << 4 | 1 << 23
        r.edx |= 1 << 4 | 1 << 5 | 1 << 10
      }
      // AVX512-BF16; AVX10.
      if avx512 {
        r.eax |= 1 << 5
        r.edx |= 1 << 19
      }
    case (0x24, 0):
      // AVX10's version and vector-length evidence. EAX is the leaf's
      // structural maximum-subleaf value rather than group evidence, while
      // subleaf 1 is not published by the hypervisor at all.
      if avx512 { r.ebx |= 0xff | 7 << 16 }
    case (0x8000_0001, _):
      if sse4 { r.ecx |= 1 << 0 }
      if avx2 { r.ecx |= 1 << 5 }
    default: break
    }
    return r
  }
}
