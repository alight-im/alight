/// x64 memory-type range registers (MTRRs), the physical-memory half of
/// Tarwin's effective cache-policy evidence (Tarwin §13.3). PAT publication
/// proves what a page-table leaf asks for; MTRR evidence proves what firmware
/// says the underlying physical range is. Neither half may replace the other.
///
/// These types decode and compose architectural evidence only. Tarwin does not
/// reprogram MTRRs here: changing them requires cache, TLB and multiprocessor
/// serialization owned by boot/platform composition, and firmware is expected
/// to have published one consistent map before kernel memory types are used.
/// Undefined overlap cases are failure evidence rather than a guessed type.

/// MTRR model-specific registers. Presence is CPUID bit 12 plus the exact
/// capability/default images decoded below; the numeric address alone is not
/// evidence that the register may be read.
public enum X64MTRRMSR {
  public static let capabilities: UInt32 = 0xfe
  public static let defaultType: UInt32 = 0x2ff
  public static let fixed64K00000: UInt32 = 0x250
  public static let fixed16K80000: UInt32 = 0x258
  public static let fixed16KA0000: UInt32 = 0x259
  public static let fixed4KC0000: UInt32 = 0x268

  /// The first variable-range base MSR. Pair `index` uses this plus
  /// `2 * index`, and its mask register is one higher.
  public static let variableBase0: UInt32 = 0x200

  @_semantics("tarwin.context.any")
  public static func variableBase(_ index: UInt8) -> UInt32? {
    guard index < 32 else { return nil }
    return variableBase0 + UInt32(index) * 2
  }

  @_semantics("tarwin.context.any")
  public static func variableMask(_ index: UInt8) -> UInt32? {
    guard let base = variableBase(index) else { return nil }
    return base + 1
  }

  /// The fixed-range MSR for architectural fixed-register image `index`
  /// (0...10), in the order defined by the fixed-range address map.
  @_semantics("tarwin.context.any")
  public static func fixed(_ index: UInt8) -> UInt32? {
    switch index {
    case 0: return fixed64K00000
    case 1: return fixed16K80000
    case 2: return fixed16KA0000
    case 3...10: return fixed4KC0000 + UInt32(index - 3)
    default: return nil
    }
  }
}

/// CPU-local register access for MTRR evidence. The architecture surface
/// only reads these registers: reprogramming them is a coordinated boot or
/// hot-plug transition, never an incidental consequence of decoding evidence.
public protocol X64MTRRRegisters {
  @_semantics("tarwin.context.any")
  mutating func readMSR(_ number: UInt32) -> UInt64
}

/// Whether an encoding is a memory type architecturally representable in an
/// MTRR. UC- is PAT-only and values two, three and above six are reserved.
@_semantics("tarwin.context.any")
private func x64MTRREncodingValid(_ encoding: UInt64) -> Bool {
  encoding == 0 || encoding == 1 || encoding == 4 || encoding == 5 || encoding == 6
}

/// IA32_MTRRCAP as machine evidence. SMRR/PRMRR/SEAMRR bits are preserved as
/// facts but deliberately not used: they are security or management ranges
/// outside Tarwin's ordinary memory-type map.
public struct X64MTRRCapabilities: Equatable, Sendable {
  /// Tarwin's fixed evidence storage bound. No lookup scans an unbounded
  /// architectural count; a machine reporting more pairs is unsupported
  /// evidence rather than silently truncated evidence.
  public static let maximumRepresentedVariableRanges = 32

  public let rawValue: UInt64
  public let variableRangeCount: UInt8
  public let fixedRangesSupported: Bool
  public let writeCombiningSupported: Bool
  public let systemManagementRanges: Bool
  public let processorReservedMemoryRanges: Bool
  public let seamRanges: Bool

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    // Bit 9, bits 14...13 and bits 63...16 are undefined architecture space.
    guard rawValue & ~UInt64(0x9dff) == 0 else { return nil }
    let count = UInt8(rawValue & 0xff)
    guard count <= Self.maximumRepresentedVariableRanges else { return nil }
    self.rawValue = rawValue
    variableRangeCount = count
    fixedRangesSupported = rawValue & (UInt64(1) << 8) != 0
    writeCombiningSupported = rawValue & (UInt64(1) << 10) != 0
    systemManagementRanges = rawValue & (UInt64(1) << 11) != 0
    processorReservedMemoryRanges = rawValue & (UInt64(1) << 12) != 0
    seamRanges = rawValue & (UInt64(1) << 15) != 0
  }
}

/// IA32_MTRR_DEF_TYPE. Bits 8...9 and 12...63 are reserved and must be zero
/// in trusted firmware evidence. The default type is meaningful only while
/// MTRRs are enabled, but its encoding is validated either way.
public struct X64MTRRDefaultType: Equatable, Sendable {
  public let rawValue: UInt64
  public let type: X64MemoryType
  public let fixedRangesEnabled: Bool
  public let enabled: Bool

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~UInt64(0xcff) == 0,
      x64MTRREncodingValid(rawValue & 0xff),
      let type = X64MemoryType(rawValue: UInt8(rawValue & 0xff)),
      type != .uncacheableMinus
    else { return nil }
    self.rawValue = rawValue
    self.type = type
    fixedRangesEnabled = rawValue & (UInt64(1) << 10) != 0
    enabled = rawValue & (UInt64(1) << 11) != 0
  }
}

/// The eleven fixed-range MTRR images, in architectural order. Image zero is
/// FIX64K_00000, images one and two are the two FIX16K registers and images
/// three through ten are the eight FIX4K registers. Every byte must encode a
/// legal MTRR memory type even when fixed ranges are currently disabled:
/// malformed firmware bytes are not evidence Tarwin may later enable.
public struct X64MTRRFixedRanges: Equatable, Sendable {
  public static let registerCount = 11
  public let images: InlineArray<11, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (first: Self, second: Self) -> Bool {
    for index in 0..<registerCount where first.images[index] != second.images[index] {
      return false
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public init?(images: InlineArray<11, UInt64>) {
    for register in 0..<Self.registerCount {
      for byte in 0..<8 {
        let encoding = (images[register] >> (UInt64(byte) * 8)) & 0xff
        guard x64MTRREncodingValid(encoding) else { return nil }
      }
    }
    self.images = images
  }

  /// The fixed memory type of an address below 1 MiB. Nil means the address
  /// is outside the fixed-range domain; it is not absence of architectural
  /// coverage.
  @_semantics("tarwin.context.any")
  public func type(at physical: UInt64) -> X64MemoryType? {
    guard physical < 0x10_0000 else { return nil }
    let register: Int
    let byte: Int
    if physical < 0x8_0000 {
      register = 0
      byte = Int(physical >> 16)
    } else if physical < 0xa_0000 {
      register = 1
      byte = Int((physical - 0x8_0000) >> 14)
    } else if physical < 0xc_0000 {
      register = 2
      byte = Int((physical - 0xa_0000) >> 14)
    } else {
      let offset = physical - 0xc_0000
      register = 3 + Int(offset >> 15)
      byte = Int((offset & 0x7fff) >> 12)
    }
    let encoding = UInt8((images[register] >> (UInt64(byte) * 8)) & 0xff)
    return X64MemoryType(rawValue: encoding)
  }
}

/// One validated variable-range base/mask pair. `rawBase` and `rawMask` are
/// retained because multiprocessor MTRR consistency is exact MSR equality,
/// not merely equality after disabled or ignored fields are discarded.
public struct X64MTRRVariableRange: Equatable, Sendable {
  public let rawBase: UInt64
  public let rawMask: UInt64
  public let baseAddress: UInt64
  public let mask: UInt64
  public let type: X64MemoryType
  public let valid: Bool

  @_semantics("tarwin.context.any")
  private static func addressMask(physicalBits: UInt8) -> UInt64? {
    guard (32...52).contains(physicalBits) else { return nil }
    return ((UInt64(1) << physicalBits) - 1) & ~UInt64(0xfff)
  }

  /// Decode one architectural pair. Reserved bits are zero in trusted
  /// evidence even when the pair is invalid: firmware is required by the
  /// architecture to initialize undefined reset state before the operating
  /// system consumes the map.
  @_semantics("tarwin.context.any")
  public init?(base rawBase: UInt64, mask rawMask: UInt64, physicalBits: UInt8) {
    guard let addressMask = Self.addressMask(physicalBits: physicalBits),
      x64MTRREncodingValid(rawBase & 0xff),
      let type = X64MemoryType(rawValue: UInt8(rawBase & 0xff)),
      type != .uncacheableMinus,
      rawBase & 0xf00 == 0,
      rawMask & UInt64(0x7ff) == 0,
      (rawBase & ~UInt64(0xfff)) & ~addressMask == 0,
      (rawMask & ~UInt64(0xfff)) & ~addressMask == 0
    else { return nil }
    self.rawBase = rawBase
    self.rawMask = rawMask
    baseAddress = rawBase & addressMask
    mask = rawMask & addressMask
    self.type = type
    valid = rawMask & (UInt64(1) << 11) != 0
  }

  /// Encode the canonical continuous power-of-two range form. Architectural
  /// masks may describe discontinuous sets, but Tarwin never manufactures
  /// those: composition that needs one range uses exact power-of-two
  /// alignment and refuses anything else before touching the machine model.
  @_semantics("tarwin.context.any")
  public init?(
    baseAddress: UInt64, size: UInt64, type: X64MemoryType, physicalBits: UInt8
  ) {
    guard let addressMask = Self.addressMask(physicalBits: physicalBits),
      type != .uncacheableMinus,
      size >= 4096, size & (size - 1) == 0,
      baseAddress & (size - 1) == 0,
      baseAddress & ~addressMask == 0,
      size - 1 <= addressMask - baseAddress
    else { return nil }
    let mask = (~(size - 1)) & addressMask
    self.init(
      base: baseAddress | UInt64(type.rawValue),
      mask: mask | (UInt64(1) << 11),
      physicalBits: physicalBits)
  }

  /// The architectural mask relation. This is deliberately the exact bitwise
  /// relation rather than a contiguous-range simplification, so even firmware's
  /// legal-but-discouraged discontinuous masks are interpreted without inventing
  /// behavior.
  @_semantics("tarwin.context.any")
  public func matches(_ physical: UInt64) -> Bool {
    valid && physical & mask == baseAddress & mask
  }
}

/// Read the two MTRR control registers on the calling CPU. `admitted` must be
/// positive CPU evidence for the MTRR mechanism; false is a pre-access refusal
/// and neither MSR is touched. The capability image is read before the default
/// image, both are strictly decoded and malformed machine evidence produces no
/// partial control pair.
@_semantics("tarwin.context.any")
public func x64ReadMTRRControl<R: X64MTRRRegisters>(
  admitted: Bool,
  registers: inout R
) -> (capabilities: X64MTRRCapabilities, defaultType: X64MTRRDefaultType)? {
  guard admitted else { return nil }
  guard let capabilities = X64MTRRCapabilities(
    rawValue: registers.readMSR(X64MTRRMSR.capabilities))
  else { return nil }
  guard let defaultType = X64MTRRDefaultType(
    rawValue: registers.readMSR(X64MTRRMSR.defaultType))
  else { return nil }
  return (capabilities, defaultType)
}

/// Read the eleven fixed-range images in architectural order. Nil means the
/// capability image does not enumerate fixed ranges or one image contains a
/// reserved memory-type encoding. The operation is read-only; failure has no
/// machine or caller-storage mutation to roll back.
@_semantics("tarwin.context.any")
public func x64ReadMTRRFixedRanges<R: X64MTRRRegisters>(
  capabilities: X64MTRRCapabilities,
  registers: inout R
) -> X64MTRRFixedRanges? {
  guard capabilities.fixedRangesSupported else { return nil }
  var images = InlineArray<11, UInt64>(repeating: 0)
  for index in 0..<X64MTRRFixedRanges.registerCount {
    guard let msr = X64MTRRMSR.fixed(UInt8(index)) else { return nil }
    images[index] = registers.readMSR(msr)
  }
  return X64MTRRFixedRanges(images: images)
}

/// Read exactly the IA32_MTRRCAP.VCNT variable base/mask pairs into caller
/// storage. `output.count` must equal the capability count exactly, so the
/// caller cannot accidentally present surplus or missing pairs to the resolver.
/// The complete register sequence is validated before the first output write:
/// malformed geometry or register contents leaves every output byte unchanged.
/// The physical-width input is validated before the first MSR access.
// Invariant: The count guard proves every index written below is below
// `output.count`. Writes happen only after the same indexes were decoded in
// the validation pass, so each write is one whole initialized range value.
@_semantics("tarwin.context.any")
public func x64ReadMTRRVariableRanges<R: X64MTRRRegisters>(
  capabilities: X64MTRRCapabilities,
  physicalBits: UInt8,
  output: UnsafeMutableBufferPointer<X64MTRRVariableRange>,
  registers: inout R
) -> Bool {
  let count = Int(capabilities.variableRangeCount)
  guard (32...52).contains(physicalBits), output.count == count else { return false }

  var bases = InlineArray<32, UInt64>(repeating: 0)
  var masks = InlineArray<32, UInt64>(repeating: 0)
  for index in 0..<count {
    guard let baseMSR = X64MTRRMSR.variableBase(UInt8(index)),
      let maskMSR = X64MTRRMSR.variableMask(UInt8(index))
    else { return false }
    bases[index] = registers.readMSR(baseMSR)
    masks[index] = registers.readMSR(maskMSR)
  }
  for index in 0..<count {
    guard X64MTRRVariableRange(
      base: bases[index], mask: masks[index], physicalBits: physicalBits) != nil
    else { return false }
  }
  for index in 0..<count {
    guard let range = X64MTRRVariableRange(
      base: bases[index], mask: masks[index], physicalBits: physicalBits)
    else { return false }
    unsafe output[index] = range
  }
  return true
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The executing CPU's MTRR read boundary. It carries no policy or state;
  /// boot composition invokes it inside the serialized processor-admission
  /// window and repeats the read on every logical processor whose exact map
  /// must be compared.
  public struct X64LocalMTRRRegisters: X64MTRRRegisters {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public mutating func readMSR(_ number: UInt32) -> UInt64 {
      x64MSR(number)
    }
  }
#endif

/// The result of answering one physical address through the MTRR map.
public enum X64MTRRMemoryTypeResult: Equatable, Sendable {
  /// Exact architectural memory type evidence.
  case memoryType(X64MemoryType)
  /// Input geometry, missing register pairs or malformed evidence prevents an
  /// answer. Composition must fail closed.
  case malformed
  /// Two or more valid variable ranges overlap in a combination the
  /// architecture leaves undefined. Tarwin never guesses this type.
  case undefinedOverlap
}

/// Resolve the MTRR type of one system-physical address. Fixed ranges win in
/// the first MiB when implemented and enabled. Otherwise every valid variable
/// pair is tested with the architectural bitwise mask relation; identical
/// overlaps are exact, UC dominates, WT+WB resolves to WT and every other
/// overlap is architectural undefined behavior. The caller supplies exactly
/// the decoded pairs it read; a count different from IA32_MTRRCAP.VCNT is
/// missing or surplus evidence, never something to scan partially. When fixed
/// ranges are implemented and enabled, their images are mandatory for an
/// address inside the first MiB; an answer above that domain does not inspect
/// the absent low-memory evidence.
@_semantics("tarwin.context.any")
public func x64MTRRMemoryType(
  at physical: UInt64,
  capabilities: X64MTRRCapabilities,
  defaultType: X64MTRRDefaultType,
  fixedRanges: X64MTRRFixedRanges?,
  variableRanges: UnsafeBufferPointer<X64MTRRVariableRange>,
  physicalBits: UInt8
) -> X64MTRRMemoryTypeResult {
  guard (32...52).contains(physicalBits), physical >> physicalBits == 0,
    variableRanges.count == Int(capabilities.variableRangeCount)
  else { return .malformed }
  guard defaultType.enabled else { return .memoryType(.uncacheable) }

  if capabilities.fixedRangesSupported, defaultType.fixedRangesEnabled {
    if physical < 0x10_0000, fixedRanges == nil { return .malformed }
    if let fixedRanges, let fixedType = fixedRanges.type(at: physical) {
      return .memoryType(fixedType)
    }
  }

  var matched: X64MemoryType?
  for index in 0..<variableRanges.count {
    let range = unsafe variableRanges[index]
    guard range.matches(physical) else { continue }
    if let existing = matched {
      if existing == range.type {
        matched = existing
      } else if existing == .uncacheable || range.type == .uncacheable {
        matched = .uncacheable
      } else if (existing == .writeThrough && range.type == .writeBack)
        || (existing == .writeBack && range.type == .writeThrough)
      {
        matched = .writeThrough
      } else {
        return .undefinedOverlap
      }
    } else {
      matched = range.type
    }
  }
  return .memoryType(matched ?? defaultType.type)
}

/// Combine the MTRR type of the physical granule with the PAT type selected
/// by the page-table leaf, using the architectural effective-memory-type
/// table for Pentium III and later x64 processors. Nil is fail-closed
/// evidence: MTRR UC- is not an architecturally encodable MTRR memory type,
/// so no validated MTRR map can produce it here. Tarwin's ordinary RAM,
/// device MMIO, write-combining and write-protected uses are entirely inside
/// the defined rows.
@_semantics("tarwin.context.any")
public func x64EffectiveMemoryType(
  mtrr: X64MemoryType, pat: X64MemoryType
) -> X64MemoryType? {
  switch mtrr {
  case .uncacheable:
    return pat == .writeCombining ? .writeCombining : .uncacheable
  case .writeCombining:
    switch pat {
    case .uncacheable: return .uncacheable
    case .uncacheableMinus, .writeCombining, .writeBack: return .writeCombining
    case .writeThrough, .writeProtect: return .uncacheable
    }
  case .writeThrough:
    switch pat {
    case .uncacheable, .uncacheableMinus: return .uncacheable
    case .writeCombining: return .writeCombining
    case .writeThrough, .writeBack: return .writeThrough
    case .writeProtect: return .writeProtect
    }
  case .writeBack:
    switch pat {
    case .uncacheable, .uncacheableMinus: return .uncacheable
    case .writeCombining: return .writeCombining
    case .writeThrough: return .writeThrough
    case .writeBack: return .writeBack
    case .writeProtect: return .writeProtect
    }
  case .writeProtect:
    switch pat {
    case .uncacheable: return .uncacheable
    case .uncacheableMinus, .writeCombining: return .writeCombining
    case .writeThrough: return .writeThrough
    case .writeBack, .writeProtect: return .writeProtect
    }
  case .uncacheableMinus:
    return nil
  }
}

/// Whether every 4 KiB granule of a physical extent has the same MTRR memory
/// type. x64 requires this proof for a large page because one large-page TLB
/// entry cannot carry different MTRR behavior per 4 KiB granule. The scan is
/// exact and is proportional to the extent being validated; it is a boot or
/// hot-plug admission operation, not a per-access lookup. An unaligned,
/// overflowing or empty extent is malformed evidence.
@_semantics("tarwin.context.any")
public func x64MTRRUniformMemoryType(
  physical: UInt64,
  size: UInt64,
  capabilities: X64MTRRCapabilities,
  defaultType: X64MTRRDefaultType,
  fixedRanges: X64MTRRFixedRanges?,
  variableRanges: UnsafeBufferPointer<X64MTRRVariableRange>,
  physicalBits: UInt8
) -> X64MemoryType? {
  guard size != 0, physical & 4095 == 0, size & 4095 == 0,
    physical <= UInt64.max - size
  else { return nil }
  var first: X64MemoryType?
  var offset: UInt64 = 0
  while offset < size {
    let result = unsafe x64MTRRMemoryType(
      at: physical + offset,
      capabilities: capabilities,
      defaultType: defaultType,
      fixedRanges: fixedRanges,
      variableRanges: variableRanges,
      physicalBits: physicalBits)
    guard case .memoryType(let type) = result else { return nil }
    if let first, first != type { return nil }
    if first == nil { first = type }
    offset += 4096
  }
  return first
}

/// Exact cross-processor consistency evidence. The architecture requires
/// every logical processor to use the same MTRR memory map; equal decoded
/// values are not enough when undefined fields differ, so raw fixed images,
/// raw base/mask pairs and both control registers are compared byte for byte.
@_semantics("tarwin.context.any")
public func x64MTRRMemoryMapsConsistent(
  capabilities: X64MTRRCapabilities,
  firstDefaultType: X64MTRRDefaultType,
  secondDefaultType: X64MTRRDefaultType,
  firstFixedRanges: X64MTRRFixedRanges?,
  secondFixedRanges: X64MTRRFixedRanges?,
  firstVariableRanges: UnsafeBufferPointer<X64MTRRVariableRange>,
  secondVariableRanges: UnsafeBufferPointer<X64MTRRVariableRange>
) -> Bool {
  guard firstDefaultType.rawValue == secondDefaultType.rawValue,
    firstVariableRanges.count == Int(capabilities.variableRangeCount),
    secondVariableRanges.count == Int(capabilities.variableRangeCount)
  else { return false }
  switch (firstFixedRanges, secondFixedRanges) {
  case (.none, .none):
    break
  case (.some(let first), .some(let second)):
    for index in 0..<X64MTRRFixedRanges.registerCount {
      guard first.images[index] == second.images[index] else { return false }
    }
  default:
    return false
  }
  for index in 0..<firstVariableRanges.count {
    let first = unsafe firstVariableRanges[index]
    let second = unsafe secondVariableRanges[index]
    guard first.rawBase == second.rawBase, first.rawMask == second.rawMask
    else { return false }
  }
  return true
}
