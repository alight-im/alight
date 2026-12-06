// Tarwin §7.5: the kernel is one image of profile `kernel`, position
// independent, mapped in the upper half of the address space. §7.6: its
// virtual base is one of exactly 2^18 aligned positions in the kernel's
// region. This file is the single definition of that region and position
// set; tarboot draws from it and the kernel re-proves the handed-off base
// against it before trusting any relocated pointer.

/// The three CPU targets a Tarwin kernel image is linked for.
public enum KernelImageArchitecture: UInt8, Equatable, Sendable {
  case aarch64 = 0
  case x64 = 1
  case rv64 = 2

  /// ELF `e_machine` of a kernel image for this architecture.
  public var machine: UInt16 {
    switch self {
    case .aarch64: return 183
    case .x64: return 62
    case .rv64: return 243
    }
  }

  public init?(machine: UInt16) {
    switch machine {
    case 183: self = .aarch64
    case 62: self = .x64
    case 243: self = .rv64
    default: return nil
    }
  }

  /// §7.1 segment page: 16 KiB on aarch64, 4 KiB on x64 and rv64.
  public var pageBytes: UInt64 { self == .aarch64 ? 16384 : 4096 }

  /// Distance between adjacent §7.6 positions: one last-level block of the
  /// architecture's kernel page tables (32 MiB with the 16 KiB granule,
  /// 2 MiB with 4 KiB pages), so a kernel image can always be block mapped.
  public var positionAlignment: UInt64 { self == .aarch64 ? 1 << 25 : 1 << 21 }

  /// The architecture built by the current compilation, when it is one of
  /// the kernel targets.
  public static var current: KernelImageArchitecture? {
    #if arch(arm64)
      return .aarch64
    #elseif arch(x86_64)
      return .x64
    #elseif arch(riscv64)
      return .rv64
    #else
      return nil
    #endif
  }
}

/// §7.6 and §13.9: exactly 2^18 positions, 18 bits of entropy.
public let kernelImagePositionBits: UInt64 = 18
public let kernelImagePositionCount: UInt64 = 1 << kernelImagePositionBits

/// Largest zero-based image extent a kernel image may claim. Every one of
/// the 2^18 positions leaves room for an image of this size.
public let kernelImageByteLimit: UInt64 = 1 << 30

/// The exact measured load geometry of one kernel image.
///
/// `bytes` is the complete zero-based PT_LOAD extent rounded up to the
/// architecture page, including the deliberately unmapped ELF-header page and
/// every alignment gap between protection classes. `alignment` is the
/// strictest alignment required by any load segment, never smaller than the
/// architecture page. It constrains physical placement independently of the
/// fixed virtual position lattice. Both values come from authenticated image
/// bytes. They are the only correct inputs to physical placement, exact
/// reservation and handoff-depth validation; the ELF file length is not the
/// reservation size.
public struct KernelImagePlacementGeometry: Equatable, Sendable {
  public let architecture: KernelImageArchitecture
  public let bytes: UInt64
  public let alignment: UInt64

  public init?(architecture: KernelImageArchitecture, bytes: UInt64, alignment: UInt64) {
    guard bytes != 0, bytes <= kernelImageByteLimit,
      bytes % architecture.pageBytes == 0,
      alignment != 0, alignment & (alignment - 1) == 0,
      alignment >= architecture.pageBytes
    else { return nil }
    self.architecture = architecture
    self.bytes = bytes
    self.alignment = alignment
  }
}

/// The number of aligned starts inside one contiguous free physical range
/// that can hold `geometry`.
///
/// The strictest authenticated load alignment determines both the first
/// candidate after `range.lowerBound` and the stride between candidates.
/// This is allocation-free architecture evidence shared by the boot-options
/// memory-map placement proof and by flat staging images; neither consumer
/// may reimplement the stride from the architecture page or ELF file length.
public func kernelPhysicalPositionCount(
  in range: Range<UInt64>, geometry: KernelImagePlacementGeometry
) -> UInt64 {
  let alignmentSkip = (0 &- range.lowerBound) & (geometry.alignment - 1)
  guard range.lowerBound <= UInt64.max - alignmentSkip else { return 0 }
  let first = range.lowerBound + alignmentSkip
  guard first < range.upperBound, geometry.bytes <= range.upperBound - first else { return 0 }
  return 1 + (range.upperBound - first - geometry.bytes) / geometry.alignment
}

/// The physical base of `rank` in the contiguous position set counted by
/// `kernelPhysicalPositionCount`, or nil when the rank is outside that set.
public func kernelPhysicalBase(
  in range: Range<UInt64>, geometry: KernelImagePlacementGeometry, rank: UInt64
) -> UInt64? {
  guard rank < kernelPhysicalPositionCount(in: range, geometry: geometry) else { return nil }
  let alignmentSkip = (0 &- range.lowerBound) & (geometry.alignment - 1)
  return range.lowerBound + alignmentSkip + rank * geometry.alignment
}

/// The kernel image's region of the upper half: the highest two position
/// spans of the address space. Positions fill the lower span; the upper
/// span keeps every position's image below the top of the address space on
/// every supported translation width (the region lies inside the upper
/// 2^47 bytes on all three architectures).
public func kernelImageRegion(_ architecture: KernelImageArchitecture) -> Range<UInt64> {
  let span = kernelImagePositionCount * architecture.positionAlignment
  let lower = 0 &- 2 * span
  return lower..<(lower + span + kernelImageByteLimit)
}

/// The virtual base of position `index` (0 ..< 2^18).
public func kernelImagePosition(
  _ architecture: KernelImageArchitecture, index: UInt64
) -> UInt64? {
  guard index < kernelImagePositionCount else { return nil }
  return kernelImageRegion(architecture).lowerBound + index * architecture.positionAlignment
}

/// The position index of `base`, or nil when `base` is not one of the 2^18
/// positions.
public func kernelImagePositionIndex(
  _ architecture: KernelImageArchitecture, base: UInt64
) -> UInt64? {
  let region = kernelImageRegion(architecture)
  guard base >= region.lowerBound else { return nil }
  let offset = base - region.lowerBound
  guard offset % architecture.positionAlignment == 0 else { return nil }
  let index = offset / architecture.positionAlignment
  return index < kernelImagePositionCount ? index : nil
}

/// Whether a kernel image of `bytes` zero-based extent may run at `base`:
/// the base is one of the 2^18 positions and the image is nonempty, page
/// granular and within the limit every position guarantees.
public func kernelVirtualBaseIsAdmissible(
  _ architecture: KernelImageArchitecture, base: UInt64, bytes: UInt64
) -> Bool {
  guard bytes != 0, bytes <= kernelImageByteLimit, bytes % architecture.pageBytes == 0
  else { return false }
  return kernelImagePositionIndex(architecture, base: base) != nil
}

/// Whether a physical placement can hold the image: page aligned, nonzero
/// extent, no wrap. Suitability of the memory itself is tarboot's proof.
public func kernelPhysicalBaseIsAdmissible(
  _ architecture: KernelImageArchitecture, base: UInt64, bytes: UInt64
) -> Bool {
  bytes != 0 && bytes % architecture.pageBytes == 0 && base % architecture.pageBytes == 0
    && base <= UInt64.max - (bytes - 1)
}
