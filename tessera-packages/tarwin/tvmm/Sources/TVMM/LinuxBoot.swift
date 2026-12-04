// `tvmm run --kernel`: a direct boot of a Linux x86-64 kernel image through
// the 64-bit entry of the Linux boot protocol (Documentation/arch/x86/boot),
// the contract the hosted Virtualization.framework backend already offers.
// The composer is pure: it produces the exact guest-memory writes and the
// boot vCPU's entry state, and touches no memory itself.
//
// Guest-physical layout, inside one RAM aperture that starts at zero:
//
//   0x0000_7000  boot parameters ("zero page")
//   0x0002_0000  command line
//   0x0003_0000  entry descriptor table and identity page tables (VM-035)
//   0x000E_0000  ACPI tables, reported as ACPI memory
//   kernel       at the image's preferred address
//   initrd       at the top of RAM the image allows

public struct TvmmLinuxImage {
  public let image: [UInt8]
  /// First byte of the protected-mode kernel inside the image.
  public let payloadOffset: Int
  public let preferredAddress: UInt64
  /// Memory the kernel needs from its load address while it starts.
  public let initSize: UInt64
  public let commandLineLimit: Int
  public let initrdAddressLimit: UInt64

  private static func field(_ image: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    vword(image, at, width)
  }

  /// Nil unless the image is a bzImage with boot protocol 2.12 or later
  /// that has a 64-bit entry point and can be loaded at its preferred address.
  public init?(image: [UInt8]) {
    guard image.count >= 0x1000, Self.field(image, 0x1fe, 2) == 0xaa55,
      Self.field(image, 0x202, 4) == 0x5372_6448,  // "HdrS"
      Self.field(image, 0x206, 2) >= 0x020c,
      Self.field(image, 0x236, 2) & 1 != 0,  // XLF_KERNEL_64
      Self.field(image, 0x211, 1) & 1 != 0  // LOADED_HIGH
    else { return nil }
    let sectors = Int(Self.field(image, 0x1f1, 1))
    let offset = ((sectors == 0 ? 4 : sectors) + 1) * 512
    let preferred = Self.field(image, 0x258, 8)
    let size = Self.field(image, 0x260, 4)
    guard offset < image.count, preferred != 0, preferred & 4095 == 0, size != 0,
      UInt64(image.count - offset) <= size
    else { return nil }
    self.image = image
    payloadOffset = offset
    preferredAddress = preferred
    initSize = (size + 4095) & ~4095
    commandLineLimit = Int(Self.field(image, 0x238, 4))
    initrdAddressLimit = Self.field(image, 0x22c, 4)
  }
}

public struct TvmmLinuxBoot {
  /// One write of `bytes` at guest-physical `address`.
  public struct Write {
    public let address: UInt64
    public let bytes: [UInt8]
  }

  public let writes: [Write]
  public let entry: UInt64
  /// The boot vCPU's RSI: the boot parameters.
  public let bootParameters: UInt64
  public let system: TvmmX64SystemState

  public static let bootParametersAddress: UInt64 = 0x7000
  public static let commandLineAddress: UInt64 = 0x2_0000
  public static var entryTables: GuestAperture { .init(base: 0x3_0000, length: 0x1_0000) }
  public static var firmwareTables: GuestAperture { .init(base: 0xe_0000, length: 0x2_0000) }
  /// The measured-boot event log occupies the second half of the firmware
  /// extent. The first half is the ACPI tables' own bound, so a table can
  /// never grow over the log without composition failing.
  public static var eventLog: GuestAperture {
    .init(base: firmwareTables.base + firmwareTables.length / 2, length: firmwareTables.length / 2)
  }
  static let lowMemoryEnd: UInt64 = 0xa_0000
  static let highMemoryStart: UInt64 = 0x10_0000

  /// Compose a boot. `ram` starts at zero; `acpi` is the content of
  /// `firmwareTables` with the root pointer first; `reserved` are the
  /// machine windows the guest must not allocate (the ECAM segment). Nil
  /// when anything does not fit: nothing is partially composed.
  public static func compose(
    image: TvmmLinuxImage, initrd: [UInt8], commandLine: [UInt8], ram: GuestAperture,
    acpi: [UInt8], reserved: [GuestAperture], eventLogBytes: [UInt8] = []
  ) -> TvmmLinuxBoot? {
    let kernel = GuestAperture(base: image.preferredAddress, length: image.initSize)
    guard ram.base == 0, machineApertureValid(ram), ram.length <= 1 << 46,
      kernel.base >= highMemoryStart, containsSpan(ram, kernel.base, kernel.length),
      !commandLine.contains(0), commandLine.count < 0x1_0000,
      commandLine.count <= image.commandLineLimit,
      !acpi.isEmpty, UInt64(acpi.count) <= firmwareTables.length / 2,
      UInt64(eventLogBytes.count) <= eventLog.length
    else { return nil }
    for window in reserved {
      guard machineApertureValid(window), !machineAperturesOverlap(window, ram) else { return nil }
    }

    // RAM below its gap, where everything of the boot is placed.
    let parts = ram.extents
    let low = parts[0]

    // The initrd goes as high as the image allows, clear of the kernel.
    var initrdBase: UInt64 = 0
    if !initrd.isEmpty {
      let length = (UInt64(initrd.count) + 4095) & ~4095
      let top = min(low.length, (image.initrdAddressLimit + 1) & ~4095)
      guard top >= length, top - length >= kernel.base + kernel.length else { return nil }
      initrdBase = top - length
    }

    // The kernel runs on these tables only until it builds its own; RAM
    // below the gap, which holds all that was placed, is mapped so that
    // it may read any of it meanwhile.
    guard
      let environment = TvmmX64BootEnvironment.compose(tables: entryTables, identity: [low])
    else { return nil }

    var zero = [UInt8](repeating: 0, count: 4096)
    func put(_ value: UInt64, _ width: Int, at offset: Int) {
      for byte in 0..<width { zero[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
    }
    // The setup header, as the image carries it, then the loader's fields.
    let headerEnd = 0x202 + Int(image.image[0x201])
    guard headerEnd <= 0x290 else { return nil }
    zero.replaceSubrange(0x1f1..<headerEnd, with: image.image[0x1f1..<headerEnd])
    put(0xff, 1, at: 0x210)  // an unregistered loader
    put(UInt64(image.image[0x211]) | 0x80, 1, at: 0x211)  // CAN_USE_HEAP
    put(initrdBase & 0xffff_ffff, 4, at: 0x218)
    put(UInt64(initrd.count), 4, at: 0x21c)
    put(initrdBase >> 32, 4, at: 0x0c0)
    put(UInt64(initrd.count) >> 32, 4, at: 0x0c4)
    put(commandLineAddress, 4, at: 0x228)
    put(firmwareTables.base, 8, at: 0x070)  // the ACPI root pointer

    var map: [(base: UInt64, length: UInt64, type: UInt64)] = [
      (0, lowMemoryEnd, 1),
      (firmwareTables.base, firmwareTables.length, 3),
      (highMemoryStart, low.length - highMemoryStart, 1),
    ]
    for part in parts.dropFirst() { map.append((part.base, part.length, 1)) }
    for window in reserved { map.append((window.base, window.length, 2)) }
    guard map.count <= 128 else { return nil }
    put(UInt64(map.count), 1, at: 0x1e8)
    for (index, entry) in map.enumerated() {
      put(entry.base, 8, at: 0x2d0 + index * 20)
      put(entry.length, 8, at: 0x2d0 + index * 20 + 8)
      put(entry.type, 4, at: 0x2d0 + index * 20 + 16)
    }

    var writes = [
      Write(address: bootParametersAddress, bytes: zero),
      Write(address: commandLineAddress, bytes: commandLine + [0]),
      Write(address: entryTables.base, bytes: environment.tableBytes),
      Write(address: firmwareTables.base, bytes: acpi),
      Write(address: kernel.base, bytes: Array(image.image[image.payloadOffset...])),
    ]
    if !initrd.isEmpty { writes.append(Write(address: initrdBase, bytes: initrd)) }
    if !eventLogBytes.isEmpty { writes.append(Write(address: eventLog.base, bytes: eventLogBytes)) }
    return TvmmLinuxBoot(
      writes: writes, entry: kernel.base + 0x200, bootParameters: bootParametersAddress,
      system: environment.system)
  }
}
