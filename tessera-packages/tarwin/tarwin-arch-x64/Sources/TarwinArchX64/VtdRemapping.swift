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
  public static let interruptRemappingTable: UInt64 = 0xb8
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
    public func extendedCapabilities() -> UInt64? {
      read64(at: X64VtdRegister.extendedCapability)
    }

    @_semantics("tarwin.context.any")
    public func globalStatus() -> UInt32? {
      read32(at: X64VtdRegister.globalStatus)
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
  }
#endif
