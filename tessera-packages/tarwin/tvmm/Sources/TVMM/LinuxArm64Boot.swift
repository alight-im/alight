import TarwinBoot

// Direct boot of a Linux aarch64 `Image` through the arm64 Linux boot
// protocol. The composer is deliberately pure: it produces the exact guest
// memory writes and the boot vCPU's entry arguments but does not touch memory
// itself. Fresh tvmm RAM is zero-filled, so Linux's image tail and BSS do not
// need a second host pass.
//
// The layout stays inside the first RAM extent of the machine's own
// `ArmMachineFirmware`: the kernel text starts at the header's text offset
// above the first 2 MiB aligned RAM base, the initial ramdisk and flattened
// device tree occupy disjoint memory above it, and x0 names the tree while
// x1 through x3 are zero as the protocol requires.

/// The header facts of a little-endian uncompressed arm64 Linux `Image` that
/// control placement. Authentication and decompression belong to the caller;
/// this parser trusts bytes no further than the placement contract names
/// them.
public struct TvmmLinuxArm64Image: Sendable {
  public let image: [UInt8]
  /// Offset of the executable image from its 2 MiB aligned load base.
  public let textOffset: UInt64
  /// Memory the kernel needs from its entry address while it starts.
  public let imageBytes: UInt64

  private static func field(_ image: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    vword(image, at, width)
  }

  /// Nil unless the bytes carry the arm64 image header, use little-endian
  /// execution and describe enough memory to contain the file image. The
  /// first two instructions are not interpreted: kernels before the header's
  /// introduction and future branch forms remain opaque executable bytes.
  public init?(image: [UInt8]) {
    guard image.count >= 64 else { return nil }
    let textOffset = Self.field(image, 8, 8)
    let imageBytes = Self.field(image, 16, 8)
    let flags = Self.field(image, 24, 8)
    // Bytes 0x38...0x3b are the ASCII magic "ARM\x64". Bit 0 of the flags
    // selects big-endian execution, which tvmm's little-endian machine never
    // enters. A nonzero effective image size smaller than the file would let
    // the kernel overwrite the tail of its own copied image.
    guard Array(image[0x38..<0x3c]) == [0x41, 0x52, 0x4d, 0x64], flags & 1 == 0,
      imageBytes != 0, imageBytes >= UInt64(image.count),
      imageBytes <= UInt64.max - textOffset
    else { return nil }
    self.image = image
    self.textOffset = textOffset
    self.imageBytes = imageBytes
  }
}

/// One complete Linux aarch64 device-tree boot composition.
public struct TvmmLinuxArm64Boot: Sendable {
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
  /// x0 names the device tree; the other protocol argument registers are
  /// zeroed by the native backend's entry composition.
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
    image: TvmmLinuxArm64Image, initrd: [UInt8], commandLine: [UInt8],
    firmware: ArmMachineFirmware
  ) -> TvmmLinuxArm64Boot? {
    guard !commandLine.contains(0) else { return nil }
    let low = firmware.ram.extents[0]
    let lowEnd = low.base + low.length

    // A first tree establishes the exact serialized size. The initrd values
    // are fixed-width cells, so substituting the final addresses cannot make
    // the tree resize and invalidate the placement derived here.
    guard
      let probe = TvmmLinuxDeviceTreeBoot.tree(
        root: firmware.root, commandLine: commandLine, initrdStart: 0, initrdEnd: 0,
        hasInitrd: !initrd.isEmpty),
      let alignedBase = TvmmLinuxDeviceTreeBoot.alignUp(low.base, alignment: 2 << 20),
      alignedBase <= lowEnd, image.textOffset <= lowEnd - alignedBase
    else { return nil }
    let kernelBase = alignedBase + image.textOffset
    guard image.imageBytes <= lowEnd - kernelBase else { return nil }
    let kernelEnd = kernelBase + image.imageBytes

    guard UInt64(probe.count) <= UInt64(2) << 20, UInt64(probe.count) <= lowEnd else { return nil }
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

    if let initrdAperture {
      // The boot protocol requires one 1 GiB-aligned physical window of at
      // most 32 GiB to cover both the kernel image and the whole initrd. The
      // last aligned window base that can contain the lower address gives the
      // greatest possible end, so if that window does not fit both extents no
      // such window exists.
      let initrdEnd = initrdAperture.base + UInt64(initrd.count)
      let lower = min(kernelBase, initrdAperture.base)
      let upper = max(kernelEnd, initrdEnd)
      let gigabyte = UInt64(1) << 30
      let windowBase = lower & ~(gigabyte - 1)
      guard upper - windowBase <= UInt64(32) << 30 else { return nil }
    }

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
    return TvmmLinuxArm64Boot(
      writes: writes, entry: kernelBase, kernel: kernelAperture, initrd: initrdAperture,
      deviceTree: treeAperture, deviceTreeBytes: tree, entryState: .aarch64(x0: treeBase),
      machineReservations: firmware.machineReservations)
  }
}
