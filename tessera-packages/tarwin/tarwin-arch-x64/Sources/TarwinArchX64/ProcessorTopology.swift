/// x64 logical-processor topology evidence (Tarwin §§5.1, 6.7 and 25.8).
///
/// CPUID leaves 0xB, 0x1F and AMD's 0x8000_0026 are not merely another
/// processor identity: their bit widths are the architectural relation
/// between x2APIC identifiers. The scheduler needs that relation to know
/// whether two logical processors share a core, and the speculation machinery
/// needs the same fact before it may treat an idle sibling as a predictor
/// boundary. This file decodes the supported row form exactly and leaves
/// processor enumeration, duplicate-ID refusal, hot plug and placement policy
/// to machine composition.
///
/// The decoder is deliberately evidence-preserving. Absence of a core level is
/// distinguishable from proof that two processors are in different cores, an
/// incomplete row sequence is malformed rather than a uniprocessor guess, and
/// unsupported AMD heterogeneous-core encodings fail closed rather than being
/// partially decoded. No topology is inferred from the initial APIC
/// identifier of CPUID leaf 1: the legacy leaf does not carry the
/// architectural bit widths needed here.

/// Which topology enumeration leaf produced the evidence. Leaf 0x1F is the
/// architectural replacement for leaf 0xB on Intel, while AMD's extended
/// topology leaf is preferred on AMD CPUs that enumerate it.
public enum X64TopologyCPUIDLeaf: UInt32, Equatable, Sendable {
  case legacy = 0x0b
  case extended = 0x1f
  case amdExtended = 0x8000_0026

  /// Select the leaf a CPU offers. `amdCompatibleVendor` is AuthenticAMD or
  /// a vendor architecturally compatible with that leaf, not a guess that any
  /// x64 CPU implements it. A selected newer leaf is decoded even if an older
  /// leaf also answers: the two are not independent evidence and a mismatch
  /// must not be hidden by fallback.
  @_semantics("tarwin.context.any")
  public static func select(
    maximumBasicLeaf: UInt32, maximumExtendedLeaf: UInt32 = 0, amdCompatibleVendor: Bool = false
  ) -> X64TopologyCPUIDLeaf? {
    if amdCompatibleVendor, maximumExtendedLeaf >= X64TopologyCPUIDLeaf.amdExtended.rawValue {
      return .amdExtended
    }
    if maximumBasicLeaf >= X64TopologyCPUIDLeaf.extended.rawValue { return .extended }
    if maximumBasicLeaf >= X64TopologyCPUIDLeaf.legacy.rawValue { return .legacy }
    return nil
  }

  /// Translate a raw row type into the unified domain hierarchy. AMD's type
  /// 3 is its CCD/complex row and type 4 its socket row; they occupy the
  /// unified tile and die positions respectively. The raw CPUID row remains
  /// available to the decoder input; this translation is only the canonical
  /// hierarchy used for comparisons.
  @_semantics("tarwin.context.any")
  func domainKind(rowType: UInt8) -> X64TopologyLevelKind? {
    switch self {
    case .amdExtended:
      switch rowType {
      case 1: return .smt
      case 2: return .core
      case 3: return .tile
      case 4: return .die
      default: return nil
      }
    case .legacy:
      return rowType == 1 || rowType == 2
        ? X64TopologyLevelKind(rawValue: rowType) : nil
    case .extended:
      return X64TopologyLevelKind(rawValue: rowType)
    }
  }
}

/// The domain type of one topology row. The numeric values are architectural,
/// not a hierarchy ordering rule by themselves; row order and cumulative bit
/// widths carry the nesting relation.
public enum X64TopologyLevelKind: UInt8, Equatable, Sendable {
  case smt = 1
  case core = 2
  case module = 3
  case tile = 4
  case die = 5
  case dieGroup = 6

  @_semantics("tarwin.context.any")
  var storageIndex: Int { Int(rawValue - 1) }

  @_semantics("tarwin.context.any")
  var presentBit: UInt8 { UInt8(1) << (rawValue - 1) }
}

/// One raw CPUID.0B or CPUID.1F subleaf row. The initializer is total so a
/// malformed row can be represented as evidence and rejected by the complete
/// sequence decoder rather than being folded away at the first field access.
public struct X64TopologyCPUIDRow: Equatable, Sendable {
  public let eax: UInt32
  public let ebx: UInt32
  public let ecx: UInt32
  public let edx: UInt32

  @_semantics("tarwin.context.any")
  public init(eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32) {
    self.eax = eax
    self.ebx = ebx
    self.ecx = ecx
    self.edx = edx
  }

  /// A zero row used only as fixed-storage padding before real CPUID rows
  /// are copied in. It is not valid topology evidence by itself.
  @_semantics("tarwin.context.any")
  public static var zero: Self { Self(eax: 0, ebx: 0, ecx: 0, edx: 0) }

  /// Bits 4...0 of EAX: the cumulative bit width of this level's identifier.
  @_semantics("tarwin.context.any")
  public var widthShift: UInt8 { UInt8(eax & 0x1f) }

  /// Bits 15...0 of EBX: logical processors visible at this level.
  @_semantics("tarwin.context.any")
  public var logicalProcessors: UInt16 { UInt16(ebx & 0xffff) }

  /// Bits 7...0 of ECX: the architectural level number, which must equal the
  /// subleaf index that produced the row.
  @_semantics("tarwin.context.any")
  public var levelNumber: UInt8 { UInt8(ecx & 0xff) }

  /// Bits 15...8 of ECX: the architectural domain type.
  @_semantics("tarwin.context.any")
  public var levelType: UInt8 { UInt8((ecx >> 8) & 0xff) }

  /// Whether every bit outside the homogeneous topology-row fields is zero.
  /// Nonzero bits are malformed on the Intel leaves; on AMD's extended leaf
  /// they may instead be architecturally defined heterogeneous-core metadata,
  /// which this decoder deliberately treats as unsupported rather than
  /// silently discarding.
  @_semantics("tarwin.context.any")
  public var reservedFieldsAreZero: Bool {
    eax & ~UInt32(0x1f) == 0 && ebx & ~UInt32(0xffff) == 0 && ecx & ~UInt32(0xffff) == 0
  }

  /// CPUID terminates the row sequence when either the logical-processor
  /// count or the level type is zero. The complete decoder additionally
  /// requires the terminator to be the final copied row.
  @_semantics("tarwin.context.any")
  public var terminatesSequence: Bool { logicalProcessors == 0 || levelType == 0 }
}

/// The architecture-independent summary of one level after row-order decoding.
/// `boundaryShift` is the cumulative width of the next inner level; comparing
/// two x2APIC identifiers after that shift answers whether they share this
/// domain. `widthShift` is the cumulative width of this level itself.
public struct X64TopologyLevelSummary: Equatable, Sendable {
  public let kind: X64TopologyLevelKind
  public let logicalProcessors: UInt16
  public let widthShift: UInt8
  public let boundaryShift: UInt8

  @_semantics("tarwin.context.any")
  public init(
    kind: X64TopologyLevelKind, logicalProcessors: UInt16,
    widthShift: UInt8, boundaryShift: UInt8
  ) {
    self.kind = kind
    self.logicalProcessors = logicalProcessors
    self.widthShift = widthShift
    self.boundaryShift = boundaryShift
  }
}

/// The shape of one CPU's topology without its x2APIC identifier. Processor
/// shapes must compare exactly before a scheduler may use one machine-wide
/// sibling rule; identifiers are deliberately outside this value because they
/// differ on every CPU even in a homogeneous machine.
public struct X64TopologyShape: Equatable, Sendable {
  private let presentKinds: UInt8
  private let boundaryShifts: InlineArray<6, UInt8>
  private let widthShifts: InlineArray<6, UInt8>
  private let counts: InlineArray<6, UInt16>

  @_semantics("tarwin.context.any")
  init(
    presentKinds: UInt8,
    boundaryShifts: InlineArray<6, UInt8>,
    widthShifts: InlineArray<6, UInt8>,
    counts: InlineArray<6, UInt16>
  ) {
    self.presentKinds = presentKinds
    self.boundaryShifts = boundaryShifts
    self.widthShifts = widthShifts
    self.counts = counts
  }

  @_semantics("tarwin.context.any")
  public static func == (first: Self, second: Self) -> Bool {
    guard first.presentKinds == second.presentKinds else { return false }
    for index in 0..<6 {
      guard first.boundaryShifts[index] == second.boundaryShifts[index],
        first.widthShifts[index] == second.widthShifts[index],
        first.counts[index] == second.counts[index]
      else { return false }
    }
    return true
  }

  /// Whether a domain of `kind` was enumerated. Absence is evidence only
  /// about that domain; it is not proof that the machine lacks the physical
  /// structure the domain names.
  @_semantics("tarwin.context.any")
  public func contains(_ kind: X64TopologyLevelKind) -> Bool {
    presentKinds & kind.presentBit != 0
  }

  /// The decoded level of `kind`, or nil when the CPUID sequence did not
  /// enumerate it. Counts are copied exactly; the decoder does not infer the
  /// fan-out of a domain by dividing larger-domain counts.
  @_semantics("tarwin.context.any")
  public func level(_ kind: X64TopologyLevelKind) -> X64TopologyLevelSummary? {
    guard contains(kind) else { return nil }
    let index = kind.storageIndex
    return X64TopologyLevelSummary(
      kind: kind, logicalProcessors: counts[index],
      widthShift: widthShifts[index], boundaryShift: boundaryShifts[index])
  }

  /// The cumulative width of the outermost enumerated domain. Shifting an
  /// x2APIC identifier by this value yields its package-domain identifier:
  /// the package itself is the architectural outer boundary and therefore is
  /// not another numbered row in the leaf.
  @_semantics("tarwin.context.any")
  public var outermostWidthShift: UInt8 {
    var result: UInt8 = 0
    for index in 0..<6 {
      let bit = UInt8(1) << UInt8(index)
      if presentKinds & bit != 0, widthShifts[index] > result {
        result = widthShifts[index]
      }
    }
    return result
  }
}

/// One logical processor's decoded x2APIC topology. Instances for different
/// CPUs normally have equal shapes and different identifiers.
public struct X64ProcessorTopology: Equatable, Sendable {
  /// The fixed row storage has space for every currently architected level
  /// plus the mandatory terminator. A sequence that has not terminated by
  /// then is incomplete evidence, not a seven-level machine guess.
  public static let rowCapacity = 7

  public let leaf: X64TopologyCPUIDLeaf
  public let x2APICID: UInt32
  public let shape: X64TopologyShape

  /// Decode a complete subleaf sequence, including its terminating row.
  ///
  /// Validation is architectural rather than policy-based: reserved fields
  /// are zero, every level number is its subleaf index, every valid count is
  /// nonzero and representable in that level's bit width, widths strictly
  /// increase, no domain type repeats, one x2APIC identifier is used by the
  /// whole sequence, and the terminator is final. Leaf 0xB admits only SMT
  /// and core rows; Intel's wider types require leaf 0x1F, while AMD's
  /// extended leaf has its own four-type row space canonicalized by the leaf.
  /// AMD heterogeneous-core encodings use architecturally defined upper EBX
  /// and EAX bits rather than this leaf's homogeneous reserved-zero form;
  /// they are unsupported evidence here and fail closed rather than being
  /// partially decoded as topology widths.
  @_semantics("tarwin.context.any")
  public init?(
    leaf: X64TopologyCPUIDLeaf,
    rows: InlineArray<7, X64TopologyCPUIDRow>, rowCount: Int
  ) {
    guard rowCount >= 2, rowCount <= Self.rowCapacity else { return nil }

    var presentKinds: UInt8 = 0
    var boundaryShifts = InlineArray<6, UInt8>(repeating: 0)
    var widthShifts = InlineArray<6, UInt8>(repeating: 0)
    var counts = InlineArray<6, UInt16>(repeating: 0)
    var previousWidth: UInt8 = 0
    var validLevels = 0
    var identifier: UInt32 = 0
    var decodedShape: X64TopologyShape?
    var decodedIdentifier: UInt32 = 0

    for subleaf in 0..<rowCount {
      let row = rows[subleaf]
      guard row.reservedFieldsAreZero, row.levelNumber == UInt8(subleaf) else { return nil }

      if row.terminatesSequence {
        guard subleaf == rowCount - 1, validLevels != 0,
          row.edx == identifier
        else { return nil }
        decodedShape = X64TopologyShape(
          presentKinds: presentKinds, boundaryShifts: boundaryShifts,
          widthShifts: widthShifts, counts: counts)
        decodedIdentifier = identifier
        break
      }

      guard row.levelType != 0, let kind = leaf.domainKind(rowType: row.levelType)
      else { return nil }
      guard presentKinds & kind.presentBit == 0 else { return nil }

      let width = row.widthShift
      guard width < 32, validLevels == 0 || width > previousWidth else { return nil }
      // The count is architectural evidence about how many logical processors
      // are visible at this level. A count wider than the identifier space is
      // contradictory even if the hardware could physically contain it.
      guard row.logicalProcessors != 0,
        UInt32(row.logicalProcessors) <= UInt32(1) << UInt32(width)
      else { return nil }

      if validLevels == 0 {
        identifier = row.edx
      } else {
        guard row.edx == identifier else { return nil }
      }

      let index = kind.storageIndex
      boundaryShifts[index] = validLevels == 0 ? 0 : previousWidth
      widthShifts[index] = width
      counts[index] = row.logicalProcessors
      presentKinds |= kind.presentBit
      previousWidth = width
      validLevels += 1
    }

    guard let shape = decodedShape else { return nil }
    self.leaf = leaf
    x2APICID = decodedIdentifier
    self.shape = shape
  }

  /// Whether this processor and `other` share the domain `kind`. Nil means
  /// the CPUID evidence does not enumerate that domain. In particular, nil is
  /// never interchangeable with false when a security decision depends on
  /// whether two logical processors are same-core siblings.
  @_semantics("tarwin.context.any")
  public func shares(
    _ kind: X64TopologyLevelKind, with other: X64ProcessorTopology
  ) -> Bool? {
    guard shape == other.shape, let level = shape.level(kind) else { return nil }
    let shift = UInt32(level.boundaryShift)
    return x2APICID >> shift == other.x2APICID >> shift
  }

  /// Whether this processor and `other` are logical processors of one core.
  /// Nil means no core level was enumerated; composition must then retain a
  /// conservative sibling decision rather than treating the pair as separate.
  @_semantics("tarwin.context.any")
  public func sharesCore(with other: X64ProcessorTopology) -> Bool? {
    shares(.core, with: other)
  }

  /// Whether this processor and `other` share the package implied by the
  /// outermost enumerated width. The package is not a CPUID row, so there is
  /// no optional `X64TopologyLevelKind` for it; nil here means only that the
  /// two CPUs do not have one common shape.
  @_semantics("tarwin.context.any")
  public func sharesPackage(with other: X64ProcessorTopology) -> Bool? {
    guard shape == other.shape else { return nil }
    let shift = UInt32(shape.outermostWidthShift)
    return x2APICID >> shift == other.x2APICID >> shift
  }

  /// Whether the enumerated core domain cannot hold more than one logical
  /// processor. This is positive narrow evidence: it does not make a missing
  /// core level proof of single-thread cores.
  @_semantics("tarwin.context.any")
  public var enumeratesSingleThreadCores: Bool {
    guard shape.level(.core) != nil else { return false }
    if let smt = shape.level(.smt) { return smt.logicalProcessors == 1 }
    return true
  }
}

/// The machine-wide insertion state of topology evidence. The accumulator is
/// intentionally small: duplicate x2APIC identifiers, offline/online lifetime
/// and heterogeneous-placement policy belong to processor composition, while
/// this object proves only that every inserted CPU has one exact shape.
public struct X64ProcessorTopologyMachine: Sendable {
  private var commonShape: X64TopologyShape?

  @_semantics("tarwin.context.any")
  public init() {}

  /// Insert one CPU's topology. False means its shape differs from a shape
  /// already admitted. The first shape is copied; no scan of processor history
  /// or allocation is involved, so insertion cost does not grow with CPU count.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ topology: X64ProcessorTopology) -> Bool {
    if let commonShape {
      return commonShape == topology.shape
    }
    commonShape = topology.shape
    return true
  }

  /// The common shape after at least one insertion.
  @_semantics("tarwin.context.any")
  public var shape: X64TopologyShape? { commonShape }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read one CPUID row for topology discovery. This helper performs no
  /// feature interpretation; the complete sequence decoder owns validation.
  // Invariant: the four-word InlineArray is local for the whole closure;
  // `x64ReadCPUID` writes exactly those aligned words and no pointer escapes.
  @_semantics("tarwin.context.any")
  private func x64TopologyCPUID(leaf: UInt32, subleaf: UInt32) -> X64TopologyCPUIDRow? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: leaf, subleaf: subleaf, into: words) else { return nil }
      return unsafe X64TopologyCPUIDRow(eax: words[0], ebx: words[1], ecx: words[2], edx: words[3])
    }
  }

  /// Read the executing CPU's architectural topology rows and decode them.
  ///
  /// AMD-compatible vendors select leaf 0x8000_0026 when enumerated; otherwise the
  /// architectural order is leaf 0x1F before leaf 0xB. A leaf present but
  /// malformed returns nil; the reader does not fall back to the superseded
  /// leaf because that would silently combine two contradictory descriptions
  /// of one processor. The helper performs no IPI, serialization or
  /// machine-wide intersection: callers run it on the CPU itself during
  /// processor admission and fold the result through
  /// `X64ProcessorTopologyMachine`.
  @_semantics("tarwin.context.any")
  public func x64ReadProcessorTopology() -> X64ProcessorTopology? {
    guard let leaf0 = x64TopologyCPUID(leaf: 0, subleaf: 0) else { return nil }
    let vendor = (leaf0.ebx, leaf0.edx, leaf0.ecx)
    let amdCompatibleVendor = vendor == (0x6874_7541, 0x6974_6e65, 0x444d_4163)
      || vendor == (0x6f67_7948, 0x6e65_476e, 0x656e_6975)
    let maximumExtendedLeaf = amdCompatibleVendor
      ? x64TopologyCPUID(leaf: 0x8000_0000, subleaf: 0)?.eax ?? 0 : 0
    guard let leaf = X64TopologyCPUIDLeaf.select(
      maximumBasicLeaf: leaf0.eax, maximumExtendedLeaf: maximumExtendedLeaf,
      amdCompatibleVendor: amdCompatibleVendor)
    else { return nil }

    var rows = InlineArray<7, X64TopologyCPUIDRow>(repeating: X64TopologyCPUIDRow.zero)
    var rowCount = 0
    var terminated = false
    while rowCount < X64ProcessorTopology.rowCapacity {
      guard let decoded = x64TopologyCPUID(leaf: leaf.rawValue, subleaf: UInt32(rowCount))
      else { return nil }
      rows[rowCount] = decoded
      rowCount += 1
      if decoded.terminatesSequence {
        terminated = true
        break
      }
    }
    guard terminated else { return nil }
    return X64ProcessorTopology(leaf: leaf, rows: rows, rowCount: rowCount)
  }
#endif
