// The train-versioned CPU mitigation table of section 25.8: the kernel keeps
// a table of CPU models and their required speculative-execution mitigations,
// versioned with the train, and applies the mitigations each CPU needs. A CPU
// the table does not know is unsupported — never a weaker fallback.

/// The architectural identity of one CPU model, exactly as the architecture
/// packages read it from the CPU.
public enum CpuModelIdentifier: Equatable, Sendable {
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
  /// rv64 match fields; a nil architecture or implementation matches every
  /// value, so one row can cover a vendor's line or, for vendor zero, the
  /// non-commercial implementations the privileged architecture assigns no
  /// identity to.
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
      guard architecture == .rv64, let v = rvVendor, v == vendor else { return false }
      if let pin = rvArchitecture, pin != arch { return false }
      if let pin = rvImplementation, pin != implementation { return false }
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

/// The seed rows of train 26.11.1. A row says which mitigation classes a
/// model requires; how a class is carried out on that model (a hardware
/// control, an entry sequence, a firmware call, or nothing because the CPU
/// enumerates immunity) is resolved per CPU by the architecture package from
/// the CPU's own registers. Every row therefore carries the full boundary
/// set: omitting a class is a security hole, while a class the hardware
/// already satisfies costs nothing. The table lists every model the
/// architecture packages' own model tables can mitigate, so a CPU those
/// packages accept is never refused here for want of a row.
///
/// `vulnerableToSiblingLeak` is set for every model that runs more than one
/// hardware thread per core, and for rows that cover models whose threading
/// is not known. Core scheduling constrains nothing on a core with one
/// thread, so the conservative value is free there.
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
  func appendSeed(_ row: CpuMitigationRow, into table: inout CpuMitigationTable) {
    // Seed composition is fixed source, not runtime input. A capacity failure
    // is a kernel build defect and must trap in development rather than drop
    // a row and admit a CPU whose mitigation rule disappeared.
    precondition(table.append(row), "CPU mitigation seed exceeds fixed table capacity")
  }
  func x64(_ vendor: UInt32, family: UInt32, into table: inout CpuMitigationTable) {
    appendSeed(
      CpuMitigationRow(
        architecture: .x64,
        x64Vendor: vendor, x64Family: family, x64ModelLow: 0, x64ModelHigh: 0xFF,
        required: fullBoundary, vulnerableToSiblingLeak: true),
      into: &table)
  }
  func arm(
    _ implementer: UInt8, _ part: UInt16, into table: inout CpuMitigationTable,
    threaded: Bool = false
  ) {
    appendSeed(
      CpuMitigationRow(
        architecture: .aarch64,
        armImplementer: implementer, armPart: part,
        required: fullBoundary, vulnerableToSiblingLeak: threaded),
      into: &table)
  }

  // x64. Intel family 6 is every Core, Xeon and Atom line since 2006; the
  // per-model differences (which branch-history sequence, whether IBRS is
  // always on) are enumerated by the CPU and resolved by the architecture
  // package. Most of the family is hyper-threaded.
  x64(x64VendorIntel, family: 6, into: &table)
  // AMD Zen through Zen 2 (0x17), Zen 3 and Zen 4 (0x19), Zen 5 (0x1A); all
  // have two threads per core.
  x64(x64VendorAMD, family: 0x17, into: &table)
  x64(x64VendorAMD, family: 0x19, into: &table)
  x64(x64VendorAMD, family: 0x1A, into: &table)

  // aarch64, implementer 0x41 (Arm). The three Arm-designed cores with two
  // threads per core come first.
  arm(0x41, 0xD06, into: &table, threaded: true)  // Cortex-A65
  arm(0x41, 0xD43, into: &table, threaded: true)  // Cortex-A65AE
  arm(0x41, 0xD4A, into: &table, threaded: true)  // Neoverse E1
  // Single-threaded Arm-designed cores.
  arm(0x41, 0xD05, into: &table)  // Cortex-A55
  arm(0x41, 0xD07, into: &table)  // Cortex-A57
  arm(0x41, 0xD08, into: &table)  // Cortex-A72
  arm(0x41, 0xD0A, into: &table)  // Cortex-A75
  arm(0x41, 0xD0B, into: &table)  // Cortex-A76
  arm(0x41, 0xD0E, into: &table)  // Cortex-A76AE
  arm(0x41, 0xD0D, into: &table)  // Cortex-A77
  arm(0x41, 0xD41, into: &table)  // Cortex-A78
  arm(0x41, 0xD42, into: &table)  // Cortex-A78AE
  arm(0x41, 0xD4B, into: &table)  // Cortex-A78C
  arm(0x41, 0xD46, into: &table)  // Cortex-A510
  arm(0x41, 0xD80, into: &table)  // Cortex-A520
  arm(0x41, 0xD47, into: &table)  // Cortex-A710
  arm(0x41, 0xD4D, into: &table)  // Cortex-A715
  arm(0x41, 0xD81, into: &table)  // Cortex-A720
  arm(0x41, 0xD87, into: &table)  // Cortex-A725
  arm(0x41, 0xD44, into: &table)  // Cortex-X1
  arm(0x41, 0xD4C, into: &table)  // Cortex-X1C
  arm(0x41, 0xD48, into: &table)  // Cortex-X2
  arm(0x41, 0xD4E, into: &table)  // Cortex-X3
  arm(0x41, 0xD82, into: &table)  // Cortex-X4
  arm(0x41, 0xD85, into: &table)  // Cortex-X925
  arm(0x41, 0xD0C, into: &table)  // Neoverse N1
  arm(0x41, 0xD49, into: &table)  // Neoverse N2
  arm(0x41, 0xD8E, into: &table)  // Neoverse N3
  arm(0x41, 0xD40, into: &table)  // Neoverse V1
  arm(0x41, 0xD4F, into: &table)  // Neoverse V2
  arm(0x41, 0xD84, into: &table)  // Neoverse V3
  arm(0x41, 0xD83, into: &table)  // Neoverse V3AE
  // Implementer 0x51 (Qualcomm).
  arm(0x51, 0x804, into: &table)  // Kryo 4xx Gold
  arm(0x51, 0x805, into: &table)  // Kryo 4xx Silver
  arm(0x51, 0x001, into: &table)  // Oryon
  // Implementer 0xC0 (Ampere).
  arm(0xC0, 0xAC3, into: &table)  // Ampere-1
  arm(0xC0, 0xAC4, into: &table)  // Ampere-1A
  // Implementer 0x00 is reserved for software models. Part 0x051 is the
  // QEMU `max` CPU, which the emulator suites boot. It does not speculate,
  // but the kernel under test runs the same paths as on hardware, so the row
  // asks for everything, core scheduling included.
  arm(0x00, 0x051, into: &table, threaded: true)

  // rv64. No commercial part with the mandatory column of section 5 has
  // published speculation guidance, so no vendor has a row and its CPUs are
  // unsupported until one lands. Vendor zero is what the privileged
  // architecture gives non-commercial implementations, which report no
  // usable architecture or implementation identity (QEMU encodes its own
  // version there): the row matches all of them and asks for everything.
  appendSeed(
    CpuMitigationRow(
      architecture: .rv64, rvVendor: 0,
      required: fullBoundary, vulnerableToSiblingLeak: true),
    into: &table)
  return table
}

/// CPUID vendor discriminators, the first leaf-0 register (EBX) only as a
/// namespace split; the full vendor string is architecture-package business.
public let x64VendorIntel: UInt32 = 0x756E_6547  // "Genu" of GenuineIntel
public let x64VendorAMD: UInt32 = 0x6874_7541  // "Auth" of AuthenticAMD
