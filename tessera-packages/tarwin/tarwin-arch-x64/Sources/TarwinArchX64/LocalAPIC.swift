/// Local-x2APIC encoding and exact MSR operations. Vector allocation,
/// interrupt-object dispatch and CPU serialization are composition work.
public enum X64LocalVector {
  /// APIC software-enable and the optional EOI-broadcast suppression bit in
  /// the spurious-vector register. The spurious vector itself is architectural
  /// interrupt vector space, so exception vectors below 32 are invalid.
  @_semantics("tarwin.context.any")
  public static func spuriousValue(vector: UInt8, suppressEOIBroadcast: Bool = true) -> UInt64? {
    guard vector >= 32 else { return nil }
    return UInt64(vector) | (1 << 8) | ((suppressEOIBroadcast ? UInt64(1) : 0) << 12)
  }
}

public enum X64LVTimerMode: UInt64, Sendable {
  case oneShot = 0
  case periodic = 1
  case tscDeadline = 2
}

/// Encode an LVT timer entry. Timer mode occupies bits 18:17 and bit 16 is
/// the mask; all other delivery/status bits are zero for Tarwin's fixed timer.
@_semantics("tarwin.context.any")
public func x64LVTimerEntry(vector: UInt8, mode: X64LVTimerMode, masked: Bool) -> UInt64? {
  guard vector >= 32 else { return nil }
  return UInt64(vector) | ((masked ? UInt64(1) : 0) << 16) | (mode.rawValue << 17)
}

/// Encode a fixed or NMI LVT entry for thermal, performance, LINT and error
/// inputs. Polarity and trigger participate only in wired LINT entries; the
/// caller passes the firmware-polarity facts for those pins and zero values
/// otherwise.
@_semantics("tarwin.context.any")
public func x64LVTEntry(
  vector: UInt8,
  deliveryMode: X64InterruptDeliveryMode = .fixed,
  masked: Bool = true,
  polarity: X64InterruptPolarity = .high,
  trigger: X64InterruptTrigger = .edge
) -> UInt64? {
  guard deliveryMode == .fixed || deliveryMode == .nmi || deliveryMode == .extINT
  else { return nil }
  if deliveryMode == .fixed {
    guard vector >= 32 else { return nil }
  } else {
    guard vector == 0 else { return nil }
  }
  return UInt64(vector)
    | (deliveryMode.rawValue << 8)
    | (polarity.rawValue << 13)
    | (trigger.rawValue << 15)
    | ((masked ? UInt64(1) : 0) << 16)
}

/// x2APIC MSR operation boundary used only in the freestanding kernel.
#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Enable the local APIC in x2APIC mode. There is no fallback to xAPIC:
  /// Tarwin's hardware requirement makes x2APIC mandatory.
  @_semantics("tarwin.context.any")
  public func x64EnableX2APIC() -> Bool {
    let initial = x64MSR(X64X2APICMSR.apicBase)
    x64WriteMSR(
      X64X2APICMSR.apicBase,
      initial | X64APICBase.x2APICEnable | X64APICBase.apicGlobalEnable)
    return X64APICBase.tarwinStateValid(x64MSR(X64X2APICMSR.apicBase))
  }

  @_semantics("tarwin.context.any")
  public func x64LocalAPICID() -> UInt32 {
    UInt32(truncatingIfNeeded: x64MSR(X64X2APICMSR.apicID))
  }

  /// Program the spurious-vector register after all LVT inputs have been
  /// masked. This exact order is owned by boot composition; the primitive
  /// refuses architectural exception vectors.
  @_semantics("tarwin.context.any")
  public func x64InstallSpuriousVector(_ vector: UInt8, suppressEOIBroadcast: Bool = true) -> Bool {
    guard let value = X64LocalVector.spuriousValue(
      vector: vector, suppressEOIBroadcast: suppressEOIBroadcast)
    else { return false }
    x64WriteMSR(X64X2APICMSR.spuriousVector, value)
    return (x64MSR(X64X2APICMSR.spuriousVector) & 0x11ff) == (value & 0x11ff)
  }

  /// Issue one validated x2APIC command. x2APIC ICR writes are single atomic
  /// 64-bit MSR operations and do not expose the xAPIC delivery-status bit.
  @_semantics("tarwin.context.any")
  public func x64SendInterruptCommand(_ command: X64InterruptCommand) {
    x64WriteMSR(X64X2APICMSR.interruptCommand, command.value)
  }

  /// Signal this CPU through the architectural self-IPI MSR.
  @_semantics("tarwin.context.any")
  public func x64SendSelfIPI(vector: UInt8) -> Bool {
    guard x64SelfIPIVectorValid(vector) else { return false }
    x64WriteMSR(X64X2APICMSR.selfIPI, UInt64(vector))
    return true
  }

  /// End the in-service interrupt. The vector is already implicit in the
  /// local APIC's ISR; device completion policy decides when this may run.
  @_semantics("tarwin.context.any")
  public func x64EndOfInterrupt() {
    x64WriteMSR(X64X2APICMSR.eoi, 0)
  }
#endif
