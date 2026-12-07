import TarwinBoot

// Direct boot of a Linux rv64 `Image` through the RISC-V Linux boot
// protocol. As with the other direct-boot composers this type is pure: it
// proves placement and returns exact guest-memory writes plus the boot
// hart's entry arguments, while the machine owner commits those writes to
// memory and the vCPU backend establishes the architectural supervisor-mode,
// MMU-off and secondary-hart-stopped state.
//
// Linux's header names the image load offset from the start of RAM. The
// kernel's final load address must additionally be a 2 MiB PMD boundary, so
// this composer refuses a machine whose RAM base and header offset do not
// meet there rather than silently relocating the image to an address the
// header did not name. Ordered booting enters only hart zero; Linux starts
// the remaining harts through the machine's SBI HSM control plane.

/// The header facts of a little-endian uncompressed rv64 Linux `Image` that
/// control placement. Authentication and decompression belong to the caller;
/// this parser accepts only the header-version family whose layout it knows
/// and trusts bytes no further than the placement contract names them.
public struct TvmmLinuxRv64Image: Sendable {
  public let image: [UInt8]
  /// Offset of the image's load address from the start of RAM.
  public let textOffset: UInt64
  /// Memory the kernel needs from its load address while it starts.
  public let imageBytes: UInt64

  private static func field(_ image: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    vword(image, at, width)
  }

  /// Nil unless the bytes carry the version-0.x RISC-V image header at minor
  /// version 2 or later, use little-endian execution and describe enough
  /// memory to contain the file image. Version-zero minor versions after 0.2
  /// are required by the header contract to remain layout-compatible; a new
  /// major version is not assumed to be. The deprecated `RISCV` magic is
  /// deliberately not required: version 0.2 replaced it with `RSC\x05`.
  public init?(image: [UInt8]) {
    guard image.count >= 64 else { return nil }
    let textOffset = Self.field(image, 8, 8)
    let imageBytes = Self.field(image, 16, 8)
    let flags = Self.field(image, 24, 8)
    let version = Self.field(image, 32, 4)
    // Bytes 0x38...0x3b are the little-endian magic2 value 0x05435352, whose
    // wire bytes are ASCII "RSC" followed by 5. Bit 0 of the flags selects
    // big-endian execution, which tvmm's little-endian machine never enters.
    // A nonzero effective image size smaller than the file would let the
    // kernel overwrite the tail of its own copied image.
    guard Array(image[0x38..<0x3c]) == [0x52, 0x53, 0x43, 0x05], flags & 1 == 0,
      version >> 16 == 0, version & 0xffff >= 2,
      imageBytes != 0, imageBytes >= UInt64(image.count),
      imageBytes <= UInt64.max - textOffset
    else { return nil }
    self.image = image
    self.textOffset = textOffset
    self.imageBytes = imageBytes
  }
}

/// One complete Linux rv64 device-tree boot composition.
public struct TvmmLinuxRv64Boot: Sendable {
  /// One write of `bytes` at guest-physical `address`.
  public struct Write: Equatable, Sendable {
    public let address: UInt64
    public let bytes: [UInt8]

    public init(address: UInt64, bytes: [UInt8]) {
      self.address = address
      self.bytes = bytes
    }
  }

  public let writes: [Write]
  /// The physical entry address: the first byte of the loaded kernel image.
  public let entry: UInt64
  public let kernel: GuestAperture
  public let initrd: GuestAperture?
  public let deviceTree: GuestAperture
  public let deviceTreeBytes: [UInt8]
  /// a0 is the boot hart identifier and a1 the device-tree address. tvmm's
  /// ordered rv64 boot enters topology index zero, whose architectural hart
  /// identifier is zero; other harts remain stopped for Linux's SBI HSM use.
  public let entryState: TarwinBootEntryState
  /// The machine MMIO windows carried from the same firmware object the tree
  /// describes. A machine runtime can type these without a second divergent
  /// inventory.
  public let machineReservations: [GuestAperture]

  /// Compose a boot against the exact machine description `firmware` proved.
  /// The tree published to the guest is the firmware's tree plus Linux's
  /// bootargs and initrd cells; it is not a separately authored tree. Nil
  /// means the image, arguments or memory layout cannot satisfy the boot
  /// protocol, and nothing is partially composed.
  public static func compose(
    image: TvmmLinuxRv64Image, initrd: [UInt8], commandLine: [UInt8],
    firmware: Rv64MachineFirmware
  ) -> TvmmLinuxRv64Boot? {
    guard !commandLine.contains(0) else { return nil }
    let low = firmware.ram.extents[0]
    guard low.length <= UInt64.max - low.base else { return nil }
    let lowEnd = low.base + low.length

    // Linux's offset is exactly from the start of RAM, not above an
    // independently chosen aligned base. Both the start and the resulting
    // load address must preserve the architecture's 2 MiB PMD boundary.
    let pmd: UInt64 = 2 << 20
    guard low.base % pmd == 0, image.textOffset % pmd == 0,
      image.textOffset <= low.length
    else { return nil }
    let kernelBase = low.base + image.textOffset
    guard image.imageBytes <= lowEnd - kernelBase else { return nil }
    let kernelEnd = kernelBase + image.imageBytes

    // A first tree establishes the exact serialized size. The initrd values
    // are fixed-width cells, so substituting the final addresses cannot make
    // the tree resize and invalidate the placement derived here.
    guard
      let probe = TvmmLinuxDeviceTreeBoot.tree(
        root: firmware.root, commandLine: commandLine, initrdStart: 0, initrdEnd: 0,
        hasInitrd: !initrd.isEmpty),
      UInt64(probe.count) <= low.length
    else { return nil }
    let treeLength = UInt64(probe.count)
    let treeBase = TvmmLinuxDeviceTreeBoot.alignDown(lowEnd - treeLength, alignment: 8)
    var allocationEnd = treeBase
    var initrdAperture: GuestAperture?
    if !initrd.isEmpty {
      let initrdLength = (UInt64(initrd.count) + 4095) & ~4095
      let end = TvmmLinuxDeviceTreeBoot.alignDown(treeBase, alignment: 4096)
      guard initrdLength <= end else { return nil }
      let base = end - initrdLength
      initrdAperture = GuestAperture(base: base, length: initrdLength)
      allocationEnd = base
    }
    guard kernelEnd <= allocationEnd else { return nil }

    let initrdBase = initrdAperture?.base ?? 0
    let initrdEnd = initrdAperture.map { $0.base + UInt64(initrd.count) } ?? 0
    guard
      let tree = TvmmLinuxDeviceTreeBoot.tree(
        root: firmware.root, commandLine: commandLine, initrdStart: initrdBase,
        initrdEnd: initrdEnd, hasInitrd: !initrd.isEmpty),
      tree.count == probe.count
    else { return nil }

    let kernelAperture = GuestAperture(base: kernelBase, length: image.imageBytes)
    let treeAperture = GuestAperture(base: treeBase, length: treeLength)
    var writes = [Write(address: kernelBase, bytes: image.image)]
    if let initrdAperture {
      writes.append(Write(address: initrdAperture.base, bytes: initrd))
    }
    writes.append(Write(address: treeBase, bytes: tree))
    return TvmmLinuxRv64Boot(
      writes: writes, entry: kernelBase, kernel: kernelAperture, initrd: initrdAperture,
      deviceTree: treeAperture, deviceTreeBytes: tree,
      entryState: .rv64(a0: 0, a1: treeBase),
      machineReservations: firmware.machineReservations)
  }
}
