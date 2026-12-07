import KCore

/// x64 page-attribute-table memory types. The raw values are the architectural
/// encodings stored in each byte of IA32_PAT; values not listed here are
/// reserved and are never accepted as a Tarwin cache-policy answer.
public enum X64MemoryType: UInt8, Equatable, Sendable {
  case uncacheable = 0
  case writeCombining = 1
  case writeThrough = 4
  case writeProtect = 5
  case writeBack = 6
  /// UC-: uncacheable unless an MTRR write-combining range overrides it.
  case uncacheableMinus = 7
}

/// The model-specific register holding the eight PAT memory-type bytes.
public enum X64PageAttributeMSR {
  public static let pat: UInt32 = 0x277
}

/// CPUID evidence for the page attribute table. Keeping this as evidence
/// rather than a Boolean parameter prevents a composition from inventing the
/// mechanism: bit sixteen of the executing CPU's CPUID.1:EDX row is the only
/// architectural admission for the MSR.
public struct X64PageAttributeEvidence: Equatable, Sendable {
  public let present: Bool

  @_semantics("tarwin.context.any")
  public init(cpuid1EDX: UInt64) {
    present = cpuid1EDX & (UInt64(1) << 16) != 0
  }
}

/// Decode one PAT entry. Nil means the index is outside the architectural
/// eight-entry table or the byte is a reserved memory-type encoding.
@_semantics("tarwin.context.any")
public func x64PageAttributeEntry(_ image: UInt64, index: UInt8) -> X64MemoryType? {
  guard index < 8 else { return nil }
  return X64MemoryType(rawValue: UInt8((image >> (UInt64(index) * 8)) & 0xff))
}

/// The effective memory type Tarwin requires for one object cache policy.
/// Device and uncached mappings deliberately share UC: exclusion of device
/// memory from ordinary cacheable access is a mapping/ownership decision,
/// while the strongest normal-memory type x64 can encode is UC.
@_semantics("tarwin.context.any")
public func x64TarwinMemoryType(for policy: MemoryCachePolicy) -> X64MemoryType {
  switch policy {
  case .writeBack: return .writeBack
  case .writeCombining: return .writeCombining
  case .uncached, .device: return .uncacheable
  }
}

/// Whether a PAT image supplies the effective memory type Tarwin's leaf
/// encoding requires for `policy`. This predicate is behavioral rather than
/// a comparison with a preferred byte pattern: firmware may arrive with a
/// different legal image, but once Tarwin publishes its own indices the
/// memory type at each index must be exact.
@_semantics("tarwin.context.any")
public func x64PageAttributeImage(
  _ image: UInt64, supplies policy: MemoryCachePolicy
) -> Bool {
  x64PageAttributeEntry(image, index: UInt8(x64CachePatIndex(policy)))
    == x64TarwinMemoryType(for: policy)
}

/// The exact machine register boundary used by PAT publication. It is CPU
/// local and performs no serialization, retry or machine-wide replication:
/// boot composition invokes the publication on every logical processor after
/// processor admission proves the mechanism.
public protocol X64PageAttributeRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeMSR(_ number: UInt32, _ value: UInt64)
}

/// The outcome of one CPU's PAT publication attempt. `missingEvidence` means
/// no MSR was touched. `alreadyExact` means the readback already supplied the
/// complete Tarwin image and no redundant write was issued. `installed` means
/// exactly one write followed by exact readback. `readbackMismatch` means a
/// write was issued but the machine did not publish the image; boot must fail
/// closed because writable and device mappings cannot rely on their encoded
/// cache policies.
public enum X64PageAttributePublication: Equatable, Sendable {
  case missingEvidence
  case alreadyExact
  case installed
  case readbackMismatch(observed: UInt64)

  /// Whether the CPU ended the operation with exact Tarwin PAT evidence.
  @_semantics("tarwin.context.any")
  public var exact: Bool {
    switch self {
    case .alreadyExact, .installed: return true
    case .missingEvidence, .readbackMismatch(_): return false
    }
  }
}

/// Publish Tarwin's complete PAT image on the executing CPU. The operation
/// first verifies CPUID evidence, then reads the live MSR. An exact live
/// image is already proof and is not rewritten; otherwise the complete image
/// is written in one MSR operation and read back before success is reported.
/// There is no partial-entry programming state: either all eight entries are
/// the Tarwin image or publication is not evidence.
@_semantics("tarwin.context.any")
public func x64PublishPageAttributeTable<R: X64PageAttributeRegisters>(
  evidence: X64PageAttributeEvidence,
  registers: inout R
) -> X64PageAttributePublication {
  guard evidence.present else { return .missingEvidence }
  guard registers.readMSR(X64PageAttributeMSR.pat) != x64CachePat else {
    return .alreadyExact
  }
  registers.writeMSR(X64PageAttributeMSR.pat, x64CachePat)
  let observed = registers.readMSR(X64PageAttributeMSR.pat)
  return observed == x64CachePat ? .installed : .readbackMismatch(observed: observed)
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's PAT CPUID evidence. Nil means even the basic
  /// CPUID leaf needed to interpret the feature bit is absent; a present leaf
  /// with bit sixteen clear is exact negative evidence, not nil. Boot
  /// composition owns the serialized processor-admission window and repeats
  /// the question on every logical processor.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; every x64ReadCPUID call writes exactly those four aligned words,
  // values are copied before reuse and no pointer escapes.
  @_semantics("tarwin.context.any")
  public func x64ReadPageAttributeEvidence() -> X64PageAttributeEvidence? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: words) else { return nil }
      let maximumLeaf = unsafe words[0]
      guard maximumLeaf >= 1,
        unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: words)
      else { return nil }
      return X64PageAttributeEvidence(cpuid1EDX: UInt64(unsafe words[3]))
    }
  }

  /// The executing CPU's PAT register boundary. It carries no state and no
  /// policy; caller-owned boot composition decides when the publication point
  /// is safe and repeats it on every logical processor.
  public struct X64LocalPageAttributeRegisters: X64PageAttributeRegisters {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public mutating func readMSR(_ number: UInt32) -> UInt64 {
      x64MSR(number)
    }

    @_semantics("tarwin.context.any")
    public mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
      x64WriteMSR(number, value)
    }
  }
#endif
