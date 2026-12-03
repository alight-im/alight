/// The exact x64 processor identity consumed by the train-versioned CPU
/// mitigation table of Tarwin §25.8. CPUID leaf 0 supplies the three vendor
/// words and leaf 1 EAX supplies stepping, base/extended family and
/// base/extended model. The architecture package owns the architectural
/// decode; security policy remains in `tarwin-security`, which layer-0 code
/// cannot import.
public struct X64ProcessorIdentity: Equatable, Sendable {
  /// CPUID leaf-0 EBX, ECX and EDX in architectural register order.
  public let vendorEBX: UInt32
  public let vendorECX: UInt32
  public let vendorEDX: UInt32
  /// CPUID leaf-1 display family after applying the extended-family rule.
  public let family: UInt32
  /// CPUID leaf-1 display model after applying the extended-model rule.
  public let model: UInt32
  /// CPUID leaf-1 stepping bits 3...0.
  public let stepping: UInt32

  /// Decode raw leaf registers. All input bits are representable: this type
  /// is machine evidence, not an admission decision. A vendor mismatch or an
  /// unknown model is security-table business, never a decode failure.
  @_semantics("tarwin.context.any")
  public init(cpuid0EBX: UInt32, cpuid0ECX: UInt32, cpuid0EDX: UInt32, cpuid1EAX: UInt32) {
    vendorEBX = cpuid0EBX
    vendorECX = cpuid0ECX
    vendorEDX = cpuid0EDX
    stepping = cpuid1EAX & 0xf
    let baseFamily = (cpuid1EAX >> 8) & 0xf
    let baseModel = (cpuid1EAX >> 4) & 0xf
    let extendedFamily = (cpuid1EAX >> 20) & 0xff
    let extendedModel = (cpuid1EAX >> 16) & 0xf
    family = baseFamily == 0xf ? baseFamily + extendedFamily : baseFamily
    model = baseFamily == 0x6 || baseFamily == 0xf
      ? baseModel + (extendedModel << 4)
      : baseModel
  }

  /// Decode the fixed stage-0 CPUID snapshot used by X64TargetFeatures:
  /// leaf 0 in words 0...3 and leaf 1 in words 8...11, each zero-extended in
  /// EAX, EBX, ECX, EDX order. Leaf 1 must be within the leaf-0 maximum;
  /// malformed or truncated evidence is no identity rather than a zero CPU.
  // Invariant: `words.count >= 12` is checked first in the guard, and only
  // words 0, 1, 2, 3 and 8 are read.
  @_semantics("tarwin.context.any")
  public init?(snapshot words: UnsafeBufferPointer<UInt64>) {
    guard words.count >= 12, unsafe words[0] >= 1, unsafe words[0] <= UInt64(UInt32.max),
      unsafe words[1] <= UInt64(UInt32.max), unsafe words[2] <= UInt64(UInt32.max),
      unsafe words[3] <= UInt64(UInt32.max), unsafe words[8] <= UInt64(UInt32.max)
    else { return nil }
    unsafe self.init(
      cpuid0EBX: UInt32(words[1]), cpuid0ECX: UInt32(words[2]),
      cpuid0EDX: UInt32(words[3]), cpuid1EAX: UInt32(words[8]))
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's identity through the privileged CPUID primitive.
  /// The read is two independent leaf queries and cannot be atomic across a
  /// hotplug transition; boot composition serializes CPU admission before the
  /// identity can change.
  // Invariant: Each row is a local four-word `InlineArray` that lives for the
  // whole closure, bound to its own element type; `x64ReadCPUID` writes
  // exactly four words into it, and the indices read are 0...3.
  @_semantics("tarwin.context.any")
  public func x64ReadProcessorIdentity() -> X64ProcessorIdentity? {
    var leaf0 = InlineArray<4, UInt32>(repeating: 0)
    var leaf1 = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &leaf0) { raw0 in
      let row0 = unsafe raw0.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: row0), unsafe row0[0] >= 1 else { return nil }
      return withUnsafeMutableBytes(of: &leaf1) { raw1 in
        let row1 = unsafe raw1.bindMemory(to: UInt32.self)
        guard unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: row1) else { return nil }
        return unsafe X64ProcessorIdentity(
          cpuid0EBX: row0[1], cpuid0ECX: row0[2], cpuid0EDX: row0[3],
          cpuid1EAX: row1[0])
      }
    }
  }
#endif
