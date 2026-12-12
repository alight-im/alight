/// AMD SVM TLB-control invalidation admission.
///
/// SVM has no separate host instruction that invalidates only translations
/// derived from nested page tables. The architectural retirement mechanism
/// for an ASID is the VMCB TLB_CONTROL value consumed by the next successful
/// VMRUN on a logical CPU. INVLPGA is a different guest-linear instruction,
/// has model-specific errata in kernel practice and is not a substitute for
/// nested-page-table retirement, so it is deliberately outside this surface.

/// Architecturally encoded VMCB TLB_CONTROL operations. Value 1 invalidates
/// translations for every ASID, value 3 the entries of the VMRUN's ASID, and
/// value 7 that ASID's non-global entries. Values outside this exact set are
/// malformed control state, never implementation-defined policy.
public enum X64SVMTLBControlOperation: UInt8, Equatable, Sendable {
  case none = 0
  case allASIDs = 1
  case currentASID = 3
  case currentASIDNonGlobal = 7
}

/// Whether one imported or reconstructed control byte is one of the exact
/// architectural operations. Other encodings fail closed.
@_semantics("tarwin.context.any")
public func x64SVMTLBControlOperation(_ value: UInt8) -> X64SVMTLBControlOperation? {
  X64SVMTLBControlOperation(rawValue: value)
}

/// CPUID.8000000A:EDX evidence for selective ASID flushes. Bit 6 is AMD's
/// flush-by-ASID capability. The all-ASIDs operation is the architectural
/// broad baseline; the selective current-ASID and current-ASID-non-global
/// forms require this evidence on the logical CPU whose VMRUN consumes the
/// control.
public struct X64SVMTLBFlushCapabilities: Equatable, Sendable {
  public static let flushByASIDBit = X64SVMNestedFeature.flushByASID

  public let featuresEDX: UInt64

  @_semantics("tarwin.context.any")
  public init(featuresEDX: UInt64) {
    self.featuresEDX = featuresEDX
  }

  @_semantics("tarwin.context.any")
  public var flushByASID: Bool {
    featuresEDX & Self.flushByASIDBit != 0
  }
}

/// The guest-translation scope an SVM edit or identifier-reuse event asks a
/// logical CPU's next VMRUN to retire.
public enum X64SVMTLBFlushRequest: Equatable, Sendable {
  /// Every translation of the VMCB's current ASID, global entries included.
  case currentASID
  /// The current ASID's non-global translations. This is exact only for an
  /// edit that cannot affect guest-global translations.
  case currentASIDNonGlobal
  /// Every translation of every ASID, the mandatory form before numeric ASID
  /// reuse when prior ownership cannot be proven clean.
  case allASIDs
}

/// The exact TLB_CONTROL operation selected after evidence admission.
/// `fallbackAllASIDs` records a broadening forced by missing flush-by-ASID
/// evidence; broadening is correctness-preserving but never silent.
public enum X64SVMTLBFlush: Equatable, Sendable {
  case currentASID
  case currentASIDNonGlobal
  case fallbackAllASIDs
  case allASIDs

  @_semantics("tarwin.context.any")
  public var operation: X64SVMTLBControlOperation {
    switch self {
    case .currentASID: return .currentASID
    case .currentASIDNonGlobal: return .currentASIDNonGlobal
    case .fallbackAllASIDs, .allASIDs: return .allASIDs
    }
  }

  @_semantics("tarwin.context.any")
  public var control: UInt8 { operation.rawValue }
}

/// Admit one SVM TLB flush for the logical CPU whose feature evidence is
/// `capabilities`. Broadening to all ASIDs is the only fallback: using a
/// selective encoding without the CPUID evidence would not be proof that the
/// edit's translations are gone.
@_semantics("tarwin.context.any")
public func x64SVMTLBFlush(
  _ request: X64SVMTLBFlushRequest,
  capabilities: X64SVMTLBFlushCapabilities
) -> X64SVMTLBFlush {
  switch request {
  case .currentASID:
    return capabilities.flushByASID ? .currentASID : .fallbackAllASIDs
  case .currentASIDNonGlobal:
    return capabilities.flushByASID ? .currentASIDNonGlobal : .fallbackAllASIDs
  case .allASIDs:
    return .allASIDs
  }
}

/// Admit one SVM TLB flush against machine-wide processor evidence. Nil means
/// the machine has no uniform SVM interface or failed the §5.1 support
/// closure; there is no per-CPU selective-flush answer to expose in either
/// case. The returned operation can still be the architectural all-ASIDs
/// baseline or fallback because absence of flush-by-ASID evidence is exact
/// machine evidence rather than a malformed machine.
@_semantics("tarwin.context.any")
public func x64SVMTLBFlush(
  _ request: X64SVMTLBFlushRequest,
  machine: X64ProcessorSetFeatures
) -> X64SVMTLBFlush? {
  guard let capabilities = machine.machineWideSVMTLBFlushCapabilities else { return nil }
  return x64SVMTLBFlush(request, capabilities: capabilities)
}

/// Join two valid pending TLB_CONTROL operations into the narrowest operation
/// that retires both obligations. The numeric encodings are not an ordering:
/// all-ASIDs is broader than current-ASID even though its encoding is lower,
/// and current-ASID includes that ASID's non-global entries even though its
/// encoding is lower than the non-global form. `.none` is the identity. This
/// arithmetic is only for operations already validated as architectural
/// encodings; malformed imported control bytes must have been rejected before
/// reaching it.
@_semantics("tarwin.context.any")
public func x64SVMTLBControlJoin(
  _ first: X64SVMTLBControlOperation,
  _ second: X64SVMTLBControlOperation
) -> X64SVMTLBControlOperation {
  if first == .none { return second }
  if second == .none { return first }
  if first == .allASIDs || second == .allASIDs { return .allASIDs }
  if first == .currentASID || second == .currentASID { return .currentASID }
  return .currentASIDNonGlobal
}

/// The control byte produced by joining two pending operations. This helper
/// keeps the composition's merge point byte-exact: a VMRUN consumes one
/// TLB_CONTROL value, so separate edit and identifier-reuse obligations may
/// never overwrite or drop one another.
@_semantics("tarwin.context.any")
public func x64SVMTLBControlJoin(
  _ first: UInt8,
  _ second: UInt8
) -> UInt8? {
  guard let firstOperation = x64SVMTLBControlOperation(first),
    let secondOperation = x64SVMTLBControlOperation(second)
  else { return nil }
  return x64SVMTLBControlJoin(firstOperation, secondOperation).rawValue
}
