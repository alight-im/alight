/// Wired interrupt routing through an x64 IOAPIC.
///
/// A wired interrupt is controller state, not an MSI translation: its pin,
/// trigger and polarity come from firmware interrupt routing evidence, while
/// its vector or interrupt-remapping index is kernel composition state. This
/// file owns architectural admission, redirection-entry masking and exact
/// live IOAPIC indirect-register programming. Interrupt-object binding,
/// device acknowledgement, CPU placement and serialisation against other
/// controller owners remain composition responsibilities.

/// One wired input admitted against the redirection-entry count the IOAPIC
/// itself reported. Polarity and trigger are firmware facts: normalising them
/// would deliver or lose interrupts on machines whose pins are not ISA-like.
public struct X64IOAPICWiredInterrupt: Equatable, Sendable {
  public let pin: UInt8
  public let polarity: X64InterruptPolarity
  public let trigger: X64InterruptTrigger

  @_semantics("tarwin.context.any")
  public init?(
    pin: UInt8,
    maximumPins: UInt8,
    polarity: X64InterruptPolarity,
    trigger: X64InterruptTrigger
  ) {
    guard pin < maximumPins else { return nil }
    self.pin = pin
    self.polarity = polarity
    self.trigger = trigger
  }
}

/// Change only an IOAPIC redirection low dword's mask bit. Delivery status
/// and remote-IRR are hardware state, and every other routing bit belongs to
/// the programmed entry.
@_semantics("tarwin.context.any")
public func x64IOAPICRedirectionWithMask(_ low: UInt32, masked: Bool) -> UInt32 {
  (low & ~UInt32(1 << 16)) | ((masked ? UInt32(1) : 0) << 16)
}

@_semantics("tarwin.context.any")
public func x64IOAPICRedirectionMasked(_ low: UInt32) -> Bool { low & (1 << 16) != 0 }

@_semantics("tarwin.context.any")
public func x64IOAPICRedirectionDeliveryInProgress(_ low: UInt32) -> Bool {
  low & (1 << 12) != 0
}

@_semantics("tarwin.context.any")
public func x64IOAPICRedirectionRemoteIRR(_ low: UInt32) -> Bool {
  low & (1 << 14) != 0
}

/// Whether a read-back redirection entry proves the programmed write. Bits
/// 12 and 14 are read-only live delivery state and may legitimately differ;
/// every other bit, including vector, route format, polarity, trigger and
/// mask, must be exactly what was written.
@_semantics("tarwin.context.any")
public func x64IOAPICRedirectionProgrammed(
  writtenLow: UInt32,
  writtenHigh: UInt32,
  readLow: UInt32,
  readHigh: UInt32
) -> Bool {
  let liveState = (UInt32(1) << 12) | (UInt32(1) << 14)
  return readHigh == writtenHigh && (readLow & ~liveState) == (writtenLow & ~liveState)
}

/// The redirection table entry of one wired interrupt in either direct or
/// interrupt-remappable form. Construction preserves the distinction in the
/// exact architectural bits; consumers do not reinterpret one form as the
/// other. Direct format exists for firmware compatibility and bring-up only:
/// device routing uses the remappable form and its referenced VT-d entry.
public struct X64IOAPICRoute: Equatable, Sendable {
  public let low: UInt32
  public let high: UInt32

  @_semantics("tarwin.context.any")
  public init(direct entry: X64IOAPICRedirectionEntry) {
    low = entry.low
    high = entry.high
  }

  @_semantics("tarwin.context.any")
  public init(remapped entry: X64IOAPICRemappableRedirectionEntry) {
    low = entry.low
    high = entry.high
  }

  /// A direct-format route for compatibility inspection and early platform
  /// bring-up. Tarwin device routing is the remappable form below because
  /// interrupt remapping is mandatory; this direct form cannot name an x2APIC
  /// destination wider than the legacy eight-bit field and is never the device
  /// representation. The pin supplies polarity and trigger; vector,
  /// destination mode and destination remain platform policy.
  @_semantics("tarwin.context.any")
  public static func compatibilityDirect(
    wired: X64IOAPICWiredInterrupt,
    vector: UInt8,
    deliveryMode: X64InterruptDeliveryMode = .fixed,
    logicalDestination: Bool = false,
    masked: Bool = true,
    destination: UInt8
  ) -> X64IOAPICRoute? {
    guard let entry = X64IOAPICRedirectionEntry(
      vector: vector,
      deliveryMode: deliveryMode,
      logicalDestination: logicalDestination,
      polarity: wired.polarity,
      trigger: wired.trigger,
      masked: masked,
      destination: destination)
    else { return nil }
    return X64IOAPICRoute(direct: entry)
  }

  /// The remappable route for one wired interrupt. Its vector and destination
  /// live in the referenced VT-d interrupt-remapping table entry, never in
  /// this IOAPIC entry.
  @_semantics("tarwin.context.any")
  public static func remapped(
    wired: X64IOAPICWiredInterrupt,
    subhandle: UInt8,
    interruptRemappingIndex: UInt16,
    masked: Bool = true
  ) -> X64IOAPICRoute {
    X64IOAPICRoute(
      remapped: X64IOAPICRemappableRedirectionEntry(
        subhandle: subhandle,
        polarity: wired.polarity,
        trigger: wired.trigger,
        masked: masked,
        interruptRemappingIndex: interruptRemappingIndex))
  }

  @_semantics("tarwin.context.any")
  public func replacingMask(_ masked: Bool) -> X64IOAPICRoute {
    X64IOAPICRoute(low: x64IOAPICRedirectionWithMask(low, masked: masked), high: high)
  }

  @_semantics("tarwin.context.any")
  private init(low: UInt32, high: UInt32) {
    self.low = low
    self.high = high
  }
}

/// One redirection entry exactly as read. The status projections are live
/// hardware facts rather than proof of what was programmed.
public struct X64IOAPICObservedRedirection: Equatable, Sendable {
  public let low: UInt32
  public let high: UInt32

  @_semantics("tarwin.context.any")
  public init(low: UInt32, high: UInt32) {
    self.low = low
    self.high = high
  }

  @_semantics("tarwin.context.any")
  public var masked: Bool { x64IOAPICRedirectionMasked(low) }
  @_semantics("tarwin.context.any")
  public var deliveryInProgress: Bool { x64IOAPICRedirectionDeliveryInProgress(low) }
  @_semantics("tarwin.context.any")
  public var remoteIRR: Bool { x64IOAPICRedirectionRemoteIRR(low) }
}

/// The IOAPIC versions whose memory window implements the direct EOI
/// register. Earlier controllers use only the local-APIC EOI for edge input.
@_semantics("tarwin.context.any")
public func x64IOAPICEOIRegisterImplemented(_ version: X64IOAPICVersion) -> Bool {
  version.version >= 0x20
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// A mapped IOAPIC indirect-register window. `base` is the kernel virtual
  /// address of device memory; the caller owns mapping lifetime and serializes
  /// each select/data sequence against other users of the same controller.
  public struct X64IOAPICMMIO: ~Copyable {
    public let base: UInt64
    public let la57: Bool

    @_semantics("tarwin.context.any")
    public init?(base: UInt64, la57: Bool) {
      guard base <= UInt64.max - X64IOAPICWindow.eoi - 3,
        x64MMIOAccessValid(base, width: 4, la57: la57),
        x64MMIOAccessValid(base + X64IOAPICWindow.registerData, width: 4, la57: la57),
        x64MMIOAccessValid(base + X64IOAPICWindow.eoi, width: 4, la57: la57)
      else { return nil }
      self.base = base
      self.la57 = la57
    }

    @_semantics("tarwin.context.any")
    private func read32(at offset: UInt64) -> UInt32? {
      x64MMIORead32(address: base + offset, la57: la57)
    }

    @_semantics("tarwin.context.any")
    private func write32(at offset: UInt64, _ value: UInt32) -> Bool {
      x64MMIOWrite32(address: base + offset, value: value, la57: la57)
    }

    /// Read one indirect register. The select write and window read are one
    /// architectural sequence; the caller holds the controller serialisation
    /// that keeps another writer from changing the select register between
    /// them.
    @_semantics("tarwin.context.any")
    public func readRegister(_ register: UInt32) -> UInt32? {
      guard register <= 0xff,
        write32(at: X64IOAPICWindow.registerSelect, register)
      else { return nil }
      return read32(at: X64IOAPICWindow.registerData)
    }

    /// Write one indirect register. Redirection programming normally uses
    /// `program(route:pin:maximumPins:)`, whose ordering never exposes an
    /// unmasked half-updated route.
    @_semantics("tarwin.context.any")
    public func writeRegister(_ register: UInt32, _ value: UInt32) -> Bool {
      guard register <= 0xff,
        write32(at: X64IOAPICWindow.registerSelect, register)
      else { return false }
      return write32(at: X64IOAPICWindow.registerData, value)
    }

    @_semantics("tarwin.context.any")
    public func version() -> X64IOAPICVersion? {
      guard let rawValue = readRegister(X64IOAPICRegister.version) else { return nil }
      return X64IOAPICVersion(rawValue: rawValue)
    }

    @_semantics("tarwin.context.any")
    public func redirection(pin: UInt8, maximumPins: UInt8)
      -> X64IOAPICObservedRedirection?
    {
      guard let lowRegister = X64IOAPICRegister.redirectionLow(
        pin: pin, maximumPins: maximumPins),
        let highRegister = X64IOAPICRegister.redirectionHigh(
          pin: pin, maximumPins: maximumPins),
        let low = readRegister(lowRegister),
        let high = readRegister(highRegister)
      else { return nil }
      return X64IOAPICObservedRedirection(low: low, high: high)
    }

    /// Install one complete route. The low dword is first written masked,
    /// the destination/format high dword follows, and the caller's final low
    /// dword completes the entry. A half-updated route is therefore never
    /// unmasked, even when replacing a live direct route with a remapped one.
    /// Readback ignores only the two architecturally live status bits.
    @_semantics("tarwin.context.any")
    public func program(
      route: X64IOAPICRoute,
      pin: UInt8,
      maximumPins: UInt8
    ) -> Bool {
      guard let lowRegister = X64IOAPICRegister.redirectionLow(
        pin: pin, maximumPins: maximumPins),
        let highRegister = X64IOAPICRegister.redirectionHigh(
          pin: pin, maximumPins: maximumPins),
        writeRegister(lowRegister, x64IOAPICRedirectionWithMask(route.low, masked: true)),
        writeRegister(highRegister, route.high),
        writeRegister(lowRegister, route.low),
        let observed = redirection(pin: pin, maximumPins: maximumPins)
      else { return false }
      return x64IOAPICRedirectionProgrammed(
        writtenLow: route.low, writtenHigh: route.high,
        readLow: observed.low, readHigh: observed.high)
    }

    /// Mask or unmask one input while leaving its complete route and live
    /// status bits untouched. Readback proves the mask bit because writes to
    /// redirection bits are asynchronous controller state changes, not CPU
    /// stores to ordinary memory.
    @_semantics("tarwin.context.any")
    public func setMasked(pin: UInt8, maximumPins: UInt8, masked: Bool) -> Bool {
      guard let lowRegister = X64IOAPICRegister.redirectionLow(
        pin: pin, maximumPins: maximumPins),
        let observed = redirection(pin: pin, maximumPins: maximumPins)
      else { return false }
      let updated = x64IOAPICRedirectionWithMask(observed.low, masked: masked)
      guard updated != observed.low else { return observed.masked == masked }
      guard writeRegister(lowRegister, updated),
        let readback = redirection(pin: pin, maximumPins: maximumPins)
      else { return false }
      return readback.masked == masked
    }

    /// Write the controller's direct EOI register for a level-triggered
    /// redirection input. This is separate from the local-APIC EOI and is
    /// implemented only by newer IOAPIC versions; unsupported hardware and
    /// architectural exception vectors answer false without an access.
    @_semantics("tarwin.context.any")
    public func endOfInterrupt(vector: UInt8) -> Bool {
      guard vector >= 32,
        let version = version(),
        x64IOAPICEOIRegisterImplemented(version)
      else { return false }
      return write32(at: X64IOAPICWindow.eoi, UInt32(vector))
    }
  }
#endif
