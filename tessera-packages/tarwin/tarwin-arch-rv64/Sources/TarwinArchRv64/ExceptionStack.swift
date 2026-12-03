import KCore

/// Validated per-CPU exception/interrupt stack topology under Tarwin §8.3.
/// The ordinary stack has the same exact 24 KiB size, guard and contiguous
/// backing rules as an rv64 kernel thread stack; its Zicfiss pages use the
/// dedicated supervisor shadow encoding. The control range is the pinned
/// per-CPU block whose address is `tp` in the kernel and `sscratch` during
/// user execution. CPU publication and stvec installation remain composition
/// obligations.
public struct RvPerCPUExceptionStack: Sendable {
  public static let pageBytes: UInt64 = 4096
  public static let stackBytes: UInt64 = 24576
  public static let maximumShadowBytes: UInt64 = 1 << 20
  public static let physicalLimit = UInt64(1) << 56

  public let control: Range<UInt64>
  public let controlPhysical: Range<UInt64>
  public let stack: Range<UInt64>
  public let stackPhysical: Range<UInt64>
  public let shadow: Range<UInt64>
  public let shadowPhysical: Range<UInt64>

  @_semantics("tarwin.context.any")
  public var stackTop: UInt64 { stack.upperBound }

  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing RvKernelTranslation,
    controlVA: UInt64, controlPA: UInt64, controlBytes: UInt64,
    stackVA: UInt64, stackPA: UInt64,
    shadowVA: UInt64, shadowPA: UInt64, shadowBytes: UInt64
  ) {
    let page = Self.pageBytes
    let physicalLimit = Self.physicalLimit
    guard controlBytes < physicalLimit
    else { return nil }
    guard controlBytes >= UInt64(Rv64PerCPULayout.minimumSize), controlBytes & 7 == 0,
      controlVA & UInt64(Rv64PerCPULayout.alignment - 1) == 0,
      controlPA & UInt64(Rv64PerCPULayout.alignment - 1) == 0,
      rvCanonicalKernelAddress(controlVA, sv57: tables.sv57),
      controlVA <= UInt64.max - controlBytes,
      controlPA != 0, controlPA < physicalLimit,
      controlPA <= physicalLimit - controlBytes,
      (controlVA ^ controlPA) & (page - 1) == 0,
      stackVA >= rvKernelHalfBase(sv57: tables.sv57) + page,
      stackVA <= UInt64.max - Self.stackBytes,
      shadowVA >= rvKernelHalfBase(sv57: tables.sv57),
      shadowBytes >= page, shadowBytes & (page - 1) == 0,
      shadowBytes <= Self.maximumShadowBytes,
      shadowVA <= UInt64.max - shadowBytes,
      (stackVA | stackPA | shadowVA | shadowPA) & (page - 1) == 0,
      stackPA != 0, shadowPA != 0,
      stackPA <= physicalLimit - Self.stackBytes,
      shadowPA <= physicalLimit - shadowBytes
    else { return nil }

    let controlRange = controlVA..<(controlVA + controlBytes)
    let controlPhysical = controlPA..<(controlPA + controlBytes)
    // Control bytes may share their first and last page with the wider
    // per-CPU object, but no part of either backing page may alias the trap
    // stack or its shadow storage.
    let controlPageOffset = controlPA & (page - 1)
    let controlPageCount = (controlBytes + controlPageOffset + page - 1) / page
    let controlPhysicalPageStart = controlPA - controlPageOffset
    let controlPhysicalPageEnd = controlPhysicalPageStart + controlPageCount * page
    let controlPhysicalPages = controlPhysicalPageStart..<controlPhysicalPageEnd
    let stackRange = stackVA..<(stackVA + Self.stackBytes)
    let stackPhysical = stackPA..<(stackPA + Self.stackBytes)
    let shadowRange = shadowVA..<(shadowVA + shadowBytes)
    let shadowPhysical = shadowPA..<(shadowPA + shadowBytes)
    let guardedReservation = (stackVA - page)..<stackRange.upperBound

    let guardVA = stackVA - page
    let guard2MiB = guardVA & ~(RvLargePageLevel.page2MiB.bytes - 1)
    let guard1GiB = guardVA & ~(RvLargePageLevel.page1GiB.bytes - 1)
    guard tables.leaf(guardVA) == nil,
      tables.largeLeaf(guard2MiB, level: .page2MiB) == nil,
      tables.largeLeaf(guard1GiB, level: .page1GiB) == nil,
      !controlRange.overlaps(guardedReservation),
      !controlRange.overlaps(shadowRange),
      !shadowRange.overlaps(guardedReservation),
      !controlPhysicalPages.overlaps(stackPhysical),
      !controlPhysicalPages.overlaps(shadowPhysical),
      !shadowPhysical.overlaps(stackPhysical)
    else { return nil }

    var offset: UInt64 = 0
    while offset < Self.stackBytes {
      guard tables.leaf(stackVA + offset) == rvKernelPageCached(
        stackPA + offset, write: true, execute: false,
        cachePolicy: .writeBack, global: false)
      else { return nil }
      offset += page
    }

    offset = 0
    while offset < shadowBytes {
      guard tables.leaf(shadowVA + offset) == rvSupervisorShadowStackPage(shadowPA + offset)
      else { return nil }
      offset += page
    }

    var virtualPage = controlVA & ~(page - 1)
    var physicalPage = controlPA & ~(page - 1)
    let lastByte = controlRange.upperBound - 1
    while virtualPage <= lastByte {
      guard tables.leaf(virtualPage) == rvKernelPageCached(
        physicalPage, write: true, execute: false,
        cachePolicy: .writeBack, global: false),
        virtualPage <= UInt64.max - page,
        physicalPage <= physicalLimit - page
      else { return nil }
      virtualPage += page
      physicalPage += page
    }

    control = controlRange
    self.controlPhysical = controlPhysical
    stack = stackRange
    self.stackPhysical = stackPhysical
    shadow = shadowRange
    self.shadowPhysical = shadowPhysical
  }
}
