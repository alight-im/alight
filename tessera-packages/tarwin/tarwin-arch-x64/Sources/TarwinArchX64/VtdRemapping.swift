/// VT-d interrupt-remapping register facts and exact cold-start programming.
/// The table memory and the entries in it are caller-owned pinned memory.
/// Interrupt-object ownership, source validation policy, invalidation after
/// entry replacement and serialized multiphase unit bring-up remain composition
/// responsibilities; this surface keeps the architectural encodings and their
/// readback ordering exact.
public enum X64VtdRegister {
  public static let capability: UInt64 = 0x08
  public static let extendedCapability: UInt64 = 0x10
  public static let globalCommand: UInt64 = 0x18
  public static let globalStatus: UInt64 = 0x1c
  public static let rootTableAddress: UInt64 = 0x20
  public static let invalidationQueueHead: UInt64 = 0x80
  public static let invalidationQueueTail: UInt64 = 0x88
  public static let invalidationQueueAddress: UInt64 = 0x90
  public static let interruptRemappingTable: UInt64 = 0xb8
}

/// Capability bits consumed by interrupt-remapping table replacement.
public enum X64VtdCapability {
  /// When set, the unit invalidates interrupt-entry-cache state as part of
  /// the set-table-pointer operation; when clear, software must issue the
  /// global queued invalidation itself after the pointer transition.
  public static let enhancedSetInterruptRemappingTablePointer: UInt64 = 1 << 62
}

/// Extended-capability bits consumed by interrupt-remapping admission.
public enum X64VtdExtendedCapability {
  public static let queuedInvalidation: UInt64 = 1 << 1
  public static let interruptRemapping: UInt64 = 1 << 3
  public static let extendedInterruptMode: UInt64 = 1 << 4
}

/// Global command/status bits used for a cold interrupt-remapping transition.
/// The numeric positions are architectural and intentionally shared by GCMD
/// and GSTS; one-shot requests are never carried forward from status as if
/// they were persistent enables.
public enum X64VtdGlobalControl {
  public static let translationEnable: UInt32 = 1 << 31
  public static let setRootTablePointer: UInt32 = 1 << 30
  public static let setFaultLogPointer: UInt32 = 1 << 29
  public static let writeBufferFlush: UInt32 = 1 << 27
  public static let queuedInvalidationEnable: UInt32 = 1 << 26
  public static let interruptRemappingEnable: UInt32 = 1 << 25
  public static let setInterruptRemappingTablePointer: UInt32 = 1 << 24
  public static let compatibilityFormatInterrupts: UInt32 = 1 << 23
  public static let oneShotRequests = setRootTablePointer | setFaultLogPointer
    | writeBufferFlush | setInterruptRemappingTablePointer
}

public enum X64VtdInterruptRemappingRequest: UInt32, Sendable {
  case setTablePointer = 0x0100_0000
  case enable = 0x0200_0000
  /// Queued invalidation is the only interrupt-entry-cache invalidation
  /// mechanism; it is enabled as persistent unit state before dynamic IRTE
  /// replacement, not as part of either interrupt-remapping command itself.
  case enableQueuedInvalidation = 0x0400_0000
}

/// Whether a set-interrupt-remapping-table-pointer transition leaves
/// interrupt-entry-cache invalidation to software. Enhanced hardware performs
/// the global invalidation as part of the pointer transition; other units
/// require the explicit global queued invalidation before relying on the new
/// table.
@_semantics("tarwin.context.any")
public func x64VtdInterruptEntryInvalidationRequiredAfterTablePointer(
  capability: UInt64
) -> Bool {
  capability & X64VtdCapability.enhancedSetInterruptRemappingTablePointer == 0
}

/// Whether firmware evidence admits Tarwin's interrupt-remapping use. x2APIC
/// destinations require the unit's extended interrupt mode; Tarwin never
/// treats legacy eight-bit compatibility destinations as a substitute.
@_semantics("tarwin.context.any")
public func x64VtdInterruptRemappingSupported(
  extendedCapabilities: UInt64, x2APIC: Bool
) -> Bool {
  extendedCapabilities & X64VtdExtendedCapability.interruptRemapping != 0
    && (!x2APIC || extendedCapabilities & X64VtdExtendedCapability.extendedInterruptMode != 0)
}

/// Whether the unit implements queued invalidation. Dynamic replacement of
/// an interrupt-remapping entry requires this mechanism: compatibility or
/// register-based invalidation has no interrupt-entry-cache form.
@_semantics("tarwin.context.any")
public func x64VtdQueuedInvalidationSupported(extendedCapabilities: UInt64) -> Bool {
  extendedCapabilities & X64VtdExtendedCapability.queuedInvalidation != 0
}

/// Number of entries in a queued-invalidation ring. The architectural queue
/// size field q means 2^(8+q) 128-bit positions; a 256-bit descriptor ring
/// packs half as many positions in the same bytes.
@_semantics("tarwin.context.any")
public func x64VtdInvalidationQueueEntries(sizeField: UInt8, wideDescriptors: Bool) -> UInt32? {
  guard sizeField <= 7 else { return nil }
  let entries = UInt32(256) << UInt32(sizeField)
  return wideDescriptors ? entries / 2 : entries
}

/// Encode IQA for a physically contiguous invalidation queue. Bits zero
/// through two are the queue-size field, bit eleven selects 256-bit
/// descriptors, and the base begins at bit twelve. The whole queue extent
/// must fit the unit's host-address-width evidence.
@_semantics("tarwin.context.any")
public func x64VtdInvalidationQueuePointer(
  physical: UInt64,
  sizeField: UInt8,
  hostAddressBits: UInt8,
  wideDescriptors: Bool
) -> UInt64? {
  guard (32...52).contains(hostAddressBits), physical != 0, physical & 4095 == 0,
    let entries = x64VtdInvalidationQueueEntries(
      sizeField: sizeField, wideDescriptors: wideDescriptors)
  else { return nil }
  let bytes = UInt64(entries) * (wideDescriptors ? 32 : 16)
  let limit = UInt64(1) << UInt64(hostAddressBits)
  guard physical < limit, bytes - 1 <= limit - 1 - physical else { return nil }
  return physical | UInt64(sizeField) | ((wideDescriptors ? UInt64(1) : 0) << 11)
}

/// Decode an architectural head/tail register index. The registers carry a
/// byte offset, not an entry number: 16 bytes for a legacy descriptor and
/// 32 bytes in a wide-descriptor ring.
@_semantics("tarwin.context.any")
public func x64VtdInvalidationQueueIndex(
  _ registerValue: UInt64, capacity: UInt32, wideDescriptors: Bool
) -> UInt32? {
  let shift: UInt64 = wideDescriptors ? 5 : 4
  let index = registerValue >> shift
  let indexBits: UInt64 = wideDescriptors ? 14 : 15
  guard registerValue & ((UInt64(1) << shift) - 1) == 0,
    index < UInt64(capacity), registerValue >> (shift + indexBits) == 0
  else { return nil }
  return UInt32(index)
}

/// Encode the byte-offset value written to IQT when `index` is the next
/// unwritten ring position. Hardware consumes entries until head reaches this
/// position, so writing the position after the last published entry commits
/// every descriptor before it.
@_semantics("tarwin.context.any")
public func x64VtdInvalidationQueueTail(
  index: UInt32, capacity: UInt32, wideDescriptors: Bool
) -> UInt64? {
  guard capacity != 0, index < capacity else { return nil }
  return UInt64(index) << (wideDescriptors ? 5 : 4)
}

/// One 128-bit queued-invalidation descriptor. The upper 128 bits of a
/// wide-descriptor queue are architectural zero for the forms here; Tarwin's
/// legacy interrupt-remapping profile uses the 128-bit queue form.
public struct X64VtdQueuedInvalidationDescriptor: Equatable, Sendable {
  public let low: UInt64
  public let high: UInt64

  @_semantics("tarwin.context.any")
  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }

  /// Invalidate every cached interrupt-remapping entry. This is exact after
  /// replacing the table pointer and otherwise broader than ordinary entry
  /// replacement requires.
  public static var allInterruptEntries: Self {
    Self(low: 4, high: 0)
  }

  /// Invalidate exactly one cached interrupt-remapping entry after the
  /// caller has rewritten the memory entry. Index mask zero names exactly
  /// `index`; broader masks are composition policy and are not invented by
  /// this primitive.
  @_semantics("tarwin.context.any")
  public static func interruptEntry(_ index: UInt16) -> Self {
    Self(low: 4 | (UInt64(1) << 4) | (UInt64(index) << 32), high: 0)
  }

  /// Completion marker ordered after the invalidation descriptors before it
  /// in the ring. The hardware writes the 32-bit token at `statusAddress`;
  /// bit five is status-write. Bit six is the fence, which also keeps any
  /// later descriptor from being processed before this wait completes.
  @_semantics("tarwin.context.any")
  public static func wait(
    token: UInt32, statusAddress: UInt64, hostAddressBits: UInt8
  ) -> Self? {
    guard (32...52).contains(hostAddressBits), statusAddress != 0,
      statusAddress & 3 == 0, statusAddress < (UInt64(1) << UInt64(hostAddressBits))
    else { return nil }
    return Self(
      low: 5 | (UInt64(1) << 5) | (UInt64(1) << 6) | (UInt64(token) << 32),
      high: statusAddress)
  }
}

/// Serialize one 16-byte queued-invalidation descriptor at a validated ring
/// index. The caller publishes all descriptors before moving IQT and owns
/// ring memory lifetime.
// Invariant: The guards proved `index < capacity`, a non-nil base and that
// the ring holds the 16 bytes at `index * 16`; both words are stored inside
// them. The caller owns the ring and the unit cannot consume entries whose
// tail has not yet been published.
@_semantics("tarwin.context.any")
public func x64WriteQueuedInvalidationDescriptor(
  into ring: UnsafeMutableRawBufferPointer,
  descriptor: X64VtdQueuedInvalidationDescriptor,
  index: UInt32,
  capacity: UInt32
) -> Bool {
  guard index < capacity, capacity != 0, let base = ring.baseAddress else { return false }
  let byteOffset = UInt64(index) * 16
  guard byteOffset <= UInt64(Int.max), ring.count >= Int(byteOffset) + 16 else { return false }
  unsafe base.storeBytes(of: descriptor.low.littleEndian, toByteOffset: Int(byteOffset), as: UInt64.self)
  unsafe base.storeBytes(of: descriptor.high.littleEndian, toByteOffset: Int(byteOffset) + 8, as: UInt64.self)
  return true
}

/// A cold start never takes over a unit whose table, remapping or compatible
/// interrupt pass-through is already active. Other translation state is not
/// part of interrupt-remapping admission.
@_semantics("tarwin.context.any")
public func x64VtdColdInterruptRemappingStatus(_ status: UInt32) -> Bool {
  status & (X64VtdGlobalControl.interruptRemappingEnable
    | X64VtdGlobalControl.setInterruptRemappingTablePointer
    | X64VtdGlobalControl.compatibilityFormatInterrupts) == 0
}

/// Encode IRTA for a contiguous table of `1 << indexBits` 16-byte entries.
/// Bits zero through three are the architectural size field, bit eleven is
/// extended interrupt mode, and the base begins at bit twelve. The physical
/// table and its whole extent must fit the unit's host-address-width evidence.
@_semantics("tarwin.context.any")
public func x64VtdInterruptRemappingTablePointer(
  physical: UInt64,
  indexBits: UInt8,
  hostAddressBits: UInt8,
  x2APIC: Bool
) -> UInt64? {
  guard (1...16).contains(indexBits), (32...52).contains(hostAddressBits),
    physical != 0, physical & 4095 == 0
  else { return nil }
  let bytes = UInt64(16) << UInt64(indexBits)
  let limit = UInt64(1) << UInt64(hostAddressBits)
  guard physical < limit, bytes - 1 <= limit - 1 - physical else { return nil }
  return physical | UInt64(indexBits - 1) | ((x2APIC ? UInt64(1) : 0) << 11)
}

/// Compose one serialized global-command write from the currently observed
/// status. Persistent state remains at the status value while every one-shot
/// request bit is dropped before the new request is added. This preserves the
/// distinction between a command completion bit and the next desired control
/// word rather than accidentally reissuing an older one-shot operation.
@_semantics("tarwin.context.any")
public func x64VtdGlobalCommand(
  status: UInt32, request: X64VtdInterruptRemappingRequest
) -> UInt32 {
  (status & ~X64VtdGlobalControl.oneShotRequests) | request.rawValue
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// A mapped VT-d register window. `base` is the kernel virtual address of
  /// the unit's device memory; the caller owns mapping lifetime and unit-wide
  /// serialization. No access here uses the queue interface: cold interrupt
  /// remapping is available before queued invalidation exists.
  public struct X64VtdMMIO: ~Copyable {
    public let base: UInt64
    public let la57: Bool

    @_semantics("tarwin.context.any")
    public init?(base: UInt64, la57: Bool) {
      guard base <= UInt64.max - X64VtdRegister.interruptRemappingTable - 7,
        x64MMIOAccessValid(base, width: 4, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.capability, width: 8, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.extendedCapability, width: 8, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.globalCommand, width: 4, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.globalStatus, width: 4, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.rootTableAddress, width: 8, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.invalidationQueueHead, width: 8, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.invalidationQueueTail, width: 8, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.invalidationQueueAddress, width: 8, la57: la57),
        x64MMIOAccessValid(base + X64VtdRegister.interruptRemappingTable, width: 8, la57: la57)
      else { return nil }
      self.base = base
      self.la57 = la57
    }

    @_semantics("tarwin.context.any")
    private func read32(at offset: UInt64) -> UInt32? {
      x64MMIORead32(address: base + offset, la57: la57)
    }

    @_semantics("tarwin.context.any")
    private func read64(at offset: UInt64) -> UInt64? {
      x64MMIORead64(address: base + offset, la57: la57)
    }

    @_semantics("tarwin.context.any")
    private func write32(at offset: UInt64, _ value: UInt32) -> Bool {
      x64MMIOWrite32(address: base + offset, value: value, la57: la57)
    }

    @_semantics("tarwin.context.any")
    private func write64(at offset: UInt64, _ value: UInt64) -> Bool {
      x64MMIOWrite64(address: base + offset, value: value, la57: la57)
    }

    @_semantics("tarwin.context.any")
    public func capability() -> UInt64? {
      read64(at: X64VtdRegister.capability)
    }

    @_semantics("tarwin.context.any")
    public func extendedCapabilities() -> UInt64? {
      read64(at: X64VtdRegister.extendedCapability)
    }

    @_semantics("tarwin.context.any")
    public func globalStatus() -> UInt32? {
      read32(at: X64VtdRegister.globalStatus)
    }

    @_semantics("tarwin.context.any")
    public func invalidationQueueHead() -> UInt64? {
      read64(at: X64VtdRegister.invalidationQueueHead)
    }

    @_semantics("tarwin.context.any")
    public func invalidationQueueTail() -> UInt64? {
      read64(at: X64VtdRegister.invalidationQueueTail)
    }

    @_semantics("tarwin.context.any")
    public func invalidationQueueAddress() -> UInt64? {
      read64(at: X64VtdRegister.invalidationQueueAddress)
    }

    /// Publish a validated IQA value. Composition proves the effective
    /// pointer after activating the empty queue and before publishing the
    /// first tail; with head and tail zero activation cannot consume a
    /// descriptor, so the proof is ordered before anything can be affected.
    @_semantics("tarwin.context.any")
    public func writeInvalidationQueueAddress(_ pointer: UInt64) -> Bool {
      write64(at: X64VtdRegister.invalidationQueueAddress, pointer)
    }

    @_semantics("tarwin.context.any")
    public func writeInvalidationQueueTail(_ tail: UInt64) -> Bool {
      write64(at: X64VtdRegister.invalidationQueueTail, tail)
    }

    @_semantics("tarwin.context.any")
    public func queuedInvalidationEnabled() -> Bool? {
      guard let status = globalStatus() else { return nil }
      return status & X64VtdGlobalControl.queuedInvalidationEnable != 0
    }

    @_semantics("tarwin.context.any")
    public func interruptRemappingTablePointer() -> UInt64? {
      read64(at: X64VtdRegister.interruptRemappingTable)
    }

    /// Publish a validated IRTA value and prove it by readback before the
    /// caller issues the set-table global command.
    @_semantics("tarwin.context.any")
    public func writeInterruptRemappingTablePointer(_ pointer: UInt64) -> Bool {
      guard write64(at: X64VtdRegister.interruptRemappingTable, pointer),
        let readback = interruptRemappingTablePointer()
      else { return false }
      return readback == pointer
    }

    /// Issue one of the two cold interrupt-remapping global commands. The
    /// caller polls GSTS with the matching status bit because completion is
    /// asynchronous device state, not the MMIO store itself.
    @_semantics("tarwin.context.any")
    public func request(_ request: X64VtdInterruptRemappingRequest) -> Bool {
      guard let status = globalStatus() else { return false }
      return write32(
        at: X64VtdRegister.globalCommand,
        x64VtdGlobalCommand(status: status, request: request))
    }

    @_semantics("tarwin.context.any")
    public func interruptRemappingTableActive() -> Bool? {
      guard let status = globalStatus() else { return nil }
      return status & X64VtdGlobalControl.setInterruptRemappingTablePointer != 0
    }

    @_semantics("tarwin.context.any")
    public func interruptRemappingEnabled() -> Bool? {
      guard let status = globalStatus() else { return nil }
      return status & X64VtdGlobalControl.interruptRemappingEnable != 0
    }


    /// Read the legacy root-table pointer. The value is write/readback
    /// evidence only; `x64VtdRootTablePointer` must already have validated
    /// the table extent before publication.
    @_semantics("tarwin.context.any")
    public func rootTablePointer() -> UInt64? {
      read64(at: X64VtdRegister.rootTableAddress)
    }

    /// Publish a validated legacy root-table pointer and prove it by
    /// readback before composition issues the set-root-table command.
    @_semantics("tarwin.context.any")
    public func writeRootTablePointer(_ pointer: UInt64) -> Bool {
      guard write64(at: X64VtdRegister.rootTableAddress, pointer),
        let readback = rootTablePointer()
      else { return false }
      return readback == pointer
    }

    /// Issue one cold DMA-translation global command. Completion is the
    /// matching GSTS bit, never the MMIO store itself.
    @_semantics("tarwin.context.any")
    public func request(_ request: X64VtdTranslationRequest) -> Bool {
      guard let status = globalStatus() else { return false }
      return write32(
        at: X64VtdRegister.globalCommand,
        x64VtdTranslationCommand(status: status, request: request))
    }

    @_semantics("tarwin.context.any")
    public func rootTablePointerActive() -> Bool? {
      guard let status = globalStatus() else { return nil }
      return status & X64VtdGlobalControl.setRootTablePointer != 0
    }

    @_semantics("tarwin.context.any")
    public func translationEnabled() -> Bool? {
      guard let status = globalStatus() else { return nil }
      return status & X64VtdGlobalControl.translationEnable != 0
    }
  }
#endif
