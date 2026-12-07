// The kernel's own view of its image (§7.5, §13.14): which zero-based
// extents are code, read-only data, relocated read-only data and writable
// data, and therefore which protections its page tables give them. Code is
// never writable; nothing writable is ever executable.

public enum KernelImageProtection: UInt8, Equatable, Sendable {
  /// Read and execute: `.text*`.
  case code = 0
  /// Read only: `.rodata` and the kernel's `.tirtrap` registration table.
  /// Unwind tables are foreign to the kernel role even though other native
  /// roles place them in this protection class.
  case readOnly = 1
  /// Written only by tarboot's relative relocations, read-only once the
  /// kernel maps itself.
  case relocatedReadOnly = 2
  /// Read and write, never execute: `.data`, `.bss`.
  case data = 3

  public var writable: Bool { self == .data }
  public var executable: Bool { self == .code }
}

/// The zero-based (link-time) boundaries of a kernel image. The kernel link
/// defines one symbol per boundary; the kernel reads them position
/// independently and hands the differences to `init`.
public struct KernelImageExtents: Equatable, Sendable {
  public let codeStart: UInt64
  public let codeEnd: UInt64
  public let readOnlyEnd: UInt64
  public let relocatedEnd: UInt64
  public let imageEnd: UInt64
  public let architecture: KernelImageArchitecture

  /// Boundaries must be page aligned and ascending; code must exist, start
  /// above the unmapped header page and the image must respect the limit.
  public init?(
    architecture: KernelImageArchitecture, codeStart: UInt64, codeEnd: UInt64,
    readOnlyEnd: UInt64, relocatedEnd: UInt64, imageEnd: UInt64
  ) {
    let page = architecture.pageBytes
    guard codeStart >= page, codeStart < codeEnd, codeEnd <= readOnlyEnd,
      readOnlyEnd <= relocatedEnd, relocatedEnd <= imageEnd, imageEnd <= kernelImageByteLimit,
      codeStart % page == 0, codeEnd % page == 0, readOnlyEnd % page == 0,
      relocatedEnd % page == 0, imageEnd % page == 0
    else { return nil }
    self.architecture = architecture
    self.codeStart = codeStart
    self.codeEnd = codeEnd
    self.readOnlyEnd = readOnlyEnd
    self.relocatedEnd = relocatedEnd
    self.imageEnd = imageEnd
  }
}

/// One contiguous run of kernel image pages with a single protection.
public struct KernelImageMapping: Equatable, Sendable {
  public let virtualAddress: UInt64
  public let physicalAddress: UInt64
  public let bytes: UInt64
  public let protection: KernelImageProtection
}

/// The mappings of a placed kernel image, in ascending address order.
public struct KernelImageMap: Equatable, Sendable {
  public let extents: KernelImageExtents
  public let virtualBase: UInt64
  public let physicalBase: UInt64

  /// Admits only a base among the 2^18 positions and a physical extent that
  /// does not wrap; anything else is a broken or hostile handoff.
  public init?(extents: KernelImageExtents, virtualBase: UInt64, physicalBase: UInt64) {
    guard
      kernelVirtualBaseIsAdmissible(
        extents.architecture, base: virtualBase, bytes: extents.imageEnd),
      kernelPhysicalBaseIsAdmissible(
        extents.architecture, base: physicalBase, bytes: extents.imageEnd)
    else { return nil }
    self.extents = extents
    self.virtualBase = virtualBase
    self.physicalBase = physicalBase
  }

  public static let mappingCount = 4

  /// Mapping `index` (0 ..< 4): code, read-only, relocated read-only, data.
  /// An empty class yields nil. The page below `codeStart` is never mapped.
  public func mapping(_ index: Int) -> KernelImageMapping? {
    let start: UInt64
    let end: UInt64
    let protection: KernelImageProtection
    switch index {
    case 0: (start, end, protection) = (extents.codeStart, extents.codeEnd, .code)
    case 1: (start, end, protection) = (extents.codeEnd, extents.readOnlyEnd, .readOnly)
    case 2:
      (start, end, protection) = (extents.readOnlyEnd, extents.relocatedEnd, .relocatedReadOnly)
    case 3: (start, end, protection) = (extents.relocatedEnd, extents.imageEnd, .data)
    default: return nil
    }
    guard start < end else { return nil }
    return KernelImageMapping(
      virtualAddress: virtualBase + start, physicalAddress: physicalBase + start,
      bytes: end - start, protection: protection)
  }

  /// The protection of a kernel virtual address, or nil outside the mapped
  /// image. One comparison chain; no scan.
  public func protection(at address: UInt64) -> KernelImageProtection? {
    guard address >= virtualBase else { return nil }
    let offset = address - virtualBase
    if offset < extents.codeStart { return nil }
    if offset < extents.codeEnd { return .code }
    if offset < extents.readOnlyEnd { return .readOnly }
    if offset < extents.relocatedEnd { return .relocatedReadOnly }
    if offset < extents.imageEnd { return .data }
    return nil
  }

  /// Translate a kernel image virtual address to its physical address.
  public func physical(for address: UInt64) -> UInt64? {
    protection(at: address) == nil ? nil : physicalBase + (address - virtualBase)
  }
}
