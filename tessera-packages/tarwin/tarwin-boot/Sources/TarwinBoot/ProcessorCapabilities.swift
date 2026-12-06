/// Per-processor capability evidence whose machine-wide answer is the
/// intersection of every processor's report. Tarwin §5.1 counts an optional
/// feature only when every core has it and IM-044 has the boot processor take
/// the narrowest address widths, so the combining operation is the same for
/// every architecture: feature evidence keeps only what both reports carry
/// and width evidence narrows to the narrower. Architecture evidence types
/// implement this once; the boot composition never decodes architecture
/// registers itself.
public protocol MachineCapabilityEvidence {
  /// The capabilities present in both reports. Must be associative and
  /// commutative: reports arrive as processors run, in no architecturally
  /// meaningful order, and the machine-wide answer must not depend on it.
  func intersected(with other: Self) -> Self
}

/// Fixed capability feature words: 256 architecture-defined bit positions in
/// caller-owned storage. Bit numbering is architecture evidence, not a wire
/// encoding; this type carries no opinion about what any position means.
public struct MachineFeatureWords: Equatable, Sendable {
  /// The four 64-bit feature words, least-significant bit of `words.0`
  /// being bit position zero. Mutated only through `insert`.
  public private(set) var words: (UInt64, UInt64, UInt64, UInt64)

  /// Bitwise equality over all 256 positions.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.words.0 == rhs.words.0 && lhs.words.1 == rhs.words.1
      && lhs.words.2 == rhs.words.2 && lhs.words.3 == rhs.words.3
  }

  /// Feature words with every position clear unless the caller supplies
  /// pre-decoded words; architecture evidence normally starts empty and
  /// inserts each bit it decodes.
  public init(words: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)) {
    self.words = words
  }

  /// Total representable bit positions: four words of 64 bits.
  public static let bitCount = 256

  /// Insert one architecture-defined bit position. Positions at or above
  /// `bitCount` are not representable evidence and are refused.
  @discardableResult
  public mutating func insert(bit: Int) -> Bool {
    guard bit >= 0, bit < Self.bitCount else { return false }
    let word = bit / 64
    let mask = UInt64(1) << UInt64(bit % 64)
    switch word {
    case 0: words.0 |= mask
    case 1: words.1 |= mask
    case 2: words.2 |= mask
    default: words.3 |= mask
    }
    return true
  }

  /// Whether one architecture-defined bit position is set. Positions at
  /// or above `bitCount` are not representable evidence and answer false.
  public func contains(bit: Int) -> Bool {
    guard bit >= 0, bit < Self.bitCount else { return false }
    let mask = UInt64(1) << UInt64(bit % 64)
    switch bit / 64 {
    case 0: return words.0 & mask != 0
    case 1: return words.1 & mask != 0
    case 2: return words.2 & mask != 0
    default: return words.3 & mask != 0
    }
  }

  /// The bit positions both reports carry.
  public func intersected(with other: Self) -> Self {
    Self(words: (
      words.0 & other.words.0, words.1 & other.words.1,
      words.2 & other.words.2, words.3 & other.words.3))
  }
}

/// Capability evidence for architectures whose optional features are plain
/// bit positions beside physical and virtual address widths. The machine-wide
/// intersection keeps only the bits every processor carries and narrows each
/// width to the narrowest report, because a wider machine-wide width would
/// name addresses at least one processor cannot represent.
public struct BitsetCapabilityEvidence: MachineCapabilityEvidence, Equatable, Sendable {
  /// Optional architecture features this processor decoded, as bit
  /// positions in architecture-defined numbering.
  public var features: MachineFeatureWords
  /// Physical address width in bits this processor implements.
  public let physicalAddressBits: UInt8
  /// Virtual address width in bits this processor implements.
  public let virtualAddressBits: UInt8

  /// One processor's decoded report. Meaningful only as evidence about
  /// the processor that decoded it; the machine-wide answer is the
  /// reduction's intersection, never one report alone.
  public init(
    features: MachineFeatureWords, physicalAddressBits: UInt8, virtualAddressBits: UInt8
  ) {
    self.features = features
    self.physicalAddressBits = physicalAddressBits
    self.virtualAddressBits = virtualAddressBits
  }

  /// The narrower of two reports: bitwise feature intersection and the
  /// minimum of each address width, per IM-044.
  public func intersected(with other: Self) -> Self {
    Self(
      features: features.intersected(with: other.features),
      physicalAddressBits: min(physicalAddressBits, other.physicalAddressBits),
      virtualAddressBits: min(virtualAddressBits, other.virtualAddressBits))
  }
}

/// The exact reason a machine capability reduction cannot be admitted.
/// Scratch memory is validated before any report is accepted; the reduction
/// never allocates and never copies the scratch the caller pinned.
public enum ProcessorCapabilityAdmissionFailure: Error, Equatable {
  case emptyPopulation
  case populationExceedsTarwinLimit
  case stateScratchTooSmall(required: Int, provided: Int)
  case invalidStateMemory
}

/// The exact refusal of one capability report or of the machine-wide answer.
/// The inventory index is checked before its state so a report outside the
/// firmware inventory can never be mistaken for a repeated one, and scratch
/// bytes outside the written encoding are corruption evidence rather than a
/// second transition.
public enum ProcessorCapabilityReductionFailure: Error, Equatable {
  case unknownInventoryIndex(Int)
  case evidenceAlreadyPublished(inventoryIndex: Int)
  case evidenceCorrupted(inventoryIndex: Int)
  case incompleteEvidence(firstMissingInventoryIndex: Int, remaining: Int)
}

/// Identity of the mutable state memory and population backing one capability
/// reduction inside a boot composition. As with processor startup state,
/// callers may copy a reduction value and share the proof, but constructing
/// a replacement over the same or different memory never manufactures it.
struct ProcessorCapabilityCompositionMemoryIdentity: Equatable {
  var stateMemory: Range<UInt>?
  var population: Int
}

/// Machine-wide capability reduction with one-shot completion evidence.
///
/// Each processor decodes and publishes its own optional-feature and
/// address-width evidence before coming online; this object accepts exactly
/// one report per firmware-inventory entry, in any order, and refuses the
/// machine-wide answer until every entry has reported. The intersection is
/// folded as reports arrive, which is exact because the combining operation
/// is associative and commutative and the answer is never readable before
/// completion. `states` is private caller-owned storage, one byte per
/// inventory entry, pinned for the reduction's lifetime.
public struct ProcessorCapabilityReduction<Evidence: MachineCapabilityEvidence> {
  private let states: UnsafeMutableBufferPointer<UInt8>
  /// Number of firmware-inventory entries the reduction covers; exactly
  /// one report is accepted per entry.
  public let population: Int
  /// Number of entries whose evidence has been published so far.
  public private(set) var reportedCount = 0
  private var accumulated: Evidence?
  /// Proof that the reduction was admitted through the boot composition
  /// after the composition proved its mutable state memory disjoint from
  /// the immutable boot artifacts admission's zeroing could otherwise
  /// destroy. Only composition admission writes this proof.
  var compositionAdmissionIdentity: ProcessorCapabilityCompositionMemoryIdentity?

  /// Whether every inventory entry has reported. Only then may
  /// `machineEvidence` answer.
  public var complete: Bool { reportedCount == population }

  /// The virtual-memory extent of the mutable per-entry state scratch, or
  /// nothing when its pointer arithmetic is not representable. Admission
  /// already proves representability, so an admitted reduction always
  /// answers; the optional form keeps the evidence total rather than
  /// trapping. These addresses are used only for overlap refusal; they
  /// never confer ownership.
  public var stateMemory: Range<UInt>? {
    guard let base = states.baseAddress else { return nil }
    let start = UInt(bitPattern: base)
    guard UInt(states.count) <= UInt.max - start else { return nil }
    return start..<(start + UInt(states.count))
  }

  private init(population: Int, states: UnsafeMutableBufferPointer<UInt8>) {
    for i in 0..<population { states[i] = 0 }
    self.population = population
    self.states = states
  }

  /// Admit a reduction for one firmware-inventory population with exact
  /// failure evidence. The population is the count of the inventory the
  /// kernel already admitted; it is not re-decoded here because the inventory
  /// proof owns that validation. Direct admission initializes caller state
  /// without the composition's immutable boot-artifact overlap proof;
  /// reductions used for machine-security activation must therefore come from
  /// `EarlyBootComposition.admitCapabilityReduction`.
  public static func admit(
    population: Int, states: UnsafeMutableBufferPointer<UInt8>
  ) -> Result<Self, ProcessorCapabilityAdmissionFailure> {
    guard population > 0 else { return .failure(.emptyPopulation) }
    guard population <= FirmwareProcessor.maximumCount else {
      return .failure(.populationExceedsTarwinLimit)
    }
    guard states.count >= population else {
      return .failure(
        .stateScratchTooSmall(required: population, provided: states.count))
    }
    guard let base = states.baseAddress else { return .failure(.invalidStateMemory) }
    let start = UInt(bitPattern: base)
    guard UInt(population) <= UInt.max - start else { return .failure(.invalidStateMemory) }
    return .success(Self(population: population, states: states))
  }

  /// Publish one processor's decoded capability evidence. The report is
  /// evidence that the processor at `inventoryIndex` decoded these exact
  /// capabilities before coming online; a second report for the same entry
  /// is never a correction, because the first report's processor is already
  /// running with what it decoded.
  public mutating func publish(
    inventoryIndex: Int, evidence: Evidence
  ) -> Result<Void, ProcessorCapabilityReductionFailure> {
    guard inventoryIndex >= 0, inventoryIndex < population else {
      return .failure(.unknownInventoryIndex(inventoryIndex))
    }
    switch states[inventoryIndex] {
    case 0: break
    case 1: return .failure(.evidenceAlreadyPublished(inventoryIndex: inventoryIndex))
    default: return .failure(.evidenceCorrupted(inventoryIndex: inventoryIndex))
    }
    states[inventoryIndex] = 1
    reportedCount += 1
    if let current = accumulated {
      accumulated = current.intersected(with: evidence)
    } else {
      accumulated = evidence
    }
    return .success(())
  }

  /// The machine-wide capability answer: the intersection of every
  /// processor's evidence, available only once every inventory entry has
  /// reported. The answer is immutable once complete, so reading it again is
  /// the same evidence rather than a second transition.
  public func machineEvidence() -> Result<Evidence, ProcessorCapabilityReductionFailure> {
    var firstMissing: Int?
    var missing = 0
    for i in 0..<population {
      switch states[i] {
      case 0:
        missing += 1
        if firstMissing == nil { firstMissing = i }
      case 1: break
      default: return .failure(.evidenceCorrupted(inventoryIndex: i))
      }
    }
    if let firstMissing {
      return .failure(
        .incompleteEvidence(firstMissingInventoryIndex: firstMissing, remaining: missing))
    }
    guard let accumulated else {
      return .failure(.incompleteEvidence(firstMissingInventoryIndex: 0, remaining: population))
    }
    return .success(accumulated)
  }
}
