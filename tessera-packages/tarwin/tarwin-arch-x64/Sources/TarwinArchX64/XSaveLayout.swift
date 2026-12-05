/// CPUID leaf-D evidence for one extended XSAVE user component. Subleafs
/// zero and one have different architectural shapes, supervisor-component
/// rows do not carry a valid user-format offset in EBX, and reserved row
/// bits are malformed machine evidence rather than layout policy.
public struct X64XSaveComponentCPUIDRow: Equatable, Sendable {
  /// The XSAVE component number whose CPUID.D subleaf produced the row.
  public let component: UInt8
  /// CPUID.D.component:EAX, the component's exact byte size.
  public let size: UInt64
  /// CPUID.D.component:EBX, its standard-format byte offset.
  public let offset: UInt64
  /// CPUID.D.component:ECX[1], whether compacted storage aligns the
  /// component to 64 bytes. Standard-format layout uses the explicit offset;
  /// this flag is preserved as machine evidence rather than substituted for it.
  public let compacted64ByteAligned: Bool

  @_semantics("tarwin.context.any")
  public init?(component: UInt8, eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) {
    guard component >= 2, edx == 0, ecx & ~UInt32(3) == 0,
      ecx & 1 == 0, eax != 0, ebx != 0
    else { return nil }
    self.component = component
    size = UInt64(eax)
    offset = UInt64(ebx)
    compacted64ByteAligned = ecx & 2 != 0
  }
}

/// The three CPUID rows that describe AVX-512/AVX10 ZMM and opmask state.
/// Keeping the rows together prevents a composition from combining sizes or
/// offsets read for mismatched components.
public struct X64AVX512ComponentCPUIDRows: Equatable, Sendable {
  public let opmask: X64XSaveComponentCPUIDRow
  public let zmmHi256: X64XSaveComponentCPUIDRow
  public let hi16ZMM: X64XSaveComponentCPUIDRow

  @_semantics("tarwin.context.any")
  public init?(
    opmask: X64XSaveComponentCPUIDRow,
    zmmHi256: X64XSaveComponentCPUIDRow,
    hi16ZMM: X64XSaveComponentCPUIDRow
  ) {
    guard opmask.component == X64XSaveComponent.opmask,
      zmmHi256.component == X64XSaveComponent.zmmHi256,
      hi16ZMM.component == X64XSaveComponent.hi16ZMM
    else { return nil }
    self.opmask = opmask
    self.zmmHi256 = zmmHi256
    self.hi16ZMM = hi16ZMM
  }

  /// Decode the architectural rows through the existing exact layout
  /// validator, including its size, alignment and overlap closure.
  @_semantics("tarwin.context.any")
  public var layout: X64AVX512StorageLayout? {
    X64AVX512StorageLayout(
      opmaskSize: opmask.size, opmaskOffset: opmask.offset,
      zmmHi256Size: zmmHi256.size, zmmHi256Offset: zmmHi256.offset,
      hi16ZMMSize: hi16ZMM.size, hi16ZMMOffset: hi16ZMM.offset)
  }
}

/// The eager extended-state image a machine must use for every thread.
/// APX general registers and wide vector state are one machine-wide choice:
/// when both are exposed the APX layout carries the vector layout with it,
/// so a caller cannot switch one subset with the wide image and another with
/// the narrow one.
public enum X64EagerExtendedStateLayout: Equatable, Sendable {
  case avx512(X64AVX512StorageLayout)
  case apx(X64APXStorageLayout)

  /// The exact XSAVE request-valid mask for the eager context switch.
  @_semantics("tarwin.context.any")
  public var mask: UInt64 {
    switch self {
    case .avx512:
      return x64XSaveEagerAVX512Mask
    case .apx(let layout):
      return layout.mask
    }
  }

  @_semantics("tarwin.context.any")
  public var storageBytes: UInt64 {
    switch self {
    case .avx512(let layout):
      return layout.storageBytes
    case .apx(let layout):
      return layout.storageBytes
    }
  }

  /// Validate one pinned standard-format XSAVE image for this layout.
  @_semantics("tarwin.context.any")
  public func validStorage(address: UInt64, count: Int) -> Bool {
    switch self {
    case .avx512(let layout):
      return layout.validStorage(address: address, count: count)
    case .apx(let layout):
      return layout.validStorage(address: address, count: count)
    }
  }

  /// The APX layout when the machine exposes APX, including its optional
  /// AVX-512 components.
  @_semantics("tarwin.context.any")
  public var apx: X64APXStorageLayout? {
    guard case .apx(let layout) = self else { return nil }
    return layout
  }

  /// The wide-vector layout carried by either eager extended form.
  @_semantics("tarwin.context.any")
  public var avx512: X64AVX512StorageLayout? {
    switch self {
    case .avx512(let layout):
      return layout
    case .apx(let layout):
      return layout.avx512
    }
  }
}

/// The outcome of joining optional-feature evidence with its leaf-D layout
/// rows. `ordinary` and `malformedEvidence` must stay distinct: a machine
/// with no eager extended unit correctly uses the baseline machine context,
/// while contradictory rows for an admitted unit are a processor-admission
/// failure and never a silent baseline fallback.
public enum X64EagerExtendedStateLayoutDecision: Equatable, Sendable {
  case ordinary
  case eager(X64EagerExtendedStateLayout)
  case malformedEvidence

  @_semantics("tarwin.context.any")
  public var layout: X64EagerExtendedStateLayout? {
    guard case .eager(let layout) = self else { return nil }
    return layout
  }

  @_semantics("tarwin.context.any")
  public var isMalformedEvidence: Bool {
    guard case .malformedEvidence = self else { return false }
    return true
  }
}

/// Compose machine-wide instruction/state evidence with the exact CPUID
/// component rows into the one eager storage layout a composition may use.
/// Rows are required exactly for the usable units: supplying rows for a unit
/// the evidence does not admit, or omitting rows for one it does, is
/// malformed evidence rather than a narrower layout guess. AMX and PKRU are
/// deliberately outside this eager image: AMX is XFD-lazy state and PKRU is
/// carried by the machine context's own architectural word.
@_semantics("tarwin.context.any")
public func x64EagerExtendedStateLayout(
  evidence: X64OptionalMachineFeatureEvidence,
  avx512Rows: X64AVX512ComponentCPUIDRows? = nil,
  apxRow: X64XSaveComponentCPUIDRow? = nil
) -> X64EagerExtendedStateLayoutDecision {
  let needsAVX512 = evidence.usableEagerZMMState
  let needsAPX = evidence.apx.usableEagerState
  guard (avx512Rows != nil) == needsAVX512, (apxRow != nil) == needsAPX else {
    return .malformedEvidence
  }

  var avx512: X64AVX512StorageLayout?
  if needsAVX512 {
    guard let rows = avx512Rows, let layout = rows.layout else { return .malformedEvidence }
    avx512 = layout
  }
  if needsAPX {
    guard let row = apxRow, row.component == X64APXState.component,
      let layout = X64APXStorageLayout(
        apxSize: row.size, apxOffset: row.offset, avx512: avx512)
    else { return .malformedEvidence }
    return .eager(.apx(layout))
  }
  if let avx512 { return .eager(.avx512(avx512)) }
  return .ordinary
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read one CPUID.D component row on the executing CPU. The caller has
  /// already serialized processor admission, so the independent architectural
  /// leaf reads cannot observe a feature transition.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; `x64ReadCPUID` writes exactly those four aligned words and no
  // pointer escapes the closure.
  @_semantics("tarwin.context.any")
  private func x64ReadXSaveComponentCPUIDRow(
    _ component: UInt8
  ) -> X64XSaveComponentCPUIDRow? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0xd, subleaf: UInt32(component), into: words)
      else { return nil }
      return unsafe X64XSaveComponentCPUIDRow(
        component: component, eax: words[0], ebx: words[1], ecx: words[2], edx: words[3])
    }
  }

  /// Read the executing CPU's exact standard-format eager extended-state
  /// layout for evidence already read and intersected by processor admission.
  /// This helper performs no feature inference and no XCR0 write. The
  /// composition publishes XCR0 only for the `.eager` decision, because
  /// threads cannot be switched correctly in an image whose component offsets
  /// are unknown or malformed.
  @_semantics("tarwin.context.any")
  public func x64ReadEagerExtendedStateLayout(
    evidence: X64OptionalMachineFeatureEvidence
  ) -> X64EagerExtendedStateLayoutDecision {
    var avx512Rows: X64AVX512ComponentCPUIDRows?
    if evidence.usableEagerZMMState {
      guard
        let opmask = x64ReadXSaveComponentCPUIDRow(X64XSaveComponent.opmask),
        let zmmHi256 = x64ReadXSaveComponentCPUIDRow(X64XSaveComponent.zmmHi256),
        let hi16ZMM = x64ReadXSaveComponentCPUIDRow(X64XSaveComponent.hi16ZMM),
        let rows = X64AVX512ComponentCPUIDRows(
          opmask: opmask, zmmHi256: zmmHi256, hi16ZMM: hi16ZMM)
      else { return .malformedEvidence }
      avx512Rows = rows
    }

    var apxRow: X64XSaveComponentCPUIDRow?
    if evidence.apx.usableEagerState {
      guard let row = x64ReadXSaveComponentCPUIDRow(X64APXState.component)
      else { return .malformedEvidence }
      apxRow = row
    }
    return x64EagerExtendedStateLayout(
      evidence: evidence, avx512Rows: avx512Rows, apxRow: apxRow)
  }
#endif
