#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import TarwinArchX64

  /// Runtime access to x64's fixed ACPI event registers. The interface is
  /// deliberately separate from the sleeping-state port: runtime dispatch is
  /// interrupt-context evidence consumption, while sleep entry owns the
  /// pre-entry clear and total wake arming. Both use the same exact system
  /// I/O and MMIO width rules, so this type is the shared access mechanism
  /// for those ports inside the module.
  ///
  /// Every access is validated immediately before it is issued. Validation
  /// is not merely discovery-time GAS evidence: system-memory addresses are
  /// kernel virtual mappings whose canonical form depends on whether the
  /// machine uses four- or five-level paging, and a system-I/O access must
  /// not wrap the end of the port space. Byte-wide firmware access accesses
  /// a complete sixteen-bit PM1 register as ascending low and high bytes;
  /// wider firmware access is one exact sixteen-bit access. Fixed GPE
  /// registers are byte wide regardless of the block base's access-size
  /// evidence.
  @safe struct X64ACPIFixedRegisterInterface: Sendable {
    let la57: Bool

    init(la57: Bool) {
      self.la57 = la57
    }

    @_semantics("tarwin.context.any")
    func portAt(_ port: UInt16, byteOffset: UInt16) -> UInt16? {
      let address = UInt32(port) + UInt32(byteOffset)
      guard address <= UInt32(UInt16.max) else { return nil }
      return UInt16(address)
    }

    @_semantics("tarwin.context.any")
    func mappedAt(_ mapped: UInt64, byteOffset: UInt16) -> UInt64? {
      let (address, overflow) = mapped.addingReportingOverflow(UInt64(byteOffset))
      return overflow ? nil : address
    }

    /// Whether one byte access can be performed at a fixed-block byte
    /// offset in the machine's actual paging mode.
    @_semantics("tarwin.context.any")
    func byteAccessValid(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16
    ) -> Bool {
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return false }
        return x64PortAccessValid(address, width: 1)
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return false }
        return x64MMIOAccessValid(address, width: 1, la57: la57)
      }
    }

    /// Whether one naturally aligned sixteen-bit access can be performed at
    /// a fixed-block byte offset in the machine's actual paging mode.
    @_semantics("tarwin.context.any")
    func wordAccessValid(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16
    ) -> Bool {
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return false }
        return x64PortAccessValid(address, width: 2)
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return false }
        return x64MMIOAccessValid(address, width: 2, la57: la57)
      }
    }

    /// Whether the complete sixteen-bit PM1 register at `byteOffset` can be
    /// accessed in the block's firmware-selected byte or word form.
    @_semantics("tarwin.context.any")
    func pm1AccessValid(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt8
    ) -> Bool {
      let offset = UInt16(byteOffset)
      let accessBytes: UInt8
      switch access {
      case .port(_, let bytes): accessBytes = bytes
      case .memory(_, _, let bytes): accessBytes = bytes
      }
      if accessBytes == 1 {
        return byteAccessValid(access, byteOffset: offset)
          && byteAccessValid(access, byteOffset: offset + 1)
      }
      return wordAccessValid(access, byteOffset: offset)
    }

    @_semantics("tarwin.context.any")
    func readByte(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16
    ) -> UInt8? {
      guard byteAccessValid(access, byteOffset: byteOffset) else { return nil }
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return nil }
        return x64PortRead8(address)
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return nil }
        return x64MMIORead8(address: address, la57: la57)
      }
    }

    @_semantics("tarwin.context.any")
    @discardableResult
    func writeByte(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16, value: UInt8
    ) -> Bool {
      guard byteAccessValid(access, byteOffset: byteOffset) else { return false }
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return false }
        x64PortWrite8(address, value)
        return true
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return false }
        return x64MMIOWrite8(address: address, value: value, la57: la57)
      }
    }

    /// Read one sixteen-bit PM1 event register. Firmware's byte form reads
    /// ascending low and high bytes because every event status and enable
    /// bit is significant; word form is one exact sixteen-bit read.
    @_semantics("tarwin.context.any")
    func readPM1Register(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt8
    ) -> UInt16? {
      guard pm1AccessValid(access, byteOffset: byteOffset) else { return nil }
      let offset = UInt16(byteOffset)
      switch access {
      case .port(let port, let accessBytes):
        if accessBytes == 1 {
          guard let low = readByte(access, byteOffset: offset),
            let high = readByte(access, byteOffset: offset + 1)
          else { return nil }
          return UInt16(low) | UInt16(high) << 8
        }
        guard let address = portAt(port, byteOffset: offset) else { return nil }
        return x64PortRead16(address)
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          guard let low = readByte(access, byteOffset: offset),
            let high = readByte(access, byteOffset: offset + 1)
          else { return nil }
          return UInt16(low) | UInt16(high) << 8
        }
        guard let address = mappedAt(mapped, byteOffset: offset) else { return nil }
        return x64MMIORead16(address: address, la57: la57)
      }
    }

    /// Write one sixteen-bit PM1 event register. Firmware's byte form
    /// writes ascending low and high bytes. Both accesses are validated
    /// before either one, so a width or mapping refusal does not become a
    /// partial register write.
    @_semantics("tarwin.context.any")
    @discardableResult
    func writePM1Register(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt8, value: UInt16
    ) -> Bool {
      guard pm1AccessValid(access, byteOffset: byteOffset) else { return false }
      let offset = UInt16(byteOffset)
      switch access {
      case .port(let port, let accessBytes):
        if accessBytes == 1 {
          guard writeByte(access, byteOffset: offset, value: UInt8(truncatingIfNeeded: value)),
            writeByte(access, byteOffset: offset + 1, value: UInt8(truncatingIfNeeded: value >> 8))
          else { return false }
          return true
        }
        guard let address = portAt(port, byteOffset: offset) else { return false }
        return x64PortWrite16(address, value)
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          guard writeByte(access, byteOffset: offset, value: UInt8(truncatingIfNeeded: value)),
            writeByte(access, byteOffset: offset + 1, value: UInt8(truncatingIfNeeded: value >> 8))
          else { return false }
          return true
        }
        guard let address = mappedAt(mapped, byteOffset: offset) else { return false }
        return x64MMIOWrite16(address: address, value: value, la57: la57)
      }
    }
  }

  /// The embedded x64 runtime fixed-event port over the machine's validated
  /// fixed PM1 event blocks and optional fixed GPE blocks. This is the port
  /// behind one SCI assertion: it performs the register accesses and the
  /// exact scan-consume-clear ordering, while interrupt-controller masking
  /// and EOI, AML method invocation and power-policy interpretation remain
  /// composition work outside the port.
  ///
  /// Runtime arming is deliberately per event. Unlike sleep entry, which
  /// makes wake arming total, an SCI already carries runtime events whose
  /// sibling enables must survive unchanged. A fixed-event program operation
  /// therefore reads the logical enable word, revises exactly one bit and
  /// writes every described partition; a fixed-GPE program operation does
  /// the same in its one byte. False means the read half of that revision
  /// could not be performed and no write was issued.
  ///
  /// Dispatch is one pass per SCI assertion. It does not preflight the whole
  /// register surface because dispatch is not a point-of-no-return write:
  /// unreadable evidence is reported exactly as absent fixed evidence or GPE
  /// scan gaps, never silently interpreted as zero. Every individual access
  /// is still revalidated immediately before use. The SCI is level
  /// triggered, so evidence still pending or latched again after one pass
  /// raises the next assertion; looping here could trap interrupt context on
  /// a stuck level input.
  @safe public struct X64ACPIFixedEventPort: Sendable {
    private let events: X64ACPIPM1EventBlocks
    private let gpes: X64ACPICPEBlocks?
    private let access: X64ACPIFixedRegisterInterface

    public init(
      events: X64ACPIPM1EventBlocks,
      gpes: X64ACPICPEBlocks? = nil,
      la57: Bool
    ) {
      self.events = events
      self.gpes = gpes
      self.access = X64ACPIFixedRegisterInterface(la57: la57)
    }

    @_semantics("tarwin.context.any")
    private func pm1EnableAccessValid() -> Bool {
      guard access.pm1AccessValid(events.pm1a, byteOffset: events.enableByteOffset)
      else { return false }
      if let pm1b = events.pm1b {
        guard access.pm1AccessValid(pm1b, byteOffset: events.enableByteOffset)
        else { return false }
      }
      return true
    }

    @_semantics("tarwin.context.any")
    private func gpeEnableAccessValid(
      _ block: X64ACPICPEBlock, byteIndex: UInt8
    ) -> Bool {
      access.byteAccessValid(
        block.access,
        byteOffset: UInt16(block.enableByteOffset) + UInt16(byteIndex))
    }

    /// Arm or disarm one runtime fixed PM1 event while preserving every
    /// sibling enable exactly. False means the logical enable word could not
    /// be read through the described partitions and no write was issued.
    @_semantics("tarwin.context.any")
    @discardableResult
    public func programFixedEvent(_ event: X64ACPIPM1FixedEvent, armed: Bool) -> Bool {
      guard pm1EnableAccessValid() else { return false }
      return x64ProgramACPIPM1FixedEvent(
        pm1: events, event: event, armed: armed,
        read: { access.readPM1Register($0, byteOffset: $1) },
        write: { _ = access.writePM1Register($0, byteOffset: $1, value: $2) })
    }

    /// Arm or disarm one fixed general-purpose event while preserving the
    /// other seven enables in its byte exactly. False means the event is not
    /// in the machine's fixed GPE number space or its enable byte could not
    /// be read; no write was issued in either case.
    @_semantics("tarwin.context.any")
    @discardableResult
    public func programGPE(_ gpe: UInt16, armed: Bool) -> Bool {
      guard let gpes, let location = gpes.location(gpe: gpe) else { return false }
      let block: X64ACPICPEBlock
      switch location.block {
      case .gpe0:
        guard let gpe0 = gpes.gpe0 else { return false }
        block = gpe0
      case .gpe1:
        guard let gpe1 = gpes.gpe1 else { return false }
        block = gpe1
      }
      guard gpeEnableAccessValid(block, byteIndex: location.byteIndex) else { return false }
      return x64ProgramACPICPEEvent(
        gpes, at: location, armed: armed,
        read: { access.readByte($0, byteOffset: UInt16($1)) },
        write: { _ = access.writeByte($0, byteOffset: UInt16($1), value: $2) })
    }

    /// Dispatch one SCI assertion's fixed PM1 events and fixed GPE events in
    /// the composed order of `x64DispatchACPIEvents`: fixed half first, then
    /// the ascending fixed-GPE scan. `edge` is composition's namespace fact
    /// for a GPE method name, true for an edge-triggered `_Exx` event and
    /// false for a level-triggered `_Lxx` event. Each consume closure runs
    /// at the exact point the underlying primitive requires relative to that
    /// event's clear.
    ///
    /// The result is evidence, not policy. Its fixed half is absent evidence
    /// when a described PM1 partition cannot be read; its GPE half counts
    /// the exact scan gaps. The port itself neither loops nor clears bits
    /// whose events were not consumed.
    @_semantics("tarwin.context.any")
    public func dispatch(
      edge: (UInt16) -> Bool,
      consumeFixed: (X64ACPIPM1FixedEvent) -> Void,
      consumeGPE: (UInt16) -> Void
    ) -> X64ACPIDispatch {
      x64DispatchACPIEvents(
        pm1: events, gpes: gpes, edge: edge,
        readPM1: { access.readPM1Register($0, byteOffset: $1) },
        writePM1: { _ = access.writePM1Register($0, byteOffset: $1, value: $2) },
        readGPE: { access.readByte($0, byteOffset: UInt16($1)) },
        writeGPE: { _ = access.writeByte($0, byteOffset: UInt16($1), value: $2) },
        consumeFixed: consumeFixed,
        consumeGPE: consumeGPE)
    }
  }
#endif
