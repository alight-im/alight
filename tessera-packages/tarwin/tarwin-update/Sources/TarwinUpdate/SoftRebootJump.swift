// Tarwin §29.3 step 3: what the reserved trampoline is entered with. The
// trampolines themselves are `trampoline/{aarch64,x64,rv64}.S`; each leaves
// the processor in the kernel entry state of §6.6.

public enum SoftRebootISA: Sendable {
  case aarch64
  case x64
  case rv64
}

/// The arguments of `tarwin_soft_reboot_trampoline`, checked against the
/// layout they came from.
public struct SoftRebootJump: Equatable, Sendable {
  /// Physical address of the new kernel's entry point.
  public let entry: UInt64
  /// Physical address of the boot information block.
  public let blockAddress: UInt64
  /// Physical address the trampoline's code is copied to and entered at.
  public let trampoline: UInt64
  /// aarch64: the loaded images, cleaned to the point of coherency.
  /// x64: `third` is the identity translation root. rv64: `third` is the hart
  /// identifier and `fourth` the firmware-attested last implemented identity
  /// of the boot hart's supervisor IMSIC interrupt file. The trampoline's
  /// third and fourth arguments.
  public let third: UInt64
  public let fourth: UInt64

  /// Describe the jump into a kernel placed at `kernel` whose entry point is
  /// `entryOffset` bytes into the image. `processor` is the boot hart on
  /// rv64 and ignored elsewhere. `rv64InterruptLastIdentity` is required on
  /// rv64 and ignored elsewhere; on a production machine it is the
  /// `interruptLastIdentity` fact of the boot hart's composition-admitted
  /// `RV64BootInterruptFile`, never a number supplied independently by the
  /// kernel being replaced. Machine probes may pass their emulator's
  /// attested width directly because they are the firmware composition.
  /// Nil when the entry is outside
  /// the image or misaligned for the ISA, when x64 has no translation tables
  /// reserved, or when rv64 has no architecturally valid firmware-attested
  /// IMSIC width.
  public init?(
    isa: SoftRebootISA, layout: SoftRebootLayout, kernel: PhysicalExtent, entryOffset: UInt64,
    processor: UInt64, rv64InterruptLastIdentity: UInt16? = nil
  ) {
    guard layout.kernelSpace.contains(kernel), entryOffset < kernel.length else { return nil }
    entry = kernel.base + entryOffset
    blockAddress = layout.blockAddress
    trampoline = layout.trampoline.base
    switch isa {
    case .aarch64:
      guard entry & 3 == 0 else { return nil }
      // Block, map, boot set and kernel are contiguous in the layout.
      third = layout.bootData.base
      fourth = kernel.end
    case .x64:
      // The copied trampoline can leave LA57 only through a compatibility-
      // mode transition, whose far pointers and control-register write carry
      // 32 bits. Its page and the root page therefore have to be below 4 GiB.
      // This is a placement rule of the handoff, not a limit on where the new
      // kernel image itself may be placed.
      guard layout.translation.length >= 8192,
        layout.trampoline.end <= UInt64(1) << 32,
        layout.translation.base <= 0xffff_f000
      else { return nil }
      third = layout.translation.base
      fourth = 0
    case .rv64:
      guard entry & 1 == 0,
        let lastIdentity = rv64InterruptLastIdentity,
        lastIdentity >= 63 && lastIdentity <= 2047 && lastIdentity & 63 == 63
      else { return nil }
      third = processor
      fourth = UInt64(lastIdentity)
    }
  }
}

/// How many 4096-byte pages `writeX64IdentityRoot` needs to map
/// `[0, limit)`. The four-level root covers the architectural 48-bit
/// identity half: one PDPT page for every 512 GiB and, without 1 GiB leaves,
/// one page-directory page for every GiB.
public func x64IdentityRootPages(limit: UInt64, gigabytePages: Bool) -> UInt64? {
  guard limit != 0, limit <= UInt64(1) << 48 else { return nil }
  let gigabytes = (limit + (UInt64(1) << 30) - 1) >> 30
  let pdptPages = (gigabytes + 511) / 512
  return gigabytePages ? 1 + pdptPages : 1 + pdptPages + gigabytes
}

/// Write four-level tables that map `[0, limit)` (rounded up to 1 GiB) at
/// its own address, writable and executable, as §6.6 requires of the tables
/// a kernel is entered with. `tables` is the memory at physical address
/// `physical`; the root is its first page. `gigabytePages` says whether the
/// processor supports 1 GiB leaves; without them 2 MiB leaves are used.
/// Returns the root's physical address, which is also the exact neutral CR3
/// value the trampoline installs: page-aligned with PCID, cache-control and
/// linear-address-mask mode bits zero. Memory at or above 2^48 cannot be
/// identity-mapped by a four-level x64 root and is refused rather than
/// aliased into low memory. The root page itself must be below 4 GiB: when
/// the replaced kernel left LA57 active the trampoline's compatibility-mode
/// transition writes CR3 with a 32-bit value. Other table pages may cross
/// that boundary because they are consumed only after long mode is restored.
public func writeX64IdentityRoot(
  tables: UnsafeMutableRawBufferPointer, physical: UInt64, limit: UInt64, gigabytePages: Bool
) -> UInt64? {
  guard let pages = x64IdentityRootPages(limit: limit, gigabytePages: gigabytePages),
    physical != 0, physical & 4095 == 0, UInt64(tables.count) >= pages * 4096,
    physical <= 0xffff_f000
  else { return nil }
  for i in 0..<Int(pages) * 4096 { tables[i] = 0 }
  func put(_ page: UInt64, _ index: UInt64, _ value: UInt64) {
    tables.storeBytes(
      of: value.littleEndian, toByteOffset: Int(page * 4096 + index * 8), as: UInt64.self)
  }
  let present: UInt64 = 0x3  // present, writable
  let leaf: UInt64 = 0x83  // present, writable, page size
  let gigabytes = (limit + (UInt64(1) << 30) - 1) >> 30
  let pdptPages = (gigabytes + 511) / 512
  for g in 0..<gigabytes {
    let slot = g / 512
    let pdpt = 1 + slot
    put(0, slot, (physical + pdpt * 4096) | present)
    if gigabytePages {
      put(pdpt, g % 512, g << 30 | leaf)
    } else {
      let directory = 1 + pdptPages + g
      put(pdpt, g % 512, (physical + directory * 4096) | present)
      for m in UInt64(0)..<512 { put(directory, m, (g << 30 | m << 21) | leaf) }
    }
  }
  return physical
}
