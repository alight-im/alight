// A stand-in for firmware that meets section 5.2's version rows, for QEMU
// only (decision BO-066). EDK II reports UEFI 2.70 and QEMU `virt` an ACPI
// 6.3 FADT, so tarboot rightly refuses the machine (TARWIN-B0004) before it
// does anything else. This program is what firmware starts instead: it
// raises the two reported versions to UEFI 2.10 and ACPI 6.5, keeping the
// system table's CRC and the FADT's checksum valid, and publishes a
// supplemental flattened device tree as conforming firmware may — on
// aarch64 one describing the machine itself, including its PCI host and
// translation unit (DeviceTree.swift). It then loads and starts
// `\EFI\TARWIN\TARBOOT.EFI` from the volume it came from, through firmware's
// own LoadImage, so Secure Boot still decides whether
// tarboot runs. The tree makes the QEMU runner prove decision BO-098's UEFI
// overlay merge instead of leaving it compile-only evidence.
//
// Nothing here is part of tarboot: on a machine whose firmware meets section
// 5.2, firmware starts tarboot itself.

public typealias Status = UInt
let unsupported = (UInt(1) << 63) | 3

func guid(
  _ a: UInt32, _ b: UInt16, _ c: UInt16, _ d: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
) -> InlineArray<16, UInt8> {
  var bytes = InlineArray<16, UInt8>(repeating: 0)
  for index in 0..<4 { bytes[index] = UInt8(truncatingIfNeeded: a >> (8 * UInt32(index))) }
  bytes[4] = UInt8(truncatingIfNeeded: b)
  bytes[5] = UInt8(truncatingIfNeeded: b >> 8)
  bytes[6] = UInt8(truncatingIfNeeded: c)
  bytes[7] = UInt8(truncatingIfNeeded: c >> 8)
  bytes[8] = d.0
  bytes[9] = d.1
  bytes[10] = d.2
  bytes[11] = d.3
  bytes[12] = d.4
  bytes[13] = d.5
  bytes[14] = d.6
  bytes[15] = d.7
  return bytes
}

/// A version-17 flattened tree holding only the empty root node. QEMU's
/// machine description remains ACPI; this is the supplemental tree section
/// 6.3's overlays may alter. The pages carrying it are deliberately never
/// freed: the tree must remain owned and resident until tarboot has copied
/// it into its own loader-owned backing (decision BO-098).
///
/// On aarch64 the tree describes the machine: installed memory from the
/// SMBIOS memory devices with the memory map as its floor, processors with
/// their topology and caches, the GIC the MADT states with its maintenance
/// interrupt, the SMMU the IORT states, the PCI host bridge, timer,
/// performance monitor, real-time clock, GPIO power key, platform bus and
/// virtio-mmio transports, flash banks, the fixed peripheral clock, PSCI,
/// console UART and firmware configuration device (`DeviceTree.swift`),
/// so a kernel reading its interrupt controller, processors and translation
/// evidence from the device tree finds the machine it runs on.
/// What the machine cannot tell — no MADT or no GIC and translation service
/// in it, no IORT SMMU, no conventional memory at the RAM base — leaves the
/// tree the empty root node it always was, as it stays on x64 and rv64
/// where ACPI is the whole description.
func installPlatformDeviceTree(_ boot: UnsafeRawPointer, system: UnsafeRawPointer) -> Bool {
  typealias AllocatePages =
    @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> Status
  typealias InstallConfigurationTable =
    @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Status
  guard let allocatePages = boot.load(fromByteOffset: 40, as: AllocatePages?.self),
    let installTable = boot.load(fromByteOffset: 184, as: InstallConfigurationTable?.self)
  else { return false }
  var address: UInt64 = 0
  #if arch(arm64)
    // Twelve loader-data pages: eight for the tree (the processor cache and
    // topology description of a 64-processor machine does not fit four), one
    // of strings scratch and three the memory map is read into first.
    guard allocatePages(0, 2, 12, &address) == 0,
      let base = UnsafeMutableRawPointer(bitPattern: UInt(address))
    else { return false }
    for index in 0..<(12 * 4096) { base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self) }
    let treeBytes = machineTree(
      boot, system: system, into: base, scratch: base.advanced(by: 8 * 4096))
    if treeBytes == 0 {
      installEmptyTree(into: base)
    }
  #else
    guard allocatePages(0, 2, 1, &address) == 0,
      let base = UnsafeMutableRawPointer(bitPattern: UInt(address))
    else { return false }
    installEmptyTree(into: base)
  #endif
  var deviceTreeTable = guid(
    0xb1b6_21d5, 0xf19c, 0x41a5, (0x83, 0x0b, 0xd9, 0x15, 0x2c, 0x69, 0xaa, 0xe0))
  return withUnsafePointer(to: &deviceTreeTable) { installTable($0, UnsafeRawPointer(base)) == 0 }
}

/// A version-17 flattened tree holding only the empty root node.
func installEmptyTree(into base: UnsafeMutableRawPointer) {
  let tree: InlineArray<72, UInt8> = [
    0xd0, 0x0d, 0xfe, 0xed, 0x00, 0x00, 0x00, 0x48,
    0x00, 0x00, 0x00, 0x38, 0x00, 0x00, 0x00, 0x48,
    0x00, 0x00, 0x00, 0x28, 0x00, 0x00, 0x00, 0x11,
    0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x09,
  ]
  for index in 0..<tree.count {
    base.storeBytes(of: tree[index], toByteOffset: index, as: UInt8.self)
  }
}

#if arch(arm64)
  /// Memory bytes stated by one SMBIOS entry point, or nil when its chain or
  /// structure table is malformed.
  func smbiosEntryMemoryBytes(_ entry: UnsafeRawPointer?) -> UInt64? {
    guard let entry, let table = smbiosStructureTable(entry),
      table.length <= UInt64(Int.max),
      let bytes = UnsafeRawPointer(bitPattern: UInt(table.address))
    else { return nil }
    return smbiosMemoryDeviceBytes(bytes, bytes: Int(table.length))
  }

  /// Installed memory stated by firmware's SMBIOS memory devices, preferring
  /// the 64-bit entry point and falling back to the 32-bit one only when the
  /// preferred chain cannot be read.
  func smbiosMachineMemoryBytes(_ system: UnsafeRawPointer) -> UInt64? {
    let smbios3 = guid(
      0xf2fd_1544, 0x9794, 0x4a2c, (0x99, 0x2e, 0xe5, 0xbb, 0xcf, 0x20, 0xe3, 0x94))
    if let memory = smbiosEntryMemoryBytes(findConfigurationTable(system, identifier: smbios3)) {
      return memory
    }
    let smbios = guid(
      0xeb9d_2d31, 0x2d88, 0x11d3, (0x9a, 0x16, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d))
    return smbiosEntryMemoryBytes(findConfigurationTable(system, identifier: smbios))
  }

  /// Builds the machine's device tree into `output` (eight zeroed pages)
  /// with `scratch` (one page, reused after the memory map is read) for the
  /// strings block. Returns the tree's length, or zero when the machine's
  /// evidence does not describe one.
  func machineTree(
    _ boot: UnsafeRawPointer, system: UnsafeRawPointer,
    into output: UnsafeMutableRawPointer, scratch: UnsafeMutableRawPointer
  ) -> Int {
    typealias GetMemoryMap = @convention(c) (
      UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer,
      UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
    ) -> Status
    guard let getMemoryMap = boot.load(fromByteOffset: 56, as: GetMemoryMap?.self),
      let madt = findACPITable(system, signature: 0x4349_5041)  // "APIC"
    else { return 0 }
    let madtBytes = Int(madt.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
    guard madtBytes >= 44 else { return 0 }

    // The memory map after the scratch page: the map of a QEMU machine is
    // small, but firmware fragments it; three pages are generous.
    let mapBuffer = scratch.advanced(by: 4096)
    var mapSize: UInt = 3 * 4096
    var mapKey: UInt = 0
    var descriptorSize: UInt = 0
    var descriptorVersion: UInt32 = 0
    guard getMemoryMap(&mapSize, mapBuffer, &mapKey, &descriptorSize, &descriptorVersion) == 0,
      mapSize <= 3 * 4096, descriptorSize >= 40
    else { return 0 }
    let mappedMemory = machineMemoryBytes(
      UnsafeRawPointer(mapBuffer), mapBytes: Int(mapSize), stride: Int(descriptorSize))
    guard mappedMemory != 0 else { return 0 }
    // QEMU `virt` RAM is one contiguous block. Firmware may reserve its
    // framebuffer or management pages out of the map's conventional memory,
    // so the map is only a floor; SMBIOS memory devices state the installed
    // memory the machine tree must name (decision BO-083).
    let memory = max(mappedMemory, smbiosMachineMemoryBytes(system) ?? 0)

    var mpidrs = InlineArray<64, UInt64>(repeating: 0)
    let facts = withUnsafeMutablePointer(to: &mpidrs) { buffer in
      buffer.withMemoryRebound(to: UInt64.self, capacity: 64) {
        readMADT(UnsafeRawPointer(madt), bytes: madtBytes, processors: $0, capacity: 64)
      }
    }
    guard facts.processorCount != 0, facts.processorCount <= 64 else { return 0 }
    guard let iort = findACPITable(system, signature: 0x5452_4f49)  // "IORT"
    else { return 0 }
    let iortBytes = Int(iort.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
    guard iortBytes >= 48,
      let smmu = readIORTSmmuv3(UnsafeRawPointer(iort), bytes: iortBytes)
    else { return 0 }
    return withUnsafePointer(to: mpidrs) { buffer in
      buffer.withMemoryRebound(to: UInt64.self, capacity: 64) {
        buildMachineTree(
          output: output, capacity: 8 * 4096,
          strings: scratch, stringsCapacity: 4096,
          memoryBase: 0x4000_0000, memoryBytes: memory,
          processors: UnsafePointer($0), processorCount: facts.processorCount,
          facts: facts, smmu: smmu)
      }
    }
  }
#endif

func say(_ system: UnsafeRawPointer, _ text: StaticString) {
  typealias OutputString = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt16>) -> Status
  guard let console = system.load(fromByteOffset: 64, as: UnsafeRawPointer?.self),
    let output = console.load(fromByteOffset: 8, as: OutputString?.self)
  else { return }
  var units = InlineArray<96, UInt16>(repeating: 0)
  let count = min(text.utf8CodeUnitCount, 93)
  for index in 0..<count { units[index] = UInt16(text.utf8Start[index]) }
  units[count] = 13
  units[count + 1] = 10
  withUnsafeMutablePointer(to: &units) {
    $0.withMemoryRebound(to: UInt16.self, capacity: 96) { _ = output(console, $0) }
  }
}

/// The configuration table with `identifier`, reached from the UEFI system
/// table's bounded directory. Nil when the directory is malformed or no such
/// table is published.
func findConfigurationTable(
  _ system: UnsafeRawPointer, identifier: InlineArray<16, UInt8>
) -> UnsafeRawPointer? {
  let count = system.load(fromByteOffset: 104, as: UInt.self)
  guard let entries = system.load(fromByteOffset: 112, as: UnsafeRawPointer?.self), count < 4096
  else { return nil }
  for entry in 0..<Int(count) {
    var same = true
    for index in 0..<16
    where entries.load(fromByteOffset: entry * 24 + index, as: UInt8.self) != identifier[index] {
      same = false
    }
    if same, let table = entries.load(fromByteOffset: entry * 24 + 16, as: UnsafeRawPointer?.self) {
      return table
    }
  }
  return nil
}

/// The ACPI table of the given four-byte signature (as the little-endian
/// word at the table's start) reached from the ACPI 2.0 configuration
/// table, when the chain to it is well formed.
func findACPITable(_ system: UnsafeRawPointer, signature: UInt32) -> UnsafeMutableRawPointer? {
  let acpi20 = guid(0x8868_e871, 0xe4f1, 0x11d3, (0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81))
  guard let rsdp = findConfigurationTable(system, identifier: acpi20),
    let xsdt = UnsafeRawPointer(
      bitPattern: UInt(rsdp.loadUnaligned(fromByteOffset: 24, as: UInt64.self)))
  else { return nil }
  let length = Int(xsdt.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
  var offset = 36
  while offset + 8 <= length {
    let address = xsdt.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
    offset += 8
    guard let table = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { continue }
    if table.loadUnaligned(as: UInt32.self) == signature { return table }
  }
  return nil
}

/// The FADT reached from the ACPI 2.0 configuration table, when the chain to
/// it is well formed.
func findFADT(_ system: UnsafeRawPointer) -> UnsafeMutableRawPointer? {
  findACPITable(system, signature: 0x5043_4146)  // "FACP"
}

@_cdecl("efi_main")
public func efiMain(_ image: UnsafeRawPointer?, _ system: UnsafeMutableRawPointer?) -> Status {
  guard let image, let system,
    let boot = system.load(fromByteOffset: 96, as: UnsafeRawPointer?.self)
  else { return unsupported }
  typealias HandleProtocol =
    @convention(c) (UnsafeRawPointer, UnsafeRawPointer, UnsafeMutablePointer<UnsafeRawPointer?>)
    -> Status
  typealias CalculateCrc32 =
    @convention(c) (UnsafeRawPointer, UInt, UnsafeMutablePointer<UInt32>) -> Status
  typealias LoadImage =
    @convention(c) (
      UInt8, UnsafeRawPointer, UnsafeRawPointer, UnsafeRawPointer?, UInt,
      UnsafeMutablePointer<UnsafeRawPointer?>
    ) -> Status
  typealias StartImage =
    @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt>?, UnsafeMutableRawPointer?)
    -> Status
  guard installPlatformDeviceTree(boot, system: UnsafeRawPointer(system)) else { return unsupported }
  guard let handleProtocol = boot.load(fromByteOffset: 152, as: HandleProtocol?.self),
    let loadImage = boot.load(fromByteOffset: 200, as: LoadImage?.self),
    let startImage = boot.load(fromByteOffset: 208, as: StartImage?.self),
    let crc32 = boot.load(fromByteOffset: 344, as: CalculateCrc32?.self)
  else { return unsupported }

  // ACPI 6.5: FADT major version at byte 8, minor at byte 131, checksum at
  // byte 9 making the table's bytes sum to zero.
  guard let fadt = findFADT(system) else { return unsupported }
  let fadtBytes = Int(fadt.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
  guard fadtBytes >= 132, fadtBytes < 4096 else { return unsupported }
  fadt.storeBytes(of: 6, toByteOffset: 8, as: UInt8.self)
  fadt.storeBytes(of: 5, toByteOffset: 131, as: UInt8.self)
  fadt.storeBytes(of: 0, toByteOffset: 9, as: UInt8.self)
  var sum: UInt8 = 0
  for index in 0..<fadtBytes { sum &+= fadt.load(fromByteOffset: index, as: UInt8.self) }
  fadt.storeBytes(of: 0 &- sum, toByteOffset: 9, as: UInt8.self)

  // UEFI 2.10 in the system table header, with its CRC recomputed.
  let headerBytes = UInt(system.load(fromByteOffset: 12, as: UInt32.self))
  system.storeBytes(of: (2 << 16) | 100, toByteOffset: 8, as: UInt32.self)
  system.storeBytes(of: 0, toByteOffset: 16, as: UInt32.self)
  var crc: UInt32 = 0
  guard crc32(system, headerBytes, &crc) == 0 else { return unsupported }
  system.storeBytes(of: crc, toByteOffset: 16, as: UInt32.self)
  say(UnsafeRawPointer(system), "platform stand-in: reporting UEFI 2.10 and ACPI 6.5")

  // The device this image came from, then the path of tarboot on it.
  var loaded = guid(0x5b1b_31a1, 0x9562, 0x11d2, (0x8e, 0x3f, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b))
  var devicePath = guid(
    0x0957_6e91, 0x6d3f, 0x11d2, (0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b))
  var interface: UnsafeRawPointer?
  guard withUnsafePointer(to: &loaded, { handleProtocol(image, $0, &interface) }) == 0,
    let own = interface,
    let device = own.load(fromByteOffset: 24, as: UnsafeRawPointer?.self)
  else { return unsupported }
  interface = nil
  guard withUnsafePointer(to: &devicePath, { handleProtocol(device, $0, &interface) }) == 0,
    let source = interface
  else { return unsupported }
  let name: StaticString = "\\EFI\\TARWIN\\TARBOOT.EFI"
  var path = InlineArray<1024, UInt8>(repeating: 0)
  var used = 0
  var cursor = 0
  // Device nodes up to the end node (type 0x7f).
  while true {
    let type = source.load(fromByteOffset: cursor, as: UInt8.self)
    let length = Int(source.loadUnaligned(fromByteOffset: cursor + 2, as: UInt16.self))
    guard length >= 4, used + length < 512 else { return unsupported }
    if type == 0x7f { break }
    for index in 0..<length {
      path[used + index] = source.load(fromByteOffset: cursor + index, as: UInt8.self)
    }
    used += length
    cursor += length
  }
  // A file path node (type 4, subtype 4): UCS-2, NUL-terminated.
  let nodeBytes = 4 + 2 * (name.utf8CodeUnitCount + 1)
  path[used] = 4
  path[used + 1] = 4
  path[used + 2] = UInt8(truncatingIfNeeded: nodeBytes)
  path[used + 3] = UInt8(truncatingIfNeeded: nodeBytes >> 8)
  for index in 0..<name.utf8CodeUnitCount { path[used + 4 + 2 * index] = name.utf8Start[index] }
  used += nodeBytes
  path[used] = 0x7f
  path[used + 1] = 0xff
  path[used + 2] = 4

  var started: UnsafeRawPointer?
  let status = withUnsafePointer(to: &path) { loadImage(0, image, $0, nil, 0, &started) }
  guard status == 0, let started else {
    say(UnsafeRawPointer(system), "platform stand-in: firmware refused to load tarboot")
    return status == 0 ? unsupported : status
  }
  return startImage(started, nil, nil)
}
