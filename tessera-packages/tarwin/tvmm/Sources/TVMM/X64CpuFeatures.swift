// The x64 "CPU feature set" word of `VirtualMachine.create` (§23.3, §24.2
// "features the configuration selects from the host's"; decisions HV-030
// and VM-052), as tvmm names it: which instruction-set groups the guest
// has. The kernel defines the word (`X64GuestFeatures` in tarwin-hv); this
// is tvmm's binding of it, checked against the kernel's in
// `tarwin-hv/tests/TarwinHVPortTests`. A group is everything CPUID reports
// for one generation of the instruction set and the processor state it
// needs. What no group names every guest has.

/// What CPUID answers for one leaf.
public struct TvmmCpuidWords: Equatable, Sendable {
  public var eax, ebx, ecx, edx: UInt32
  public init(_ eax: UInt32, _ ebx: UInt32, _ ecx: UInt32, _ edx: UInt32) {
    self.eax = eax
    self.ebx = ebx
    self.ecx = ecx
    self.edx = edx
  }
  public static let zero = TvmmCpuidWords(0, 0, 0, 0)
}

public struct TvmmX64Features: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// SSE3, SSSE3, SSE4.1, SSE4.2, POPCNT, CMPXCHG16B and LAHF in long mode.
  public static let sse4 = TvmmX64Features(rawValue: 1 << 0)
  /// AES and carry-less multiplication.
  public static let aes = TvmmX64Features(rawValue: 1 << 1)
  /// AVX, FMA and F16C, with the AVX register state.
  public static let avx = TvmmX64Features(rawValue: 1 << 2)
  /// AVX2, BMI1, BMI2, LZCNT and MOVBE, and the AVX2 extensions. Needs `avx`.
  public static let avx2 = TvmmX64Features(rawValue: 1 << 3)
  /// AVX-512 in every part the host has, with its register state. Needs `avx2`.
  public static let avx512 = TvmmX64Features(rawValue: 1 << 4)
  /// The SHA extensions.
  public static let sha = TvmmX64Features(rawValue: 1 << 5)

  public static let all: TvmmX64Features = [.sse4, .aes, .avx, .avx2, .avx512, .sha]

  /// The groups as a configuration names them.
  public static let names: [(String, TvmmX64Features)] = [
    ("sse4", .sse4), ("aes", .aes), ("avx", .avx), ("avx2", .avx2), ("avx512", .avx512),
    ("sha", .sha),
  ]

  /// The set of the named groups; nil when a name is no group's.
  public init?(names: [String]) {
    var set: TvmmX64Features = []
    for name in names {
      guard let group = Self.names.first(where: { $0.0 == name }) else { return nil }
      set.insert(group.1)
    }
    self = set
  }

  /// The features a create word names, or nil when it names a group that
  /// does not exist or one without the group it needs.
  public init?(word: UInt64) {
    let value = TvmmX64Features(rawValue: word)
    guard Self.all.contains(value), !value.contains(.avx2) || value.contains(.avx),
      !value.contains(.avx512) || value.contains(.avx2)
    else { return nil }
    self = value
  }

  /// The groups one processor has, from its CPUID. A machine's host set is
  /// the intersection of this over every processor it may run on.
  public static func host(_ cpuid: (UInt32, UInt32) -> TvmmCpuidWords) -> TvmmX64Features {
    var features: TvmmX64Features = []
    let limit = cpuid(0, 0).eax
    let leaf1 = limit >= 1 ? cpuid(1, 0) : .zero
    let leaf7 = limit >= 7 ? cpuid(7, 0) : .zero
    // XCR0 components exist only with XSAVE.
    let state = limit >= 0xd && leaf1.ecx >> 26 & 1 != 0 ? cpuid(0xd, 0).eax : 0
    func has(_ word: UInt32, _ bits: UInt32) -> Bool { word & bits == bits }
    if has(leaf1.ecx, 1 << 0 | 1 << 9 | 1 << 13 | 1 << 19 | 1 << 20 | 1 << 23) {
      features.insert(.sse4)
    }
    if has(leaf1.ecx, 1 << 1 | 1 << 25) { features.insert(.aes) }
    if has(leaf1.ecx, 1 << 28), has(state, 1 << 2) { features.insert(.avx) }
    if features.contains(.avx), has(leaf7.ebx, 1 << 3 | 1 << 5 | 1 << 8) {
      features.insert(.avx2)
    }
    if features.contains(.avx2), has(leaf7.ebx, 1 << 16), has(state, 0xe0) {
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
  public func withheld(leaf: UInt32, subleaf: UInt32) -> TvmmCpuidWords {
    var r = TvmmCpuidWords.zero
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
    case (0x8000_0001, _):
      if sse4 { r.ecx |= 1 << 0 }
      if avx2 { r.ecx |= 1 << 5 }
    default: break
    }
    return r
  }
}
