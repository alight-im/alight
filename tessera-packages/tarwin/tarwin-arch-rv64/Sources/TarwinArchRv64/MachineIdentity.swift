/// The exact rv64 machine identity consumed by the train-versioned CPU
/// mitigation table of Tarwin §25.8. The kernel runs in HS/S-mode and cannot
/// read the machine-mode mvendorid/marchid/mimpid CSRs directly; SBI 2.0's
/// BASE extension is the architectural firmware boundary for the same three
/// values. Security-table interpretation remains in `tarwin-security`, which
/// this layer-0 package cannot import.
public struct RvMachineIdentity: Equatable, Sendable {
  /// SBI BASE `sbi_get_mvendorid`, machine architecture and implementation.
  /// Zero is representable machine evidence (the architecture uses it for
  /// non-commercial or unassigned implementations), never a failure here;
  /// SBI transport failure is represented by the reader returning nil.
  public let vendor: UInt64
  public let architecture: UInt64
  public let implementation: UInt64

  @_semantics("tarwin.context.any")
  public init(vendor: UInt64, architecture: UInt64, implementation: UInt64) {
    self.vendor = vendor
    self.architecture = architecture
    self.implementation = implementation
  }

  /// Decode the three complete-success qwords written by
  /// `tarwin_sbi_model_identity`, in the order mvendorid, marchid, mimpid.
  /// Truncated evidence is no identity rather than a partially zero CPU.
  // Invariant: `words.count >= 3` is checked first, and words 0, 1 and 2 are
  // read.
  @_semantics("tarwin.context.any")
  public init?(serialized words: UnsafeBufferPointer<UInt64>) {
    guard words.count >= 3 else { return nil }
    unsafe self.init(vendor: words[0], architecture: words[1], implementation: words[2])
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_sbi_model_identity")
  @_semantics("tarwin.context.any")
  private func sbiModelIdentity(_ out: UInt64) -> UInt64

  /// Read the executing machine's identity through SBI. A nil result means
  /// firmware rejected or failed one of the three BASE calls; composition
  /// treats that as unsupported CPU evidence because §25.8 permits no guessed
  /// mitigation row. CPU admission serialization and hotplug exclusion are
  /// boot-composition invariants.
  // Invariant: `values` is a local three-word `InlineArray` that lives for
  // the whole closure, bound to its own element type after its alignment was
  // checked; the SBI routine writes exactly three words into it and indices
  // 0...2 are read.
  @_semantics("tarwin.context.any")
  @unsafe public func rvReadMachineIdentity() -> RvMachineIdentity? {
    var values = InlineArray<3, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &values) { raw in
      guard let base = raw.baseAddress, UInt(bitPattern: base) & 7 == 0,
        sbiModelIdentity(UInt64(UInt(bitPattern: base))) == 1
      else { return nil }
      let words = unsafe raw.bindMemory(to: UInt64.self)
      return unsafe RvMachineIdentity(vendor: words[0], architecture: words[1], implementation: words[2])
    }
  }
#endif
