// The train-versioned CPU mitigation table of section 25.8: the kernel keeps
// a table of CPU models and their required speculative-execution mitigations,
// versioned with the train, and applies the mitigations each CPU needs. A CPU
// the table does not know is unsupported — never a weaker fallback.

/// The architectural identity of one CPU model, exactly as the architecture
/// packages read it from the CPU.
public enum CpuModelIdentifier: Equatable {
  /// x64: vendor (GenuineIntel/AuthenticAMD discriminator), family, model,
  /// stepping from CPUID leaf 1.
  case x64(vendor: UInt32, family: UInt32, model: UInt32, stepping: UInt32)
  /// aarch64: MIDR implementer, part number, variant and revision.
  case aarch64(implementer: UInt8, part: UInt16, variant: UInt8, revision: UInt8)
  /// rv64: mvendorid, marchid and mimpid.
  case rv64(vendor: UInt64, architecture: UInt64, implementation: UInt64)
}

/// One table row: the model pattern and what it needs. A range row matches a
/// span of model numbers within one family so a train can cover a whole
/// product line in one entry; stepping and revision are matched exactly when
/// the row pins them, or treated as wildcards when it does not.
public struct CpuMitigationRow {
  public let architecture: CpuArchitecture
  /// x64 match fields; `nil` model upper bound means the row matches exactly
  /// `x64ModelLow`. A nil stepping matches every stepping.
  public let x64Vendor: UInt32?
  public let x64Family: UInt32?
  public let x64ModelLow: UInt32?
  public let x64ModelHigh: UInt32?
  public let x64Stepping: UInt32?
  /// aarch64 match fields; a nil variant or revision matches every value.
  public let armImplementer: UInt8?
  public let armPart: UInt16?
  public let armVariant: UInt8?
  public let armRevision: UInt8?
  /// rv64 match fields.
  public let rvVendor: UInt64?
  public let rvArchitecture: UInt64?
  public let rvImplementation: UInt64?

  public let required: SpeculativeMitigations
  public let vulnerableToSiblingLeak: Bool

  public init(
    architecture: CpuArchitecture,
    x64Vendor: UInt32? = nil, x64Family: UInt32? = nil,
    x64ModelLow: UInt32? = nil, x64ModelHigh: UInt32? = nil, x64Stepping: UInt32? = nil,
    armImplementer: UInt8? = nil, armPart: UInt16? = nil,
    armVariant: UInt8? = nil, armRevision: UInt8? = nil,
    rvVendor: UInt64? = nil, rvArchitecture: UInt64? = nil, rvImplementation: UInt64? = nil,
    required: SpeculativeMitigations, vulnerableToSiblingLeak: Bool
  ) {
    self.architecture = architecture
    self.x64Vendor = x64Vendor
    self.x64Family = x64Family
    self.x64ModelLow = x64ModelLow
    self.x64ModelHigh = x64ModelHigh
    self.x64Stepping = x64Stepping
    self.armImplementer = armImplementer
    self.armPart = armPart
    self.armVariant = armVariant
    self.armRevision = armRevision
    self.rvVendor = rvVendor
    self.rvArchitecture = rvArchitecture
    self.rvImplementation = rvImplementation
    self.required = required
    self.vulnerableToSiblingLeak = vulnerableToSiblingLeak
  }

  public func matches(_ id: CpuModelIdentifier) -> Bool {
    switch id {
    case let .x64(vendor, family, model, stepping):
      guard architecture == .x64, let v = x64Vendor, v == vendor,
        let f = x64Family, f == family, let low = x64ModelLow
      else { return false }
      let high = x64ModelHigh ?? low
      guard model >= low, model <= high else { return false }
      if let pin = x64Stepping, pin != stepping { return false }
      return true
    case let .aarch64(implementer, part, variant, revision):
      guard architecture == .aarch64, let i = armImplementer, i == implementer,
        let p = armPart, p == part
      else { return false }
      if let pin = armVariant, pin != variant { return false }
      if let pin = armRevision, pin != revision { return false }
      return true
    case let .rv64(vendor, arch, implementation):
      guard architecture == .rv64, let v = rvVendor, v == vendor,
        let a = rvArchitecture, a == arch, let imp = rvImplementation, imp == implementation
      else { return false }
      return true
    }
  }
}

/// The table one train ships. Rows are consulted in order; the first match
/// wins, so a specific stepping row placed before a product-line row can
/// tighten a single revision without duplicating the line.
///
/// The storage is fixed-inline rather than a Swift array. CPU admission happens
/// before the kernel allocator exists, and section 8.2 forbids implicit kernel
/// allocation even for a table whose contents are static after compilation.
/// Sixty-four rows bound one train's table; exceeding that bound is a kernel
/// composition error, never a reason to drop the unmatched tail and silently
/// weaken admission.
public struct CpuMitigationTable {
  public static let rowCapacity = 64

  public let train: UInt32
  private var storage: InlineArray<64, CpuMitigationRow>
  public private(set) var rowCount: Int

  public init(train: UInt32) {
    self.train = train
    storage = InlineArray(
      repeating: CpuMitigationRow(
        architecture: .x64, required: SpeculativeMitigations(rawValue: 0),
        vulnerableToSiblingLeak: false))
    rowCount = 0
  }

  /// Append one row in precedence order. False means the train composition is
  /// over capacity; the caller must not use a partial table.
  public mutating func append(_ row: CpuMitigationRow) -> Bool {
    guard rowCount < Self.rowCapacity else { return false }
    storage[rowCount] = row
    rowCount += 1
    return true
  }

  /// Read one row by precedence index.
  public func row(at index: Int) -> CpuMitigationRow? {
    guard index >= 0, index < rowCount else { return nil }
    return storage[index]
  }

  /// The security model of one CPU, or nil when the table does not know the
  /// CPU. The kernel refuses to boot user code on a CPU this returns nil
  /// for: section 25.8 admits no weaker fallback, and running with no
  /// mitigation decision is weaker than every row.
  public func model(for id: CpuModelIdentifier) -> CpuSecurityModel? {
    var index = 0
    while index < rowCount {
      let row = storage[index]
      if row.matches(id) {
        return CpuSecurityModel(
          architecture: row.architecture, required: row.required,
          vulnerableToSiblingLeak: row.vulnerableToSiblingLeak)
      }
      index += 1
    }
    return nil
  }

  /// The model for a CPU, bound to the train actually running. A table from
  /// a different train is never consulted: mitigations version with the
  /// train, and a stale or future table is not evidence about this kernel's
  /// requirements.
  public func model(for id: CpuModelIdentifier, runningTrain: UInt32) -> CpuSecurityModel? {
    guard runningTrain == train else { return nil }
    return model(for: id)
  }
}

/// The seed rows of train 26.11.1. Where public vendor documentation does not
/// pin a model's exact needs, the row carries the full user-to-kernel set —
/// safest first — because omitting a needed mitigation is a security hole
/// while an unneeded one is only measurable, never invisible, overhead.
public func seedMitigationTable(train: UInt32) -> CpuMitigationTable {
  let fullUserBoundary = SpeculativeMitigations(
    rawValue: SpeculativeMitigations.branchHistoryClearOnEntry.rawValue
      | SpeculativeMitigations.enhancedBranchIsolation.rawValue
      | SpeculativeMitigations.returnStackFill.rawValue
      | SpeculativeMitigations.processPredictorBarrier.rawValue
      | SpeculativeMitigations.userIndexMasking.rawValue)
  let fullGuest = SpeculativeMitigations(
    rawValue: SpeculativeMitigations.guestEntryFlush.rawValue
      | SpeculativeMitigations.guestExitFlush.rawValue)
  let fullBoundary = fullUserBoundary.union(fullGuest)
  var table = CpuMitigationTable(train: train)
  func appendSeed(_ row: CpuMitigationRow) {
    // Seed composition is fixed source, not runtime input. A capacity failure
    // is a kernel build defect and must trap in development rather than drop
    // a row and admit a CPU whose mitigation rule disappeared.
    precondition(table.append(row), "CPU mitigation seed exceeds fixed table capacity")
  }
  // x64: pre-2018 Intel family 6 cores carry every documented cross-boundary
  // leak class; sibling leaks apply on hyper-threaded parts. Model numbers
  // below 0x8E cover the lines public advisories name most often; each row
  // is tightened by later trains as vendor data lands.
  appendSeed(
    CpuMitigationRow(
      architecture: .x64,
      x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0, x64ModelHigh: 0x8D,
      required: fullBoundary, vulnerableToSiblingLeak: true))
  // Later Intel cores keep the boundary set; the silicon fixes of recent
  // years are model-specific and rows land only with documentation.
  appendSeed(
    CpuMitigationRow(
      architecture: .x64,
      x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0x8E, x64ModelHigh: 0xFF,
      required: fullBoundary, vulnerableToSiblingLeak: true))
  appendSeed(
    CpuMitigationRow(
      architecture: .x64,
      x64Vendor: x64VendorAMD, x64Family: 0x17, x64ModelLow: 0, x64ModelHigh: 0xFF,
      required: fullBoundary, vulnerableToSiblingLeak: true))
  appendSeed(
    CpuMitigationRow(
      architecture: .x64,
      x64Vendor: x64VendorAMD, x64Family: 0x19, x64ModelLow: 0, x64ModelHigh: 0xFF,
      required: fullBoundary, vulnerableToSiblingLeak: true))
  // aarch64: implementer 0x41 is Arm. Cortex-A76-class parts (part 0xD0B)
  // and later are vulnerable to cross-sibling predictor leaks on
  // simultaneous-multithreading implementations only where the implementer
  // documents them; big cores are single-threaded, so the row is clear.
  appendSeed(
    CpuMitigationRow(
      architecture: .aarch64,
      armImplementer: 0x41, armPart: 0xD0B,
      required: fullBoundary, vulnerableToSiblingLeak: false))
  // rv64 rows land per implementation; the seed covers no commercial part,
  // so an unlisted rv64 CPU is unsupported until its row arrives.
  return table
}

/// CPUID vendor discriminators, the first leaf-0 register (EBX) only as a
/// namespace split; the full vendor string is architecture-package business.
public let x64VendorIntel: UInt32 = 0x756E_6547  // "Genu" of GenuineIntel
public let x64VendorAMD: UInt32 = 0x6874_7541  // "Auth" of AuthenticAMD
