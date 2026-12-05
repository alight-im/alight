// A stand-in for firmware that meets section 5.2's version rows, for QEMU
// only (decision BO-066). EDK II reports UEFI 2.70 and QEMU `virt` an ACPI
// 6.3 FADT, so tarboot rightly refuses the machine (TARWIN-B0004) before it
// does anything else. This program is what firmware starts instead: it
// raises the two reported versions to UEFI 2.10 and ACPI 6.5, keeping the
// system table's CRC and the FADT's checksum valid, and publishes a small
// supplemental flattened device tree as conforming firmware may. It then
// loads and starts `\EFI\TARWIN\TARBOOT.EFI` from the volume it came from,
// through firmware's own LoadImage, so Secure Boot still decides whether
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
/// 6.3's overlays may alter. One loader-data page carries it, and the page is
/// deliberately never freed: the tree must remain owned and resident after
/// tarboot exits boot services.
func installPlatformDeviceTree(_ boot: UnsafeRawPointer) -> Bool {
  typealias AllocatePages =
    @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> Status
  typealias InstallConfigurationTable =
    @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Status
  guard let allocatePages = boot.load(fromByteOffset: 40, as: AllocatePages?.self),
    let installTable = boot.load(fromByteOffset: 184, as: InstallConfigurationTable?.self)
  else { return false }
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
  var address: UInt64 = 0
  // AllocateAnyPages, EfiLoaderData, one page.
  guard allocatePages(0, 2, 1, &address) == 0,
    let base = UnsafeMutableRawPointer(bitPattern: UInt(address))
  else { return false }
  for index in 0..<tree.count {
    base.storeBytes(of: tree[index], toByteOffset: index, as: UInt8.self)
  }
  var deviceTreeTable = guid(
    0xb1b6_21d5, 0xf19c, 0x41a5, (0x83, 0x0b, 0xd9, 0x15, 0x2c, 0x69, 0xaa, 0xe0))
  return withUnsafePointer(to: &deviceTreeTable) { installTable($0, UnsafeRawPointer(base)) == 0 }
}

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

/// The FADT reached from the ACPI 2.0 configuration table, when the chain to
/// it is well formed.
func findFADT(_ system: UnsafeRawPointer) -> UnsafeMutableRawPointer? {
  let acpi20 = guid(0x8868_e871, 0xe4f1, 0x11d3, (0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81))
  let count = system.load(fromByteOffset: 104, as: UInt.self)
  guard let entries = system.load(fromByteOffset: 112, as: UnsafeRawPointer?.self), count < 4096
  else { return nil }
  for entry in 0..<Int(count) {
    var same = true
    for index in 0..<16
    where entries.load(fromByteOffset: entry * 24 + index, as: UInt8.self) != acpi20[index] {
      same = false
    }
    guard same,
      let rsdp = entries.load(fromByteOffset: entry * 24 + 16, as: UnsafeRawPointer?.self),
      let xsdt = UnsafeRawPointer(
        bitPattern: UInt(rsdp.loadUnaligned(fromByteOffset: 24, as: UInt64.self)))
    else { continue }
    let length = Int(xsdt.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
    var offset = 36
    while offset + 8 <= length {
      let address = xsdt.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
      offset += 8
      guard let table = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { continue }
      // "FACP"
      if table.loadUnaligned(as: UInt32.self) == 0x5043_4146 { return table }
    }
  }
  return nil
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
  guard installPlatformDeviceTree(boot) else { return unsupported }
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
