// §23.4 guest-visible LPI configuration tables. The vGICv3 redistributor
// model in `GICv3.swift` is fixed kernel-owned state, and `ITS.swift` owns
// translation state synchronously; what neither owns is the architectural
// guest memory through which a guest programs LPI enable and priority. On
// real hardware the redistributor reads the per-LPI byte of the table
// GICR_PROPBASER names, and the ITS and redistributors cache what they use
// until INV/INVALL make a newer byte visible. This type owns that wire
// format and cache-synchronization discipline for the virtual composition.
//
// Table memory is deliberately behind the same narrow machine-memory
// discipline as the ITS command queue: the implementation proves one whole
// byte before using it and never treats a read failure as a zeroed or
// unchanged byte. The byte format itself is architectural — bits [7:2] are
// the priority and bit zero is the enable — so a successfully read byte has
// exactly one meaning and no reserved-bit interpretation is invented for it.

/// Access to guest-owned LPI configuration table memory. `physical` is the
/// exact address of one configuration byte inside the bound table. Returning
/// nil means the machine cannot prove that byte; the synchronization pass
/// fails closed rather than inventing an enable or priority.
public protocol VGicv3LpiTableMemory {
  mutating func readByte(physical: UInt64) -> UInt8?
}

/// The cache-synchronization evidence one virtual redistributor composition
/// can prove for one LPI. `cpu` is the redistributor whose configuration
/// table is being interrogated, never a collection number or a guest-spelled
/// redistributor address. Returning nil means either that CPU has no bound
/// table covering the identifier or machine memory could not prove the byte;
/// both are fail-closed synchronization failures rather than zeroed
/// configuration evidence.
public protocol VGicv3LpiConfigurationEnvironment {
  mutating func configurationByte(cpu: Int, intid: UInt32) -> VGicv3LpiConfigurationByte?
}

/// The decoded content of one architectural LPI configuration byte. The
/// priority carries the byte's bits [7:2] in their architectural positions
/// with bits [1:0] zero: the architecture defines no finer priority
/// granularity in this table, so the masked value is the exact priority the
/// redistributor uses.
public struct VGicv3LpiConfigurationByte: Equatable, Sendable {
  public let enabled: Bool
  public let priority: UInt8

  /// Decode one byte. Every byte value has an architectural meaning, so
  /// decoding cannot fail. Bit one is not decoded as a separate virtual
  /// delivery field and does not change this model's group behavior: LPI
  /// delivery is non-secure Group 1 while enable and priority remain the
  /// per-interrupt configuration consequences.
  public init(_ byte: UInt8) {
    enabled = byte & 1 != 0
    priority = byte & 0xfc
  }

  /// The byte a direct-injection machine publishes into a physical vPE
  /// configuration table. Bit one is the architectural non-secure Group 1
  /// property and is forced on rather than copied from the guest byte: the
  /// virtual model delivers every LPI as non-secure Group 1, so allowing a
  /// stale or guest-written zero there would make hardware inject through a
  /// group the virtual architecture did not use.
  public var physicalValue: UInt8 {
    priority | 0x02 | (enabled ? 1 : 0)
  }
}

/// One redistributor's binding of the architectural LPI configuration
/// table: where guest memory holds one byte per LPI, indexed by interrupt
/// identifier minus the architectural LPI base of 8192.
///
/// The binding validates only what the architecture and arithmetic fix.
/// The base is the naturally aligned 4 KiB page the architectural register
/// can name; no smaller alignment is representable. The identifier width
/// must be able to name the first LPI at all — fewer than fourteen bits
/// cannot count to 8192 — and cannot exceed the 32 bits of the interrupt
/// identifier type. Within those bounds the width is the machine owner's
/// fact, because the architectural register's width field is
/// implementation-defined rather than fixed by the architecture.
public struct VGicv3LpiConfigurationTable: Equatable, Sendable {
  /// The architectural interrupt identifier of the first LPI.
  public static var firstLpi: UInt32 { 8192 }

  public private(set) var base: UInt64 = 0
  public private(set) var identifierBits: UInt8 = 0
  /// The architectural memory-attribute fields of GICR_PROPBASER, kept in
  /// their register positions: inner cacheability in bits [9:7],
  /// shareability in bits [11:10] and outer cacheability in bits [58:56].
  /// They do not change virtual-machine synchronization behavior, but they
  /// are guest-visible register state and therefore survive bind/readback
  /// exactly rather than being canonicalized or dropped.
  public private(set) var memoryAttributes: UInt64 = 0
  public private(set) var bound = false

  private static let physicalAddressMask = UInt64(0x000f_ffff_ffff_f000)
  private static let identifierMask = UInt64(0x1f)
  private static let memoryAttributeMask = UInt64(0x0000_0000_0000_0380)
    | UInt64(0x0000_0000_0000_0c00) | UInt64(0x0700_0000_0000_0000)

  public init() {}

  /// Bind a table. False refuses a misaligned or architecturally
  /// unrepresentable base, an identifier width that cannot name any LPI or
  /// cannot fit the interrupt identifier type, memory-attribute bits outside
  /// the architectural fields, or a table whose last byte would overflow the
  /// architectural 52-bit physical address arithmetic. Rebinding is exact: the new
  /// binding replaces the old only when it is wholly valid, so a failed
  /// rebind never drops or halves the binding the redistributor was using.
  public mutating func bind(
    base: UInt64, identifierBits: UInt8, memoryAttributes: UInt64 = 0
  ) -> Bool {
    guard identifierBits >= 14 && identifierBits <= 32 else { return false }
    guard base & 4095 == 0, base < UInt64(1) << 52 else { return false }
    guard memoryAttributes & ~Self.memoryAttributeMask == 0 else { return false }
    // The table holds one byte per LPI indexed by identifier minus 8192.
    // The byte of the highest representable identifier is the arithmetic
    // boundary the overflow proof must cover.
    let highestByte = (UInt64(1) << UInt64(identifierBits)) - 1 - UInt64(Self.firstLpi)
    let lastByte = base &+ highestByte
    guard lastByte >= base, lastByte < UInt64(1) << 52 else { return false }
    let table = Self(
      base: base, identifierBits: identifierBits, memoryAttributes: memoryAttributes,
      bound: true)
    self = table
    return true
  }

  private init(base: UInt64, identifierBits: UInt8, memoryAttributes: UInt64, bound: Bool) {
    self.base = base
    self.identifierBits = identifierBits
    self.memoryAttributes = memoryAttributes
    self.bound = bound
  }

  /// Bind from the exact architectural GICR_PROPBASER wire value. Bits
  /// [51:12] name the table base and bits [4:0] encode identifier width
  /// minus one; cacheability and shareability fields are preserved but do
  /// not alter synchronization. Every other bit is reserved: malformed
  /// register evidence is refused rather than masked into a plausible table.
  public mutating func bindPropertiesBase(_ value: UInt64) -> Bool {
    let allowed = Self.physicalAddressMask | Self.identifierMask | Self.memoryAttributeMask
    guard value & ~allowed == 0 else { return false }
    return bind(
      base: value & Self.physicalAddressMask,
      identifierBits: UInt8(value & Self.identifierMask) + 1,
      memoryAttributes: value & Self.memoryAttributeMask)
  }

  /// The exact architectural register value of the current binding, or nil
  /// while no table is bound. Because the reserved bits were validated at
  /// bind time and the attribute fields are preserved in position, this is
  /// readback rather than a canonicalized replacement of guest state.
  public var propertiesBaseValue: UInt64? {
    guard bound else { return nil }
    return base | UInt64(identifierBits - 1) | memoryAttributes
  }

  /// Drop the binding, as when the owning vCPU is destroyed. Reads through
  /// an unbound table fail before any memory access.
  public mutating func unbind() {
    self = Self()
  }

  /// The exact physical address of the configuration byte of `intid`, or
  /// nil when the table is unbound, the identifier is not an LPI, or the
  /// identifier is outside the bound width. An out-of-width identifier is
  /// not a machine-memory failure and not an architectural byte: it simply
  /// has no configuration in this table, so the nil cases stay distinct in
  /// the caller's failure evidence.
  public func byteAddress(intid: UInt32) -> UInt64? {
    guard bound, intid >= Self.firstLpi else { return nil }
    guard UInt64(intid) < UInt64(1) << UInt64(identifierBits) else { return nil }
    return base + UInt64(intid - Self.firstLpi)
  }

  /// Read and decode one LPI's configuration byte through machine memory.
  /// nil means the byte has no binding in this table or the machine could
  /// not prove it; the two failure shapes share the fail-closed outcome
  /// because neither one is evidence of any particular guest intent.
  public func readConfiguration<Memory: VGicv3LpiTableMemory>(
    intid: UInt32, memory: inout Memory
  ) -> VGicv3LpiConfigurationByte? {
    guard let address = byteAddress(intid: intid),
      let byte = memory.readByte(physical: address)
    else { return nil }
    return VGicv3LpiConfigurationByte(byte)
  }
}

/// The fixed per-vCPU configuration-table bindings of one virtual machine,
/// together with the machine-memory view through which those tables are
/// read. This is the production environment INV and INVALL need: command
/// execution never receives a guest physical address directly and never
/// treats one machine-wide table as architectural when the guest gave each
/// redistributor its own GICR_PROPBASER value.
///
/// `memory` is deliberately a value owned here. A machine compositor keeps
/// exactly one environment value under the interrupt-controller lock, so a
/// synchronization pass cannot interleave with another use of the memory
/// adapter. The adapter itself may be a view over guest RAM; this type does
/// not copy table bytes or pin them.
public struct VGicv3LpiConfigurationTables<Memory: VGicv3LpiTableMemory>:
  VGicv3LpiConfigurationEnvironment
{
  public let cpuCount: Int
  private var tables: InlineArray<512, VGicv3LpiConfigurationTable>
  public var memory: Memory

  public init?(cpuCount: Int, memory: Memory) {
    guard cpuCount > 0 && cpuCount <= 512 else { return nil }
    self.cpuCount = cpuCount
    tables = .init(repeating: VGicv3LpiConfigurationTable())
    self.memory = memory
  }

  /// The exact binding of one redistributor, for register-surface
  /// composition and diagnostics. Copying the small binding record is
  /// deliberate: the caller cannot mutate the redistributor's table behind
  /// the synchronization boundary.
  public func table(cpu: Int) -> VGicv3LpiConfigurationTable? {
    guard cpu >= 0 && cpu < cpuCount else { return nil }
    return tables[cpu]
  }

  /// Install one redistributor's binding. Validation is entirely the
  /// binding's own architectural and arithmetic validation; a rejected
  /// rebind leaves the prior exact table in place.
  public mutating func bind(cpu: Int, base: UInt64, identifierBits: UInt8) -> Bool {
    guard cpu >= 0 && cpu < cpuCount else { return false }
    return tables[cpu].bind(base: base, identifierBits: identifierBits)
  }

  /// Bind one redistributor from its exact guest-visible GICR_PROPBASER
  /// value. Reserved-bit and shape validation happen before replacement, so
  /// malformed register evidence cannot weaken the binding already in use.
  public mutating func bindPropertiesBase(cpu: Int, value: UInt64) -> Bool {
    guard cpu >= 0 && cpu < cpuCount else { return false }
    return tables[cpu].bindPropertiesBase(value)
  }

  public mutating func unbind(cpu: Int) -> Bool {
    guard cpu >= 0 && cpu < cpuCount else { return false }
    tables[cpu].unbind()
    return true
  }

  /// Prove and decode one byte through the exact table of the redistributor
  /// that cached it. No cross-CPU fallback exists: a guest that binds
  /// different tables to different redistributors receives exactly the
  /// synchronization evidence of the target redistributor, and an unbound or
  /// out-of-width table is failure rather than a search elsewhere.
  public mutating func configurationByte(cpu: Int, intid: UInt32)
    -> VGicv3LpiConfigurationByte?
  {
    guard cpu >= 0 && cpu < cpuCount else { return nil }
    return tables[cpu].readConfiguration(intid: intid, memory: &memory)
  }
}

extension VGicv3ITS {
  /// INV's cache-synchronization effect in this composition: re-read the
  /// architectural configuration byte of the translation named by
  /// device/event and apply its exact enable and priority to the cached
  /// slot atomically. The translation itself is kernel-owned and never
  /// stale; only the configuration byte lives in guest memory.
  ///
  /// False is fail-closed in both directions. When the translation does not
  /// exist, nothing is read. When the byte cannot be proven — unbound
  /// table, out-of-width identifier or machine-memory failure — the cached
  /// state keeps its previous exact values rather than inventing either a
  /// disabled or an enabled interrupt, and the caller sees the failure
  /// rather than a silent synchronization point.
  public mutating func synchronizeConfiguration<Memory: VGicv3LpiTableMemory>(
    device: UInt32, event: UInt32, table: VGicv3LpiConfigurationTable, memory: inout Memory
  ) -> Bool {
    guard let translation = translation(device: device, event: event),
      let configuration = table.readConfiguration(intid: translation.intid, memory: &memory)
    else { return false }
    // Both field writes are validated simple stores against a slot already
    // proven occupied by the successful translation lookup above, so after
    // the read succeeds the application cannot partially fail.
    guard setInterruptEnabled(device: device, event: event, configuration.enabled),
      setInterruptPriority(device: device, event: event, priority: configuration.priority)
    else { return false }
    return true
  }

  /// A redistributor-scoped synchronization primitive: every translation
  /// currently targeting `cpu` re-reads its configuration byte. This is not
  /// by itself the architectural INVALL command after MOVALL has mixed
  /// collections on one redistributor, because INVALL names a collection;
  /// the command executor uses the collection-aware pass in `ITS.swift`.
  /// The pass is all-or-nothing in evidence rather than in mutation order —
  /// a byte the machine cannot prove stops the pass at that interrupt and
  /// reports failure, because claiming a completed invalidation while one
  /// cached copy is unexamined would invent synchronization the architecture
  /// does not provide. Translations already synchronized before the failure
  /// keep their proven newer values; none of them regresses.
  public mutating func synchronizeAllConfigurations<Memory: VGicv3LpiTableMemory>(
    cpu: Int, table: VGicv3LpiConfigurationTable, memory: inout Memory
  ) -> Bool {
    return updateConfigurations(cpu: cpu) { intid in
      guard let newer = table.readConfiguration(intid: intid, memory: &memory) else {
        return nil
      }
      return (newer.enabled, newer.priority)
    }
  }
}
