import Testing

@testable import TVMM

// The x64 machine description (ACPI), its power-control registers, and the
// Linux direct boot composed against them.

private final class PortCpu: TvmmCpuBackend {
  var inputs: [UInt64] = []
  var outputs = 0
  func integerRegister(_ index: Int) -> UInt64? { 0 }
  func writeIntegerRegister(_ index: Int, value: UInt64) -> Bool { true }
  func completeMmioRead(register: Int, width: Int, value: UInt64) -> Bool { true }
  func completeMmioWrite(width: Int, data: UInt64) -> Bool { true }
  func completePortInput(port: UInt16, width: Int, value: UInt64) -> Bool {
    inputs.append(value)
    return true
  }
  func completePortOutput(port: UInt16, width: Int, data: UInt64) -> Bool {
    outputs += 1
    return true
  }
  func completeHypercall(returnValue: UInt64) -> Bool { true }
  func start(entry: UInt64, context: UInt64) -> Bool { true }
  func stop() -> Bool { true }
}

private func x64Topology(cpus: Int = 1, boot: Int = 1) throws -> MachineCpuTopology {
  let host = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: 8, threadsPerCore: 1))
  let guest = try #require(
    MachineCpuGeometry(sockets: 1, coresPerSocket: cpus, threadsPerCore: 1))
  return try #require(
    MachineCpuTopology(
      architecture: .x64, hostCount: 8, hostGeometry: host, hostCommonFeatures: 0,
      geometry: guest, bootCount: boot, selectedFeatures: 0))
}

private var ecam: GuestAperture { GuestAperture(base: 0xe000_0000, length: 1 << 20) }
private var window: GuestAperture {
  GuestAperture(base: 0xe010_0000, length: 0x1000_0000 - 0x10_0000)
}
private let tablesBase: UInt64 = 0xe_0000

private func le(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  (0..<width).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
}

private func portExit(port: UInt16, input: Bool, width: UInt8 = 1, data: UInt64 = 0)
  -> TvmmCpuExit?
{
  guard
    let io = TvmmPortIOExit(
      port: port, width: width, input: input, string: false, repeated: false,
      immediatePort: false, count: 1, memoryAddress: 0, data: data)
  else { return nil }
  return TvmmCpuExit(
    reason: .portIo, address: UInt64(port), width: UInt64(width), write: !input, data: data,
    registerIndex: 0, portIO: io)
}

/// Every table named by the root: signature to (offset in `bytes`, length).
private func tables(_ acpi: TvmmX64Acpi) throws -> [String: (Int, Int)] {
  let bytes = acpi.bytes
  #expect(Array(bytes[0..<8]) == Array("RSD PTR ".utf8))
  #expect(bytes[0..<20].reduce(0, &+) == 0)
  #expect(bytes[0..<36].reduce(0, &+) == 0)
  let xsdt = Int(le(bytes, 24, 8) - tablesBase)
  let xsdtLength = Int(le(bytes, xsdt + 4, 4))
  var found: [String: (Int, Int)] = ["XSDT": (xsdt, xsdtLength)]
  for entry in stride(from: xsdt + 36, to: xsdt + xsdtLength, by: 8) {
    let at = Int(le(bytes, entry, 8) - tablesBase)
    let name = String(decoding: bytes[at..<at + 4], as: UTF8.self)
    found[name] = (at, Int(le(bytes, at + 4, 4)))
  }
  let fadt = try #require(found["FACP"])
  let dsdt = Int(le(bytes, fadt.0 + 140, 8) - tablesBase)
  found["DSDT"] = (dsdt, Int(le(bytes, dsdt + 4, 4)))
  return found
}

@Test func x64AcpiTablesAreChecksummedAndReachableFromTheRootPointer() throws {
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let acpi = try #require(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x2_0000, topology: try x64Topology(cpus: 4, boot: 2),
      ecam: ecam, pciMemory: window, power: power))
  let found = try tables(acpi)
  for name in ["XSDT", "FACP", "APIC", "MCFG", "DSDT"] {
    let (at, length) = try #require(found[name])
    #expect(at + length <= acpi.bytes.count)
    #expect(acpi.bytes[at..<at + length].reduce(0, &+) == 0, "\(name) checksum")
  }
}

/// A machine with a TPM (VM-061) has a `TPM2` table that says the TPM is
/// reached through its memory-mapped TIS window, and a device in the
/// namespace whose resources are that window; a machine without has
/// neither, and its other tables are where they were.
@Test func x64AcpiNamesTheTpmAndItsWindow() throws {
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let tpm = GuestAperture(base: 0xfed4_0000, length: 0x5000)
  func compose(_ tpm: GuestAperture?) throws -> TvmmX64Acpi {
    try #require(
      TvmmX64Acpi.compose(
        base: tablesBase, capacity: 0x2_0000, topology: try x64Topology(cpus: 2, boot: 2),
        ecam: ecam, pciMemory: window, power: power, tpm: tpm))
  }
  let with = try compose(tpm)
  let found = try tables(with)
  let (at, length) = try #require(found["TPM2"])
  #expect(with.bytes[at..<at + length].reduce(0, &+) == 0)
  // No control area, and the start method of a memory-mapped TIS TPM.
  #expect(le(with.bytes, at + 40, 8) == 0 && le(with.bytes, at + 48, 4) == 6)
  // Without a composed log the revision-4 location fields are zero, not a
  // misleading address in the firmware extent.
  #expect(le(with.bytes, at + 64, 4) == 0 && le(with.bytes, at + 68, 8) == 0)
  let (dsdtAt, dsdtLength) = try #require(found["DSDT"])
  let dsdt = Array(with.bytes[dsdtAt..<dsdtAt + dsdtLength])
  #expect(dsdt.reduce(0, &+) == 0)
  let identifier = Array("MSFT0101".utf8)
  let named = try #require(
    dsdt.indices.first {
      $0 + identifier.count <= dsdt.count && Array(dsdt[$0..<$0 + identifier.count]) == identifier
    })
  // The fixed 32-bit memory range after the identifier is the window.
  let range = try #require(
    dsdt.indices.first { $0 > named && $0 + 12 <= dsdt.count && dsdt[$0] == 0x86 && dsdt[$0 + 1] == 9 })
  #expect(le(dsdt, range + 4, 4) == tpm.base && le(dsdt, range + 8, 4) == tpm.length)

  let without = try compose(nil)
  let plain = try tables(without)
  #expect(plain["TPM2"] == nil && plain.count == found.count - 1)
  let (plainAt, plainLength) = try #require(plain["DSDT"])
  let plainDsdt = Array(without.bytes[plainAt..<plainAt + plainLength])
  #expect(
    !plainDsdt.indices.contains {
      $0 + identifier.count <= plainDsdt.count
        && Array(plainDsdt[$0..<$0 + identifier.count]) == identifier
    })
  // A window that does not end below 4 GiB cannot be described.
  #expect(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x2_0000, topology: try x64Topology(cpus: 2, boot: 2),
      ecam: ecam, pciMemory: window, power: power,
      tpm: .init(base: 0xffff_f000, length: 0x5000)) == nil)
}

/// The bridge's resources name the 64-bit window when the machine has one
/// (VM-060): a guest places 64-bit BARs only where the bridge says it
/// forwards them.
@Test func x64AcpiBridgeNamesItsSixtyFourBitWindow() throws {
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let high = GuestAperture(base: 0xf8_0000_0000, length: 32 << 30)
  func bridgeRanges(_ pciWindow: GuestAperture?) throws -> [(base: UInt64, length: UInt64)] {
    let acpi = try #require(
      TvmmX64Acpi.compose(
        base: tablesBase, capacity: 0x2_0000, topology: try x64Topology(cpus: 2, boot: 2),
        ecam: ecam, pciMemory: window, pciWindow: pciWindow, power: power))
    let (at, length) = try #require(try tables(acpi)["DSDT"])
    #expect(acpi.bytes[at..<at + length].reduce(0, &+) == 0)
    // The resource template is the buffer that ends with the end tag:
    // walk its large descriptors from the bus-number one.
    let bytes = Array(acpi.bytes[at..<at + length])
    var cursor = try #require(
      bytes.indices.first { $0 + 6 <= bytes.count && Array(bytes[$0..<$0 + 5]) == [0x88, 0x0d, 0, 2, 0x0c] })
    var ranges: [(UInt64, UInt64)] = []
    while bytes[cursor] != 0x79 {
      let size = Int(le(bytes, cursor + 1, 2))
      if bytes[cursor] == 0x87, bytes[cursor + 3] == 0 {
        ranges.append((le(bytes, cursor + 10, 4), le(bytes, cursor + 22, 4)))
      } else if bytes[cursor] == 0x8a, bytes[cursor + 3] == 0 {
        #expect(le(bytes, cursor + 22, 8) == le(bytes, cursor + 14, 8) + le(bytes, cursor + 38, 8) - 1)
        ranges.append((le(bytes, cursor + 14, 8), le(bytes, cursor + 38, 8)))
      }
      cursor += 3 + size
    }
    return ranges
  }
  let plain = try bridgeRanges(nil)
  #expect(plain.count == 1 && plain[0].base == window.base && plain[0].length == window.length)
  let windowed = try bridgeRanges(high)
  #expect(windowed.count == 2 && windowed[0].base == window.base)
  #expect(windowed[1].base == high.base && windowed[1].length == high.length)
  // A window below 4 GiB is not one.
  #expect(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x2_0000, topology: try x64Topology(cpus: 2, boot: 2),
      ecam: ecam, pciMemory: window, pciWindow: .init(base: 1 << 31, length: 1 << 20),
      power: power) == nil)
}

@Test func x64AcpiDescribesTheProcessorsTheTopologyNames() throws {
  let topology = try x64Topology(cpus: 4, boot: 2)
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let acpi = try #require(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x2_0000, topology: topology, ecam: ecam,
      pciMemory: window, power: power))
  let (at, length) = try #require(try tables(acpi)["APIC"])
  var processors: [(apic: UInt32, enabled: Bool)] = []
  var entry = at + 44
  while entry < at + length {
    let size = Int(acpi.bytes[entry + 1])
    #expect(acpi.bytes[entry] == 0)  // no I/O APIC or override entries: local APICs only
    processors.append((UInt32(acpi.bytes[entry + 3]), le(acpi.bytes, entry + 4, 4) & 1 == 1))
    entry += size
  }
  #expect(processors.count == topology.maximumCount)
  for (index, processor) in processors.enumerated() {
    #expect(topology.identifier(index) == .x64ApicId(processor.apic))
    #expect(processor.enabled == topology.isBootCpu(index))
  }
}

@Test func x64AcpiPublishesTheEcamSegmentAndThePowerPortsTheRuntimeDecodes() throws {
  let topology = try x64Topology()
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x7000, resetPort: 0x7010))
  let acpi = try #require(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x2_0000, topology: topology, ecam: ecam,
      pciMemory: window, power: power))
  let found = try tables(acpi)
  let mcfg = try #require(found["MCFG"])
  #expect(le(acpi.bytes, mcfg.0 + 44, 8) == ecam.base)
  let fadt = try #require(found["FACP"]).0
  #expect(le(acpi.bytes, fadt + 112, 4) >> 20 & 1 == 1)  // hardware-reduced
  let resetPort = UInt16(le(acpi.bytes, fadt + 120, 8))
  let resetValue = UInt64(acpi.bytes[fadt + 128])
  let sleepPort = UInt16(le(acpi.bytes, fadt + 248, 8))

  // What a guest does with those FADT values is what ends the machine.
  let bridge = try #require(VirtioPCIBridge(aperture: window))
  let cpu = PortCpu()
  let runtime = try #require(
    TvmmMachineRuntime(
      topology: topology, ram: GuestAperture(base: 0, length: 1 << 28), ecam: ecam,
      pciMemory: window, executable: [], bridge: bridge, bootCpus: [cpu], power: power))
  let softOff = UInt64(TvmmX64PowerControl.softOffType) << 2 | 1 << 5
  #expect(
    runtime.service(exit: try #require(portExit(port: sleepPort, input: false, data: softOff)), cpuIndex: 0)
      == .shutdown)
  #expect(
    runtime.service(
      exit: try #require(portExit(port: resetPort, input: false, data: resetValue)), cpuIndex: 0)
      == .reset(type: 0, cookie: 0))
  // A sleep type other than soft-off, or sleep-enable clear, is an ordinary write.
  #expect(
    runtime.service(exit: try #require(portExit(port: sleepPort, input: false, data: 1 << 5)), cpuIndex: 0)
      == .resume)
  #expect(
    runtime.service(
      exit: try #require(portExit(port: sleepPort, input: false, data: softOff & ~(1 << 5))),
      cpuIndex: 0) == .resume)
  #expect(cpu.outputs == 2)
  // The registers read as zero; any other port is a hole.
  #expect(runtime.service(exit: try #require(portExit(port: sleepPort + 1, input: true)), cpuIndex: 0) == .resume)
  #expect(runtime.service(exit: try #require(portExit(port: 0x3f8, input: true)), cpuIndex: 0) == .resume)
  #expect(cpu.inputs == [0, 0xff])
}

@Test func x64MachineWithoutPowerControlTreatsThosePortsAsHoles() throws {
  let topology = try x64Topology()
  let bridge = try #require(VirtioPCIBridge(aperture: window))
  let runtime = try #require(
    TvmmMachineRuntime(
      topology: topology, ram: GuestAperture(base: 0, length: 1 << 28), ecam: ecam,
      pciMemory: window, executable: [], bridge: bridge, bootCpus: [PortCpu()]))
  let softOff = UInt64(TvmmX64PowerControl.softOffType) << 2 | 1 << 5
  #expect(
    runtime.service(exit: try #require(portExit(port: 0x600, input: false, data: softOff)), cpuIndex: 0)
      == .resume)
}

@Test func x64AcpiRefusesMachinesItCannotDescribe() throws {
  let topology = try x64Topology()
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  func compose(
    capacity: UInt64 = 0x2_0000, ecam: GuestAperture = ecam, memory: GuestAperture = window
  ) -> TvmmX64Acpi? {
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: capacity, topology: topology, ecam: ecam, pciMemory: memory,
      power: power)
  }
  #expect(compose() != nil)
  #expect(compose(capacity: 64) == nil)
  #expect(compose(ecam: GuestAperture(base: ecam.base, length: 2 << 20)) == nil)
  #expect(compose(memory: GuestAperture(base: 1 << 32, length: 1 << 20)) == nil)
  #expect(compose(memory: GuestAperture(base: ecam.base, length: 2 << 20)) == nil)
  // The reset register cannot alias the sleep registers.
  #expect(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x601) == nil)
}

@Test func x64EntrySegmentsAreOnesVtxAdmits() throws {
  let environment = try #require(
    TvmmX64BootEnvironment.compose(
      tables: GuestAperture(base: 0x3_0000, length: 0x1_0000),
      identity: [GuestAperture(base: 0, length: 1 << 28)]))
  for segment in 0..<8 {
    let word = environment.system.words[8 + segment * 2]
    let limit = word >> 32
    let granular = word >> 16 & 0x800 != 0
    // Limit bits 31:20 set require the granularity bit, and granularity
    // requires limit bits 11:0 set.
    if limit >> 20 != 0 { #expect(granular) }
    if granular { #expect(limit & 0xfff == 0xfff) }
  }
}

// MARK: Linux direct boot

/// A minimal bzImage: a 2.15 header with a 64-bit entry, one setup sector,
/// and `payload` bytes of protected-mode kernel.
private func linuxImage(
  payload: Int = 8192, preferred: UInt64 = 0x100_0000, initSize: UInt32 = 0x40_0000,
  version: UInt16 = 0x020f, flags64: UInt16 = 1
) -> [UInt8] {
  var image = [UInt8](repeating: 0, count: 1024 + payload)
  func put(_ value: UInt64, _ width: Int, _ at: Int) {
    for byte in 0..<width { image[at + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
  }
  put(1, 1, 0x1f1)
  put(0xaa55, 2, 0x1fe)
  image[0x200] = 0xeb
  image[0x201] = 0x6a
  put(0x5372_6448, 4, 0x202)
  put(UInt64(version), 2, 0x206)
  put(1, 1, 0x211)
  put(0x7fff_ffff, 4, 0x22c)
  put(0x20_0000, 4, 0x230)
  put(1, 1, 0x234)
  put(UInt64(flags64), 2, 0x236)
  put(2047, 4, 0x238)
  put(preferred, 8, 0x258)
  put(UInt64(initSize), 4, 0x260)
  for index in 0..<payload { image[1024 + index] = UInt8(truncatingIfNeeded: index &* 7 &+ 1) }
  return image
}

@Test func linuxBootPlacesEverythingInRamWithoutOverlapAndTellsTheKernelWhere() throws {
  let image = try #require(TvmmLinuxImage(image: linuxImage()))
  let ram = GuestAperture(base: 0, length: 256 << 20)
  let initrd = [UInt8](repeating: 0x5a, count: 100_000)
  let acpi = [UInt8](repeating: 1, count: 512)
  let eventLog = [UInt8](repeating: 0xa5, count: 173)
  let boot = try #require(
    TvmmLinuxBoot.compose(
      image: image, initrd: initrd, commandLine: Array("console=hvc0 quiet".utf8), ram: ram,
      acpi: acpi, reserved: [ecam], eventLogBytes: eventLog))

  // Every write is RAM, and no two writes share a byte.
  let spans = boot.writes.map { ($0.address, $0.address + UInt64($0.bytes.count)) }
    .sorted { $0.0 < $1.0 }
  for (index, span) in spans.enumerated() {
    #expect(span.1 <= ram.length)
    if index > 0 { #expect(spans[index - 1].1 <= span.0) }
  }
  func bytes(at address: UInt64, _ count: Int) throws -> [UInt8] {
    let write = try #require(
      boot.writes.first {
        $0.address <= address && address + UInt64(count) <= $0.address + UInt64($0.bytes.count)
      })
    let start = Int(address - write.address)
    return Array(write.bytes[start..<start + count])
  }

  // The boot parameters name what was written where.
  let zero = try bytes(at: boot.bootParameters, 4096)
  #expect(le(zero, 0x202, 4) == 0x5372_6448)
  let commandLine = try bytes(at: le(zero, 0x228, 4), 19)
  #expect(commandLine == Array("console=hvc0 quiet".utf8) + [0])
  let initrdAt = le(zero, 0x218, 4) | le(zero, 0x0c0, 4) << 32
  #expect(le(zero, 0x21c, 4) == UInt64(initrd.count))
  #expect(try bytes(at: initrdAt, initrd.count) == initrd)
  #expect(initrdAt + UInt64(initrd.count) - 1 <= image.initrdAddressLimit)
  #expect(try bytes(at: le(zero, 0x070, 8), acpi.count) == acpi)
  #expect(try bytes(at: TvmmLinuxBoot.eventLog.base, eventLog.count) == eventLog)
  // The kernel is at its preferred address, entered 0x200 in, and the
  // initrd is clear of the memory it initializes into.
  #expect(boot.entry == image.preferredAddress + 0x200)
  #expect(try bytes(at: image.preferredAddress, 8192) == Array(image.image[1024...]))
  #expect(initrdAt >= image.preferredAddress + image.initSize)

  // The memory map: usable entries are RAM and exclude the firmware
  // tables; the tables and the ECAM segment are present and not usable.
  var usable: [(UInt64, UInt64)] = []
  var other: [UInt64: UInt64] = [:]
  for index in 0..<Int(zero[0x1e8]) {
    let at = 0x2d0 + index * 20
    let (base, length, type) = (le(zero, at, 8), le(zero, at + 8, 8), le(zero, at + 16, 4))
    if type == 1 { usable.append((base, base + length)) } else { other[base] = type }
  }
  let tables = le(zero, 0x070, 8)
  for span in usable {
    #expect(span.1 <= ram.length)
    #expect(!(span.0 <= tables && tables < span.1))
  }
  #expect(usable.contains { $0.0 <= initrdAt && initrdAt < $0.1 })
  #expect(other[tables] != nil)
  #expect(other[ecam.base] != nil)

  // The entry state is long mode over tables that were written.
  #expect(boot.system.words[3] >> 10 & 1 == 1)
  #expect(try bytes(at: boot.system.words[1], 8) != [UInt8](repeating: 0, count: 8))
}

/// RAM that passes over the machine's device window (VM-055): the guest is
/// told of the RAM on both sides of the window and of none in it, and what
/// the boot places is all below it.
@Test func linuxBootDescribesRamOnBothSidesOfTheDeviceWindow() throws {
  let image = try #require(TvmmLinuxImage(image: linuxImage()))
  let window = GuestAperture(base: 0xe000_0000, length: 0x2000_0000)
  let above: UInt64 = 3 << 30
  let ram = try #require(
    GuestAperture(base: 0, length: window.base + window.length + above, gap: window))
  let initrd = [UInt8](repeating: 0x5a, count: 100_000)
  let boot = try #require(
    TvmmLinuxBoot.compose(
      image: image, initrd: initrd, commandLine: Array("quiet".utf8), ram: ram,
      acpi: [UInt8](repeating: 1, count: 512), reserved: [ecam]))
  for write in boot.writes {
    #expect(write.address + UInt64(write.bytes.count) <= window.base)
  }
  let zero = try #require(boot.writes.first { $0.address == boot.bootParameters }).bytes
  var usable: UInt64 = 0
  var usableAbove: UInt64 = 0
  for index in 0..<Int(zero[0x1e8]) {
    let at = 0x2d0 + index * 20
    let (base, length, type) = (le(zero, at, 8), le(zero, at + 8, 8), le(zero, at + 16, 4))
    guard type == 1 else { continue }
    // No usable entry has a byte of the window.
    #expect(base + length <= window.base || base >= window.base + window.length)
    usable += length
    if base >= window.base + window.length { usableAbove += length }
  }
  #expect(usableAbove == above)
  // All of RAM is usable but the legacy hole and the firmware tables.
  #expect(usable <= ram.size && usable >= ram.size - (1 << 20))

  // A window RAM surrounds is not RAM: reserving it is no conflict. One
  // that reaches into RAM on either side is.
  for reach in [window.base - 4096, window.base + window.length - 4096] {
    #expect(
      TvmmLinuxBoot.compose(
        image: image, initrd: initrd, commandLine: [], ram: ram,
        acpi: [UInt8](repeating: 1, count: 512),
        reserved: [GuestAperture(base: reach, length: 8192)]) == nil)
  }
}

@Test func linuxBootRefusesImagesAndLayoutsItCannotEnter() throws {
  #expect(TvmmLinuxImage(image: [UInt8](repeating: 0, count: 8192)) == nil)
  #expect(TvmmLinuxImage(image: linuxImage(version: 0x020a)) == nil)
  #expect(TvmmLinuxImage(image: linuxImage(flags64: 0)) == nil)
  #expect(TvmmLinuxImage(image: linuxImage(preferred: 0x100_0800)) == nil)
  #expect(TvmmLinuxImage(image: linuxImage(payload: 8192, initSize: 4096)) == nil)

  let image = try #require(TvmmLinuxImage(image: linuxImage()))
  let acpi = [UInt8](repeating: 1, count: 64)
  func compose(
    ram: UInt64 = 256 << 20, initrd: Int = 4096, commandLine: [UInt8] = [],
    reserved: [GuestAperture] = [ecam]
  ) -> TvmmLinuxBoot? {
    TvmmLinuxBoot.compose(
      image: image, initrd: [UInt8](repeating: 0, count: initrd), commandLine: commandLine,
      ram: GuestAperture(base: 0, length: ram), acpi: acpi, reserved: reserved)
  }
  #expect(compose() != nil)
  #expect(compose(initrd: 0) != nil)
  // RAM that ends inside the kernel's initialization area.
  #expect(compose(ram: 18 << 20) == nil)
  // An initrd with no room above the kernel.
  #expect(compose(ram: 32 << 20, initrd: 16 << 20) == nil)
  #expect(compose(commandLine: [UInt8](repeating: 0x61, count: 4096)) == nil)
  #expect(compose(commandLine: [0x61, 0, 0x62]) == nil)
  // A reserved window that is RAM.
  #expect(compose(reserved: [GuestAperture(base: 1 << 20, length: 1 << 20)]) == nil)
}

/// The TPM2 table points the guest at the exact log the machine wrote
/// (Tarwin.md §6.4 rule 1): both fields are the aperture the caller gave,
/// and a log cannot be named for a machine that has no TPM.
@Test func x64AcpiTpmNamesItsEventLog() throws {
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let tpm = GuestAperture(base: 0xfed4_0000, length: 0x5000)
  let log = GuestAperture(base: 0xf0000, length: 257)
  let acpi = try #require(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x1_0000, topology: try x64Topology(cpus: 2, boot: 2),
      ecam: ecam, pciMemory: window, power: power, tpm: tpm, tpmEventLog: log))
  let (at, length) = try #require(try tables(acpi)["TPM2"])
  #expect(acpi.bytes[at..<at + length].reduce(0, &+) == 0)
  #expect(le(acpi.bytes, at + 64, 4) == log.length)
  #expect(le(acpi.bytes, at + 68, 8) == log.base)
  #expect(
    TvmmX64Acpi.compose(
      base: tablesBase, capacity: 0x1_0000, topology: try x64Topology(cpus: 2, boot: 2),
      ecam: ecam, pciMemory: window, power: power, tpmEventLog: log) == nil)
}
