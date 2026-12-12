// §23.4 physical completion of guest LPI invalidation for GICv4.1 direct
// injection. The virtual redistributor operation's software-cache update and
// the guest-visible completion point bound one architectural transaction. For
// a route hardware injects directly, the physical configuration cache of the
// target vPE must also invalidate the same configuration inside that
// transaction; a newer priority or enable otherwise remains invisible to
// silicon even though the virtual operation reports success. Machines whose
// redistributors report direct LPI invalidation use the register lane in this
// file. Machines without it must instead order the physical ITS INV/VSYNC
// lane implemented by `GICv4DirectInjectionCoordinator`; neither absence is
// permission to skip physical completion.
//
// This file keeps the physical register half narrow and synchronous. The
// machine owns MMIO reachability, CPU/redistributor selection, serialization
// and publication of each newer configuration byte into the memory the vPE's
// physical configuration table names; a register invalidation issued before
// that publication would reload the stale byte it exists to drop. The
// composition owns only the exact v4.1 register value, the GICR_SYNCR wait
// shape and a bounded completion policy: no allocation, no hidden unbounded
// spin and no fallback after hardware completion evidence is lost.

/// Serialized machine-memory access used to publish one vPE configuration
/// byte. Returning true means the exact byte is already visible to the
/// physical configuration-cache lookup that a following redistributor
/// invalidation performs: for cacheable memory the implementation has done
/// the required point-of-coherency maintenance, and for noncacheable memory it
/// has completed the ordering required before the register write. A deferred
/// or purely virtual-buffer write is therefore not a conforming true result.
public protocol GICv4VpeConfigurationMemory {
  mutating func publishConfigurationByte(physical: UInt64, value: UInt8) -> Bool
}

/// The architectural vPE configuration table named by a GICv4.1 VMAPP
/// command. It is one byte per vLPI, indexed by interrupt identifier minus
/// the architectural LPI base, in the 64 KiB-aligned physical memory whose
/// address VMAPP names. The table binding itself is evidence already accepted by the physical
/// ITS command encoder; this type only performs the same arithmetic at the
/// publication boundary so a machine cannot accidentally index the pending
/// table or let the guest-controlled ignored bit choose a different hardware
/// interrupt group.
public struct GICv4VpeConfigurationTable: Equatable, Sendable {
  public let base: UInt64
  public let identifierBits: UInt8

  public init?(base: UInt64, identifierBits: UInt8) {
    guard base & 0xffff == 0, base >> 52 == 0,
      identifierBits >= 14 && identifierBits <= 32
    else { return nil }
    self.base = base
    self.identifierBits = identifierBits
  }

  /// Physical byte address for `intid`, or nil when the identifier is not a
  /// vLPI covered by this table's architectural identifier width.
  public func byteAddress(intid: UInt32) -> UInt64? {
    let first = VGicv3LpiConfigurationTable.firstLpi
    guard intid >= first, intid <= 0x00ff_ffff,
      UInt64(intid) < UInt64(1) << UInt64(identifierBits)
    else { return nil }
    return base + UInt64(intid - first)
  }

  /// Publish the exact serialized byte for one vLPI. False means no
  /// invalidation may rely on the table contents; callers therefore treat it
  /// as failure of the whole architectural cache-synchronization operation
  /// rather than issuing a reload of stale configuration.
  public func publish<Memory: GICv4VpeConfigurationMemory>(
    intid: UInt32, configuration: VGicv3LpiConfigurationByte, memory: inout Memory
  ) -> Bool {
    guard let address = byteAddress(intid: intid) else { return false }
    return memory.publishConfigurationByte(physical: address, value: configuration.physicalValue)
  }
}

/// Serialized access to the physical redistributor register lane used for a
/// vPE invalidation. An implementation normally writes GICR_INVLPIR or
/// GICR_INVALLR and reads GICR_SYNCR of the redistributor on which the vPE is
/// mapped or resident. A false write means the register write was definitely
/// not accepted; an uncertain posted write is not a valid implementation.
/// `invalidationSynchronized` is one exact sample of GICR_SYNCR.Busy being
/// clear, with all repetition policy held by `GICv4RedistributorInvalidator`.
public protocol GICv4RedistributorInvalidationPort {
  mutating func writeInvalidateRegister(_ value: UInt64) -> Bool
  mutating func invalidationSynchronized() -> Bool
}

/// Bounded synchronous completion of physical GICv4.1 configuration-cache
/// invalidations. `completionPolls` is the number of additional samples after
/// the first sample, matching the physical command ring's explicit timeout
/// shape. Zero therefore still samples completion once.
///
/// A false result has two distinct meanings and both are fail-closed at the
/// virtual-machine boundary. If the register write is rejected the physical
/// operation was not started. If completion evidence is exhausted the write
/// may already have been accepted; because the virtual operation has no
/// architectural partial-completion result to expose, the caller must treat
/// the machine's direct-injection state as consistency failure rather than
/// silently falling back to software injection or continuing as though the
/// guest's invalidation completed.
public struct GICv4RedistributorInvalidator<Port: GICv4RedistributorInvalidationPort> {
  public var port: Port
  public let completionPolls: UInt32

  public init(port: Port, completionPolls: UInt32) {
    self.port = port
    self.completionPolls = completionPolls
  }

  private mutating func synchronizedWrite(_ value: UInt64) -> Bool {
    guard port.writeInvalidateRegister(value) else { return false }
    var remaining = completionPolls
    while true {
      if port.invalidationSynchronized() { return true }
      guard remaining != 0 else { return false }
      remaining -= 1
    }
  }

  /// Invalidate one vLPI configuration cache entry of `vpe`. Nil-register
  /// evidence (a non-LPI INTID) is malformed input and produces no physical
  /// register write.
  public mutating func invalidateLpi(vpe: GICv4Vpe, intid: UInt32) -> Bool {
    guard let value = GICv4Command.invalidateRegister(vpe: vpe.id, intid: intid)
    else { return false }
    return synchronizedWrite(value)
  }

  /// Invalidate every vLPI configuration cache entry of `vpe` through the
  /// redistributor's INVALLR operation. This is not a substitute for the
  /// physical ITS VINVALL command used when command-queue state itself must
  /// be ordered; it is the exact physical mirror a guest redistributor
  /// INVALLR needs inside that virtual operation's completion boundary.
  public mutating func invalidateAllLpis(vpe: GICv4Vpe) -> Bool {
    synchronizedWrite(GICv4Command.invalidateAllRegister(vpe: vpe.id))
  }
}
