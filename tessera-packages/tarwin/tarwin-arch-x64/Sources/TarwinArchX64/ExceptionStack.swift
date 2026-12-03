import KCore

/// Validated per-CPU exception/interrupt stack topology under Tarwin §8.3.
/// The ordinary stack has the same exact 24 KiB size, guard and contiguous
/// backing rules as an x64 kernel thread stack; its supervisor shadow-stack
/// pages use the dedicated CET encoding. The control range is the pinned
/// future GS-base block consumed by entry assembly. This type proves memory
/// shape only: CPU publication, IST/ISST policy and interrupt-controller
/// installation remain composition obligations.
public struct X64PerCPUExceptionStack: Sendable {
  public static let pageBytes: UInt64 = 4096
  public static let stackBytes: UInt64 = 24576
  public static let maximumShadowBytes: UInt64 = 1 << 20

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
    tables: borrowing X64KernelTranslation,
    controlVA: UInt64, controlPA: UInt64, controlBytes: UInt64,
    stackVA: UInt64, stackPA: UInt64,
    shadowVA: UInt64, shadowPA: UInt64, shadowBytes: UInt64
  ) {
    let page = Self.pageBytes
    let physicalLimit = UInt64(1) << UInt64(tables.paBits)
    guard controlBytes < physicalLimit
    else { return nil }
    guard controlBytes >= UInt64(X64PerCPULayout.minimumSize), controlBytes & 7 == 0,
      controlVA & UInt64(X64PerCPULayout.alignment - 1) == 0,
      controlPA & UInt64(X64PerCPULayout.alignment - 1) == 0,
      x64CanonicalKernelAddress(controlVA, la57: tables.la57),
      controlVA <= UInt64.max - controlBytes,
      controlPA != 0, controlPA < physicalLimit,
      controlPA <= physicalLimit - controlBytes,
      // A contiguous physical control range represents the virtual range only
      // when both sides have the same offset inside their 4 KiB pages.
      (controlVA ^ controlPA) & (page - 1) == 0,
      stackVA >= x64KernelHalfBase(la57: tables.la57) + page,
      stackVA <= UInt64.max - Self.stackBytes,
      shadowVA >= x64KernelHalfBase(la57: tables.la57),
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
    let guard2MiB = guardVA & ~(X64LargePageLevel.page2MiB.bytes - 1)
    let guard1GiB = guardVA & ~(X64LargePageLevel.page1GiB.bytes - 1)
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
      guard tables.leaf(stackVA + offset) == x64KernelPageCached(
        stackPA + offset, paBits: tables.paBits, write: true, execute: false,
        cachePolicy: .writeBack, global: false)
      else { return nil }
      offset += page
    }

    offset = 0
    while offset < shadowBytes {
      guard tables.leaf(shadowVA + offset) == x64SupervisorShadowStackPage(
        shadowPA + offset, paBits: tables.paBits)
      else { return nil }
      offset += page
    }

    // Validate only pages touched by the control block. Other bytes in those
    // pages may belong to the wider architecture-independent per-CPU struct;
    // ownership of that complete pinned allocation remains with composition.
    var virtualPage = controlVA & ~(page - 1)
    var physicalPage = controlPA & ~(page - 1)
    let lastByte = controlRange.upperBound - 1
    while virtualPage <= lastByte {
      guard tables.leaf(virtualPage) == x64KernelPageCached(
        physicalPage, paBits: tables.paBits, write: true, execute: false,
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
