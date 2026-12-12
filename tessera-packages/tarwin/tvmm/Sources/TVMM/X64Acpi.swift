// §24.2 on x64: the firmware description of tvmm's machine. A direct boot
// has no firmware to publish it, and UEFI firmware would publish the same
// facts, so tvmm composes the ACPI tables itself from the values the machine
// runtime decodes with: the processors of the CPU topology, the one ECAM
// segment, the PCI memory window, and the power-control ports.
//
// The machine is ACPI hardware-reduced: no PM1 or GPE blocks, no SCI, no
// 8259, no 8042, no CMOS clock, no VGA. Every device interrupt is MSI or
// MSI-X, delivered by the in-kernel local APIC (§23.4). Power-off and reset
// are the FADT sleep-control and reset registers.
//
// A machine with platform events (VM-063) also has an I/O APIC, whose one
// line in use is the generic event device's, a processor device for each
// processor it can have, and the event registers those devices and the
// event method read (`TvmmX64Events`).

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
    pciMemory: GuestAperture, pciWindow: GuestAperture? = nil, power: TvmmX64PowerControl,
    tpm: GuestAperture? = nil, tpmEventLog: GuestAperture? = nil, events: Bool = false
  ) -> TvmmX64Acpi? {
    guard topology.architecture == .x64, base & 15 == 0, base <= UInt64(UInt32.max),
      machineApertureValid(ecam), ecam.length == 1 << 20,
      machineApertureValid(pciMemory), pciMemory.base + pciMemory.length <= 1 << 32,
      !machineAperturesOverlap(ecam, pciMemory),
      pciWindow.map({ machineApertureValid($0) && $0.base >= 1 << 32 }) ?? true,
      tpm.map({ machineApertureValid($0) && $0.base + $0.length <= 1 << 32 }) ?? true,
      tpmEventLog.map({
        machineApertureValid($0, pageAligned: false) && $0.length <= UInt64(UInt32.max)
          && $0.base + $0.length <= 1 << 32
      }) ?? true,
      tpmEventLog == nil || tpm != nil
    else { return nil }

    var processors: [(uid: UInt32, apic: UInt32)] = []
    for index in 0..<topology.maximumCount {
      guard case .x64ApicId(let apic)? = topology.identifier(index) else { return nil }
      processors.append((UInt32(index), apic))
    }

    guard !events || topology.maximumCount <= TvmmX64Events.processorWords * 32 else { return nil }
    /// A processor's interrupt controller structure.
    func localApic(_ processor: (uid: UInt32, apic: UInt32), flags: UInt64) -> [UInt8] {
      if processor.apic < 255 && processor.uid < 255 {
        return [0, 8, UInt8(processor.uid), UInt8(processor.apic)] + le(flags, 4)
      }
      return [9, 16, 0, 0] + le(UInt64(processor.apic), 4) + le(flags, 4)
        + le(UInt64(processor.uid), 4)
    }
    // What a processor's device says of it once it is there: enabled.
    let dsdt = table(
      "DSDT", revision: 2,
      body: definitionBlock(
        pciMemory: pciMemory, pciWindow: pciWindow, tpm: tpm,
        processors: events ? processors.map { localApic($0, flags: 1) } : []))
    var madtBody = le(UInt64(localApicBase), 4) + le(0, 4)  // no 8259 pair
    for processor in processors {
      // Boot CPUs are enabled. With platform events the others can be
      // brought online once added; without, they do not exist.
      let enabled: UInt64 = topology.isBootCpu(Int(processor.uid)) ? 1 : (events ? 2 : 0)
      madtBody += localApic(processor, flags: enabled)
    }
    if events {
      madtBody += [1, 12, TvmmX64Events.ioApicIdentifier, 0]
      madtBody += le(TvmmX64Events.ioApic.base, 4)
      madtBody += le(0, 4)  // its first line is global interrupt 0
    }
    let madt = table("APIC", revision: 5, body: madtBody)
    var mcfgBody = le(0, 8) + le(ecam.base, 8)
    mcfgBody += [0, 0, 0, 0, 0, 0, 0, 0]  // segment 0, bus 0 to 0
    let mcfg = table("MCFG", revision: 1, body: mcfgBody)

    // A TPM 2.0 with the TIS interface (start method 6, memory mapped): no
    // control area and no method parameters. The revision-4 tail names the
    // firmware event log when the machine has one; zeroes mean none.
    let tpm2 = tpm.map { _ in
      var body = le(0, 4) + le(0, 8) + le(6, 4) + le(0, 12)
      if let log = tpmEventLog {
        body += le(log.length, 4) + le(log.base, 8)
      } else {
        body += le(0, 4) + le(0, 8)
      }
      return table("TPM2", revision: 4, body: body)
    }

    // Layout: RSDP (36, padded to 64), XSDT, FADT, MADT, MCFG, TPM2 (when
    // the machine has a TPM), DSDT, each 16-byte aligned.
    let xsdtLength = 36 + (tpm2 == nil ? 3 : 4) * 8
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
    let tpm2At = place(tpm2?.count ?? 0)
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
    if tpm2 != nil { xsdtBody += le(base + UInt64(tpm2At), 8) }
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
    var placed: [(Int, [UInt8])] = [
      (0, rsdp), (xsdtAt, xsdt), (fadtAt, fadt), (madtAt, madt), (mcfgAt, mcfg), (dsdtAt, dsdt),
    ]
    if let tpm2 { placed.append((tpm2At, tpm2)) }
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

  private static func string(_ text: String) -> [UInt8] {
    [0x0d] + Array(text.utf8) + [0x00]
  }

  /// A length that does not count itself (a field's bit count).
  private static func fieldLength(_ value: Int) -> [UInt8] {
    if value < 64 { return [UInt8(value)] }
    if value < 1 << 12 { return [0x40 | UInt8(value & 15), UInt8(value >> 4)] }
    return [0x80 | UInt8(value & 15), UInt8(value >> 4 & 255), UInt8(value >> 12)]
  }

  private static func method(_ segment: String, arguments: UInt8, _ body: [UInt8]) -> [UInt8] {
    // Serialized: one evaluation at a time.
    package([0x14], Array(segment.utf8) + [arguments | 1 << 3] + body)
  }

  private static func ifNonZero(_ predicate: [UInt8], _ body: [UInt8]) -> [UInt8] {
    package([0xa0], predicate + body)
  }

  private static func and(_ left: [UInt8], _ right: [UInt8]) -> [UInt8] {
    [0x7b] + left + right + [0x00]
  }

  private static func hex(_ value: Int, digits: Int) -> String {
    let symbols = Array("0123456789ABCDEF")
    return String((0..<digits).reversed().map { symbols[value >> (4 * $0) & 15] })
  }


  /// An absolute ACPI name path through `\_SB` (`\_SB.PCI0.S00_` in ACPI
  /// source notation), used where a generic event device notifies an object
  /// inside the PCI host bridge's namespace.
  private static func systemName(_ segments: [String]) -> [UInt8] {
    [0x5c, 0x2f, UInt8(segments.count)] + segments.flatMap { Array($0.utf8) }
  }

  /// What a machine with platform events has under `\_SB_` (VM-063): the
  /// event registers, a device for each processor (`processors` holds
  /// each one's interrupt controller structure) whose status is the
  /// processor's present bit, and the generic event device, whose method
  /// tells the guest which processors arrived.
  /// The operation region and fields the event methods and slot devices
  /// read. These objects are emitted before the PCI host bridge so a slot
  /// method never depends on forward namespace resolution.
  private static func eventRegisterObjects(processorWords words: Int) -> [UInt8] {
    var out: [UInt8] = [0x5b, 0x80] + Array("EVR_".utf8) + [0x00]
    out += integer(TvmmX64Events.registers.base)
    out += integer(TvmmX64Events.registers.length)
    // 32-bit access, no lock, other bits preserved.
    var fields = Array("EVR_".utf8) + [0x03]
    fields += Array("EVST".utf8) + fieldLength(32)
    var at = 32
    for (prefix, offset) in [("PRS", TvmmX64Events.presentOffset), ("ARV", TvmmX64Events.arrivedOffset)] {
      fields += [0x00] + fieldLength(Int(offset) * 8 - at)
      for word in 0..<words {
        fields += Array((prefix + hex(word, digits: 1)).utf8) + fieldLength(32)
      }
      at = Int(offset) * 8 + 32 * words
    }
    // The gap up to the first slot word is empty for a machine of the full
    // 256 processors, whose words end exactly there; a zero-length field
    // element is not a field.
    let gap = Int(TvmmX64Events.pciPresentOffset) * 8 - at
    if gap != 0 { fields += [0x00] + fieldLength(gap) }
    for (segment, offset) in [
      ("PCIP", TvmmX64Events.pciPresentOffset), ("PCIA", TvmmX64Events.pciArrivedOffset),
      ("PCIW", TvmmX64Events.pciWithdrawnOffset), ("EJRQ", TvmmX64Events.pciEjectRequestOffset),
    ] {
      let bit = Int(offset) * 8
      if bit != at { fields += [0x00] + fieldLength(bit - at) }
      fields += Array(segment.utf8) + fieldLength(32)
      at = bit + 32
    }
    out += package([0x5b, 0x81], fields)
    return out
  }

  private static func eventObjects(processors structures: [[UInt8]]) -> [UInt8] {
    let processors = structures.count
    let words = (processors + 31) / 32
    let local0: [UInt8] = [0x60]
    let local1: [UInt8] = [0x61]
    let local2: [UInt8] = [0x62]
    func store(_ value: [UInt8], _ target: [UInt8]) -> [UInt8] { [0x70] + value + target }

    var out: [UInt8] = []

    var told: [UInt8] = []
    for word in 0..<words {
      let arrived = Array(("ARV" + hex(word, digits: 1)).utf8)
      var each: [UInt8] = []
      for index in word * 32..<min(processors, word * 32 + 32) {
        let segment = "C" + hex(index, digits: 3)
        let mask = integer(UInt64(1) << UInt64(index & 31))
        var device = Array(segment.utf8)
        device += name("_HID", string("ACPI0007"))
        device += name("_UID", integer(UInt64(index)))
        // Its interrupt controller structure, as it is once it is present:
        // the table's says it is not there yet.
        let structure = structures[index]
        device += name("_MAT", package([0x11], integer(UInt64(structure.count)) + structure))
        device += method(
          "_STA", arguments: 0,
          ifNonZero(and(Array(("PRS" + hex(word, digits: 1)).utf8), mask), [0xa4] + integer(0x0f))
            + [0xa4] + integer(0))
        out += package([0x5b, 0x82], device)
        // Device check: the guest looks at the processor again.
        each += ifNonZero(and(local1, mask), [0x86] + Array(segment.utf8) + integer(1))
      }
      told += store(arrived, local1)
      told += ifNonZero(local1, store(local1, arrived) + each)
    }

    var pciTold: [UInt8] = []
    for (field, local) in [("PCIA", local1), ("PCIW", local2)] {
      var each: [UInt8] = []
      for slot in 0..<32 {
        let mask = integer(UInt64(1) << UInt64(slot))
        let target = systemName(["_SB_", "PCI0", "S" + hex(slot, digits: 2) + "_"])
        each += ifNonZero(and(local, mask), [0x86] + target + integer(1))
      }
      let name = Array(field.utf8)
      pciTold += store(name, local)
      pciTold += ifNonZero(local, store(local, name) + each)
    }

    // The interrupt: extended descriptor, consumer, edge, active high,
    // exclusive, one global interrupt.
    var interrupt: [UInt8] = [0x89, 0x06, 0x00, 0x03, 0x01]
    interrupt += le(UInt64(TvmmX64Events.eventLine), 4)
    interrupt += [0x79, 0x00]
    var device = Array("GED_".utf8)
    device += name("_HID", string("ACPI0013"))
    device += name("_UID", integer(0))
    device += name("_CRS", package([0x11], integer(UInt64(interrupt.count)) + interrupt))
    // The status word is read and written back first, so that what
    // happens after is another event.
    var event = store(Array("EVST".utf8), local0) + store(local0, Array("EVST".utf8))
    event += ifNonZero(and(local0, integer(UInt64(TvmmX64Events.processorEvent))), told)
    event += ifNonZero(and(local0, integer(UInt64(TvmmX64Events.pciEvent))), pciTold)
    device += method("_EVT", arguments: 1, event)
    out += package([0x5b, 0x82], device)
    return out
  }

  private static func definitionBlock(
    pciMemory: GuestAperture, pciWindow: GuestAperture?, tpm: GuestAperture?, processors: [[UInt8]]
  ) -> [UInt8] {
    let pnp: (UInt8, UInt8, UInt8) = (0x50, 0x4e, 0x50)  // "PNP"
    func store(_ value: [UInt8], _ target: [UInt8]) -> [UInt8] { [0x70] + value + target }
    // Bus 0 only, then the 32-bit memory window, then the end tag.
    var resources: [UInt8] = [0x88, 0x0d, 0x00, 0x02, 0x0c, 0x00]
    resources += [0, 0, 0, 0, 0, 0, 0, 0, 1, 0]
    resources += [0x87, 0x17, 0x00, 0x00, 0x0c, 0x01]
    resources += le(0, 4)
    resources += le(pciMemory.base, 4)
    resources += le(pciMemory.base + pciMemory.length - 1, 4)
    resources += le(0, 4)
    resources += le(pciMemory.length, 4)
    if let pciWindow {
      // The 64-bit window the functions' prefetchable BARs are placed in:
      // a QWord memory descriptor, produced by the bridge, fixed at both
      // ends, read-write and prefetchable.
      resources += [0x8a, 0x2b, 0x00, 0x00, 0x0c, 0x07]
      resources += le(0, 8)
      resources += le(pciWindow.base, 8)
      resources += le(pciWindow.base + pciWindow.length - 1, 8)
      resources += le(0, 8)
      resources += le(pciWindow.length, 8)
    }
    resources += [0x79, 0x00]
    let template = package([0x11], integer(UInt64(resources.count)) + resources)

    var bridge = Array("PCI0".utf8)
    bridge += name("_HID", eisa(pnp, 0x0a08))
    bridge += name("_CID", eisa(pnp, 0x0a03))
    bridge += name("_SEG", integer(0))
    bridge += name("_BBN", integer(0))
    bridge += name("_UID", integer(0))
    bridge += name("_CRS", template)
    if !processors.isEmpty {
      for slot in 0..<32 {
        let bit = UInt64(1) << UInt64(slot)
        var device = Array(("S" + hex(slot, digits: 2) + "_").utf8)
        device += name("_SUN", integer(UInt64(slot)))
        device += name("_ADR", integer(UInt64(slot) << 16))
        device += method(
          "_STA", arguments: 0,
          ifNonZero(and(Array("PCIP".utf8), integer(bit)), [0xa4] + integer(0x0f))
            + [0xa4] + integer(0))
        device += method("_EJ0", arguments: 0, store(integer(bit), Array("EJRQ".utf8)))
        bridge += package([0x5b, 0x82], device)
      }
    }
    var system: [UInt8] = [0x5c]
    system += Array("_SB_".utf8)
    if !processors.isEmpty {
      system += eventRegisterObjects(processorWords: (processors.count + 31) / 32)
    }
    system += package([0x5b, 0x82], bridge)
    if let tpm {
      // The TPM: the identifier every TPM 2.0 has, present and working, and
      // its window as a fixed 32-bit memory range.
      var registers: [UInt8] = [0x86, 0x09, 0x00, 0x01]
      registers += le(tpm.base, 4)
      registers += le(tpm.length, 4)
      registers += [0x79, 0x00]
      var device = Array("TPM_".utf8)
      device += name("_HID", [0x0d] + Array("MSFT0101".utf8) + [0x00])
      device += name("_STA", integer(0x0f))
      device += name("_CRS", package([0x11], integer(UInt64(registers.count)) + registers))
      system += package([0x5b, 0x82], device)
    }
    if !processors.isEmpty { system += eventObjects(processors: processors) }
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
