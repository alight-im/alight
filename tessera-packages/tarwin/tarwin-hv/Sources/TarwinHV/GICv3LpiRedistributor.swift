// §23.4 redistributor-side LPI cache control. `VGicv3LpiConfigurationTables`
// owns the guest-visible property-table bindings, while `VGicv3ITS` owns the
// cached enable/priority consequence used for delivery. This composition is
// the architectural operation boundary between them: an outer guest programs
// GICR_PROPBASER through exact register evidence, and GICR_INVLPIR or
// GICR_INVALLR makes newer bytes visible to the virtual redistributor's cache.
//
// The register operations here are the physical-LPI forms an outer guest uses
// on its own redistributors. GICv4.1's V/vPEID form is host virtualization
// evidence for a different redistributor lane and is therefore malformed input
// here rather than a route into outer-machine direct-injection state.

/// Wire facts of the redistributor LPI cache-control registers. The offsets
/// are architectural byte offsets in one redistributor's RD frame.
public enum VGicv3LpiRedistributorWire {
  public static let propertiesBaseOffset: UInt64 = 0x0070
  public static let invalidateLpiOffset: UInt64 = 0x00a0
  public static let invalidateAllOffset: UInt64 = 0x00b0
  public static let synchronizeOffset: UInt64 = 0x00c0

  /// Decode the physical-LPI form of one GICR_INVLPIR value. Bits [31:0]
  /// carry the architectural interrupt identifier. Bits [63:32] include the
  /// virtual form's vPE evidence and are not zero in that form, so accepting
  /// them here would conflate the outer guest's physical-LPI invalidation
  /// with host virtualization state. A non-LPI identifier has no LPI
  /// configuration byte to invalidate.
  public static func invalidateLpiInterrupt(_ value: UInt64) -> UInt32? {
    guard value >> 32 == 0 else { return nil }
    let intid = UInt32(value & 0xffff_ffff)
    guard intid >= VGicv3LpiConfigurationTable.firstLpi, intid <= 0x00ff_ffff else {
      return nil
    }
    return intid
  }

  /// The physical-LPI GICR_INVALLR form carries no operand. Every nonzero
  /// bit is therefore malformed evidence rather than a narrower or wider
  /// invalidation request.
  public static func invalidateAllValueIsExact(_ value: UInt64) -> Bool {
    value == 0
  }
}

/// One machine's redistributor-side LPI configuration and invalidation
/// composition. The type owns the per-CPU configuration-table environment so
/// a caller can pass the same value to ITS command execution and to these
/// redistributor operations under one interrupt-controller serialization
/// boundary. Synchronization is synchronous: when an invalidation operation
/// returns success there is no later asynchronous cache-completion state.
public struct VGicv3LpiRedistributor<Memory: VGicv3LpiTableMemory> {
  /// The exact per-redistributor table bindings and guest-memory view. It is
  /// public because the same environment is also the production input of
  /// ITS INV/INVALL command execution; ownership and serialization belong to
  /// the machine compositor, not to duplication of either state half.
  public var configurationTables: VGicv3LpiConfigurationTables<Memory>

  public init?(cpuCount: Int, memory: Memory) {
    guard let tables = VGicv3LpiConfigurationTables(cpuCount: cpuCount, memory: memory)
    else { return nil }
    configurationTables = tables
  }

  /// The guest-visible GICR_PROPBASER value of one redistributor. An unbound
  /// table reads as the implementation's zero reset value; once bound, the
  /// value is the exact validated register evidence rather than a normalized
  /// reconstruction that drops cacheability or shareability bits.
  public func propertiesBase(cpu: Int) -> UInt64? {
    guard cpu >= 0 && cpu < configurationTables.cpuCount else { return nil }
    return configurationTables.table(cpu: cpu)?.propertiesBaseValue ?? 0
  }

  /// Install one redistributor's property-table binding from exact
  /// GICR_PROPBASER evidence. False rejects an invalid CPU or malformed
  /// register value before replacement; the prior binding remains exact.
  public mutating func writePropertiesBase(cpu: Int, value: UInt64) -> Bool {
    configurationTables.bindPropertiesBase(cpu: cpu, value: value)
  }

  /// Execute the physical-LPI GICR_INVLPIR operation against the virtual
  /// ITS cache. False rejects an invalid CPU, malformed register value or an
  /// architectural configuration byte that cannot be proven. If no matching
  /// translation targets the redistributor there is no cached copy and the
  /// invalidation completes without requiring table-memory evidence.
  public mutating func invalidateLpi(
    cpu: Int, value: UInt64, its: inout VGicv3ITS
  ) -> Bool {
    guard let intid = VGicv3LpiRedistributorWire.invalidateLpiInterrupt(value)
    else { return false }
    return its.updateConfiguration(cpu: cpu, intid: intid) { identifier in
      guard let newer = configurationTables.configurationByte(cpu: cpu, intid: identifier)
      else { return nil }
      return (newer.enabled, newer.priority)
    }
  }

  /// Execute the physical-LPI GICR_INVALLR operation against every cached
  /// translation currently targeting this redistributor. Each byte is read
  /// through this redistributor's own table, never through another CPU's
  /// table or a machine-wide substitute. Failure stops at the first unproven
  /// byte; earlier proven updates remain synchronized, the failing interrupt
  /// keeps its previous cached state, and success is the only completed-
  /// invalidation evidence.
  public mutating func invalidateAllLpis(
    cpu: Int, value: UInt64, its: inout VGicv3ITS
  ) -> Bool {
    guard VGicv3LpiRedistributorWire.invalidateAllValueIsExact(value)
    else { return false }
    return its.updateConfigurations(cpu: cpu) { identifier in
      guard let newer = configurationTables.configurationByte(cpu: cpu, intid: identifier)
      else { return nil }
      return (newer.enabled, newer.priority)
    }
  }

  /// Execute GICR_INVLPIR for a translation whose delivery is direct-injected
  /// through `vpe`. When a cached translation exists, its newer byte is
  /// proved first, `publishConfiguration` makes its physical-table encoding
  /// visible in the vPE configuration memory hardware invalidation reloads,
  /// and the physical invalidation then completes before the virtual cache
  /// slot is committed. The publication closure returns true without a write
  /// only when the machine owner has already mirrored the physical encoding
  /// and ordering into that table; otherwise it owns the copy and cache or
  /// coherence ordering needed before the register write. A rejected
  /// publication or physical register write
  /// leaves the old virtual cache exact as well; completion evidence lost
  /// after the write is a machine-consistency failure, never permission to
  /// fall back to software injection while hardware may own the route. With
  /// no cached translation there is no physical route cache to invalidate and
  /// the operation completes as the same no-op.
  public mutating func invalidateLpiWithDirectInjection<Port: GICv4RedistributorInvalidationPort>(
    cpu: Int, value: UInt64, its: inout VGicv3ITS, vpe: GICv4Vpe,
    physical: inout GICv4RedistributorInvalidator<Port>,
    publishConfiguration: (UInt32, VGicv3LpiConfigurationByte) -> Bool
  ) -> Bool {
    guard let intid = VGicv3LpiRedistributorWire.invalidateLpiInterrupt(value)
    else { return false }
    return its.updateConfiguration(cpu: cpu, intid: intid) { identifier in
      guard let newer = configurationTables.configurationByte(cpu: cpu, intid: identifier),
        publishConfiguration(identifier, newer),
        physical.invalidateLpi(vpe: vpe, intid: identifier)
      else { return nil }
      return (newer.enabled, newer.priority)
    }
  }

  /// Execute GICR_INVALLR for a direct-injected target. The operation first
  /// proves and publishes every newer byte without committing a virtual cache
  /// slot. Only then does one physical invalidate-all reload the vPE's whole
  /// configuration cache; publishing between entries after that register
  /// write would be too late for silicon. A final pass re-proves the same
  /// serialized guest bytes and commits them to the virtual cache. Failure of
  /// that second proof after physical completion is machine-consistency
  /// failure rather than permission to continue with divergent software and
  /// hardware caches. With no cached translation there is no route cache to
  /// invalidate and neither publication nor a physical register write is
  /// needed.
  public mutating func invalidateAllLpisWithDirectInjection<Port: GICv4RedistributorInvalidationPort>(
    cpu: Int, value: UInt64, its: inout VGicv3ITS, vpe: GICv4Vpe,
    physical: inout GICv4RedistributorInvalidator<Port>,
    publishConfiguration: (UInt32, VGicv3LpiConfigurationByte) -> Bool
  ) -> Bool {
    guard VGicv3LpiRedistributorWire.invalidateAllValueIsExact(value)
    else { return false }
    var published = false
    let publicationComplete = its.forEachConfigurationTarget(cpu: cpu) { identifier in
      guard let newer = configurationTables.configurationByte(cpu: cpu, intid: identifier),
        publishConfiguration(identifier, newer)
      else { return false }
      published = true
      return true
    }
    guard publicationComplete else { return false }
    if published {
      guard physical.invalidateAllLpis(vpe: vpe) else { return false }
    }
    return its.updateConfigurations(cpu: cpu) { identifier in
      guard let newer = configurationTables.configurationByte(cpu: cpu, intid: identifier)
      else { return nil }
      return (newer.enabled, newer.priority)
    }
  }

  /// GICR_SYNCR completion evidence for this synchronous implementation.
  /// The invalidation operations above perform their whole cache update
  /// before returning under the caller's serialization, so no busy bit ever
  /// becomes guest-visible. False means the redistributor itself does not
  /// exist, not that synchronization is still in progress.
  public func synchronizationComplete(cpu: Int) -> Bool {
    cpu >= 0 && cpu < configurationTables.cpuCount
  }
}
