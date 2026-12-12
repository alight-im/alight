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

/// The decoded content of one architectural LPI configuration byte. The
/// priority carries the byte's bits [7:2] in their architectural positions
/// with bits [1:0] zero: the architecture defines no finer priority
/// granularity in this table, so the masked value is the exact priority the
/// redistributor uses.
public struct VGicv3LpiConfigurationByte: Equatable, Sendable {
  public let enabled: Bool
  public let priority: UInt8

  /// Decode one byte. Every byte value has an architectural meaning, so
  /// decoding cannot fail; bit one is not part of either field and never
  /// changes the interrupt's behavior.
  public init(_ byte: UInt8) {
    enabled = byte & 1 != 0
    priority = byte & 0xfc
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
  public private(set) var bound = false

  public init() {}

  /// Bind a table. False refuses a misaligned base, an identifier width
  /// that cannot name any LPI or cannot fit the interrupt identifier type,
  /// or a table whose last byte would overflow the machine's physical
  /// address arithmetic. Rebinding is exact: the new binding replaces the
  /// old only when it is wholly valid, so a failed rebind never drops or
  /// halves the binding the redistributor was using.
  public mutating func bind(base: UInt64, identifierBits: UInt8) -> Bool {
    guard identifierBits >= 14 && identifierBits <= 32 else { return false }
    guard base & 4095 == 0 else { return false }
    // The table holds one byte per LPI indexed by identifier minus 8192.
    // The byte of the highest representable identifier is the arithmetic
    // boundary the overflow proof must cover.
    let highestByte = (UInt64(1) << UInt64(identifierBits)) - 1 - UInt64(Self.firstLpi)
    guard base &+ highestByte >= base else { return false }
    let table = Self(base: base, identifierBits: identifierBits, bound: true)
    self = table
    return true
  }

  private init(base: UInt64, identifierBits: UInt8, bound: Bool) {
    self.base = base
    self.identifierBits = identifierBits
    self.bound = bound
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

  /// INVALL's effect for one redistributor: every translation currently
  /// targeting `cpu` re-reads its configuration byte. The pass is
  /// all-or-nothing in evidence rather than in mutation order — a byte the
  /// machine cannot prove stops the pass at that interrupt and reports
  /// failure, because claiming a completed invalidation while one cached
  /// copy is unexamined would invent synchronization the architecture does
  /// not provide. Translations already synchronized before the failure keep
  /// their proven newer values; none of them regresses.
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
