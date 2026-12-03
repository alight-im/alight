// §24.2 on x64: the firmware description of tvmm's machine. A direct boot
// has no firmware to publish it, and UEFI firmware would publish the same
// facts, so tvmm composes the ACPI tables itself from the values the machine
// runtime decodes with: the processors of the CPU topology, the one ECAM
// segment, the PCI memory window, and the power-control ports.
//
// The machine is ACPI hardware-reduced: no PM1 or GPE blocks, no SCI, no
// 8259, no I/O APIC (every device interrupt is MSI or MSI-X, delivered by
// the in-kernel local APIC, §23.4), no 8042, no CMOS clock, no VGA. Power-off
// and reset are the FADT sleep-control and reset registers.

/// The two system-I/O registers through which an x64 guest powers the
/// machine off or resets it. The runtime decodes exactly these values and
/// the FADT publishes exactly these values, both from this one object.
public struct TvmmX64PowerControl: Equatable, Sendable {
  /// ACPI sleep-control register (8 bits). The status register follows it.
  public let sleepControlPort: UInt16
  public let resetPort: UInt16
  /// SLP_TYP the `\_S5` package names.
  public static let softOffType: UInt8 = 5
  public static let resetValue: UInt8 = 1
  static let sleepEnable: UInt8 = 1 << 5

  public var sleepStatusPort: UInt16 { sleepControlPort + 1 }

  public init?(sleepControlPort: UInt16, resetPort: UInt16) {
    guard sleepControlPort < .max, resetPort != sleepControlPort,
      resetPort != sleepControlPort + 1
    else { return nil }
    self.sleepControlPort = sleepControlPort
    self.resetPort = resetPort
  }

  public enum Effect: Equatable, Sendable { case none, powerOff, reset }

  /// What one scalar byte written to `port` does. Any other write, width or
  /// sleep type is an ordinary ignored write.
  public func effect(port: UInt16, width: Int, data: UInt64) -> Effect {
    guard width == 1 else { return .none }
    let byte = UInt8(truncatingIfNeeded: data)
    if port == sleepControlPort, byte & Self.sleepEnable != 0,
      (byte >> 2) & 7 == Self.softOffType
    {
      return .powerOff
    }
    if port == resetPort, byte == Self.resetValue { return .reset }
    return .none
  }

  /// Whether a read of `port` belongs to these registers (they read zero:
  /// no wake status is ever latched).
  public func owns(port: UInt16) -> Bool {
    port == sleepControlPort || port == sleepStatusPort || port == resetPort
  }
}

public struct TvmmX64Acpi {
  /// The tables, from the first byte of the extent; the RSDP is at offset 0.
  public let bytes: [UInt8]
  public let rootPointerOffset: UInt64 = 0

  static let localApicBase: UInt32 = 0xfee0_0000

  /// Compose the tables for an extent starting at guest-physical `base`.
  /// Nil when the machine cannot be described: a non-x64 topology, an ECAM
  /// or PCI window that is not the runtime's shape, a window above 4 GiB, or
  /// tables that do not fit in `capacity` bytes.
  public static func compose(
    base: UInt64, capacity: UInt64, topology: MachineCpuTopology, ecam: GuestAperture,
    pciMemory: GuestAperture, power: TvmmX64PowerControl
  ) -> TvmmX64Acpi? {
    guard topology.architecture == .x64, base & 15 == 0, base <= UInt64(UInt32.max),
      machineApertureValid(ecam), ecam.length == 1 << 20,
      machineApertureValid(pciMemory), pciMemory.base + pciMemory.length <= 1 << 32,
      !machineAperturesOverlap(ecam, pciMemory)
    else { return nil }

    var processors: [(uid: UInt32, apic: UInt32)] = []
    for index in 0..<topology.maximumCount {
      guard case .x64ApicId(let apic)? = topology.identifier(index) else { return nil }
      processors.append((UInt32(index), apic))
    }

    let dsdt = table("DSDT", revision: 2, body: definitionBlock(pciMemory: pciMemory))
    var madtBody = le(UInt64(localApicBase), 4) + le(0, 4)  // no 8259 pair
    for processor in processors {
      // Only boot CPUs are enabled; x64 has no hot-plug control plane.
      let enabled: UInt64 = topology.isBootCpu(Int(processor.uid)) ? 1 : 0
      if processor.apic < 255 && processor.uid < 255 {
        madtBody += [0, 8, UInt8(processor.uid), UInt8(processor.apic)]
        madtBody += le(enabled, 4)
      } else {
        madtBody += [9, 16, 0, 0]
        madtBody += le(UInt64(processor.apic), 4)
        madtBody += le(enabled, 4)
        madtBody += le(UInt64(processor.uid), 4)
      }
    }
    let madt = table("APIC", revision: 5, body: madtBody)
    var mcfgBody = le(0, 8) + le(ecam.base, 8)
    mcfgBody += [0, 0, 0, 0, 0, 0, 0, 0]  // segment 0, bus 0 to 0
    let mcfg = table("MCFG", revision: 1, body: mcfgBody)

    // Layout: RSDP (36, padded to 64), XSDT, FADT, MADT, MCFG, DSDT, each
    // 16-byte aligned.
    let xsdtLength = 36 + 3 * 8
    let fadtLength = 276
    var offset = 64
    func place(_ length: Int) -> Int {
      let at = offset
      offset = (offset + length + 15) & ~15
      return at
    }
    let xsdtAt = place(xsdtLength)
    let fadtAt = place(fadtLength)
    let madtAt = place(madt.count)
    let mcfgAt = place(mcfg.count)
    let dsdtAt = place(dsdt.count)
    guard UInt64(offset) <= capacity, base + UInt64(offset) <= 1 << 32 else { return nil }

    var fadtBody = [UInt8](repeating: 0, count: fadtLength - 36)
    func put(_ value: UInt64, _ width: Int, at field: Int) {
      for byte in 0..<width {
        fadtBody[field - 36 + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte))
      }
    }
    func address(_ port: UInt16, at field: Int) {
      put(1, 1, at: field)  // system I/O
      put(8, 1, at: field + 1)
      put(1, 1, at: field + 3)  // byte access
      put(UInt64(port), 8, at: field + 4)
    }
    put(0xfff, 2, at: 96)  // no C2
    put(0xfff, 2, at: 98)  // no C3
    put(1 << 2 | 1 << 5, 2, at: 109)  // no VGA, no CMOS clock; no 8042, no legacy devices
    put(1 << 20 | 1 << 10 | 1 << 4 | 1 << 5, 4, at: 112)  // reduced, reset register, no buttons
    address(power.resetPort, at: 116)
    put(UInt64(TvmmX64PowerControl.resetValue), 1, at: 128)
    put(5, 1, at: 131)  // FADT 6.5
    put(base + UInt64(dsdtAt), 8, at: 140)
    address(power.sleepControlPort, at: 244)
    address(power.sleepStatusPort, at: 256)
    let fadt = table("FACP", revision: 6, body: fadtBody)

    var xsdtBody = le(base + UInt64(fadtAt), 8)
    xsdtBody += le(base + UInt64(madtAt), 8)
    xsdtBody += le(base + UInt64(mcfgAt), 8)
    let xsdt = table("XSDT", revision: 1, body: xsdtBody)

    var rsdp: [UInt8] = Array("RSD PTR ".utf8)
    rsdp += [0]
    rsdp += Array("TVMM  ".utf8)
    rsdp += [2, 0, 0, 0, 0]
    rsdp += le(36, 4)
    rsdp += le(base + UInt64(xsdtAt), 8)
    rsdp += [0, 0, 0, 0]
    rsdp[8] = checksum(rsdp[0..<20])
    rsdp[32] = checksum(rsdp[0..<36])

    var bytes = [UInt8](repeating: 0, count: offset)
    let placed: [(Int, [UInt8])] = [
      (0, rsdp), (xsdtAt, xsdt), (fadtAt, fadt), (madtAt, madt), (mcfgAt, mcfg), (dsdtAt, dsdt),
    ]
    for (at, content) in placed {
      bytes.replaceSubrange(at..<at + content.count, with: content)
    }
    return TvmmX64Acpi(bytes: bytes)
  }

  private static func le(_ value: UInt64, _ width: Int) -> [UInt8] {
    (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }

  private static func checksum(_ bytes: ArraySlice<UInt8>) -> UInt8 {
    0 &- bytes.reduce(0, &+)
  }

  private static func table(_ signature: String, revision: UInt8, body: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = Array(signature.utf8)
    bytes += le(UInt64(36 + body.count), 4)
    bytes += [revision, 0]
    bytes += Array("TVMM  ".utf8)
    bytes += Array("TVMMX64 ".utf8)
    bytes += le(1, 4)
    bytes += Array("TVMM".utf8)
    bytes += le(1, 4)
    bytes += body
    bytes[9] = checksum(bytes[...])
    return bytes
  }

  // MARK: AML

  /// A package: opcode bytes, then a length that counts itself, then content.
  private static func package(_ opcode: [UInt8], _ content: [UInt8]) -> [UInt8] {
    let length: [UInt8]
    if content.count + 1 < 64 {
      length = [UInt8(content.count + 1)]
    } else if content.count + 2 < 1 << 12 {
      let total = content.count + 2
      length = [0x40 | UInt8(total & 15), UInt8(total >> 4)]
    } else {
      let total = content.count + 3
      length = [0x80 | UInt8(total & 15), UInt8(total >> 4 & 255), UInt8(total >> 12)]
    }
    return opcode + length + content
  }

  private static func integer(_ value: UInt64) -> [UInt8] {
    switch value {
    case 0: return [0x00]
    case 1: return [0x01]
    case 2...0xff: return [0x0a, UInt8(value)]
    case 0x100...0xffff: return [0x0b] + le(value, 2)
    case 0x1_0000...0xffff_ffff: return [0x0c] + le(value, 4)
    default: return [0x0e] + le(value, 8)
    }
  }

  private static func name(_ segment: String, _ value: [UInt8]) -> [UInt8] {
    [0x08] + Array(segment.utf8) + value
  }

  /// A compressed EISA identifier: three letters and four hexadecimal digits.
  private static func eisa(_ letters: (UInt8, UInt8, UInt8), _ product: UInt16) -> [UInt8] {
    let a = UInt32(letters.0 - 0x40)
    let b = UInt32(letters.1 - 0x40)
    let c = UInt32(letters.2 - 0x40)
    let vendor = a << 10 | b << 5 | c
    return [0x0c, UInt8(vendor >> 8), UInt8(vendor & 255), UInt8(product >> 8), UInt8(product & 255)]
  }

  private static func definitionBlock(pciMemory: GuestAperture) -> [UInt8] {
    let pnp: (UInt8, UInt8, UInt8) = (0x50, 0x4e, 0x50)  // "PNP"
    // Bus 0 only, then the 32-bit memory window, then the end tag.
    var resources: [UInt8] = [0x88, 0x0d, 0x00, 0x02, 0x0c, 0x00]
    resources += [0, 0, 0, 0, 0, 0, 0, 0, 1, 0]
    resources += [0x87, 0x17, 0x00, 0x00, 0x0c, 0x01]
    resources += le(0, 4)
    resources += le(pciMemory.base, 4)
    resources += le(pciMemory.base + pciMemory.length - 1, 4)
    resources += le(0, 4)
    resources += le(pciMemory.length, 4)
    resources += [0x79, 0x00]
    let template = package([0x11], integer(UInt64(resources.count)) + resources)

    var bridge = Array("PCI0".utf8)
    bridge += name("_HID", eisa(pnp, 0x0a08))
    bridge += name("_CID", eisa(pnp, 0x0a03))
    bridge += name("_SEG", integer(0))
    bridge += name("_BBN", integer(0))
    bridge += name("_UID", integer(0))
    bridge += name("_CRS", template)
    var system: [UInt8] = [0x5c]
    system += Array("_SB_".utf8)
    system += package([0x5b, 0x82], bridge)
    let scope = package([0x10], system)

    var states: [UInt8] = [4]
    states += integer(UInt64(TvmmX64PowerControl.softOffType))
    states += [0, 0, 0]
    let softOff = package([0x12], states)
    var block = scope
    block += [0x08, 0x5c]
    block += Array("_S5_".utf8)
    block += softOff
    return block
  }
}
