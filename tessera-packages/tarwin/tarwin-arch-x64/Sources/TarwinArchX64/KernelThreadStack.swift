import KCore

/// Validated memory topology for one x64 kernel thread stack under Tarwin
/// §8.3: exactly 24 KiB (six 4 KiB pages), a guard page immediately below it,
/// and page-aligned supervisor shadow-stack storage beside it. The type is a
/// pre-activation proof of contiguous backing and exact initial leaf shapes;
/// pinning, alias exclusion, token
/// construction with WRSS and CPU publication remain composition obligations.
public struct X64KernelThreadStack: Sendable {
  public static let pageBytes: UInt64 = 4096
  public static let stackBytes: UInt64 = 24576
  public static let maximumShadowBytes: UInt64 = 1 << 20

  public let stack: Range<UInt64>
  public let shadow: Range<UInt64>
  public let stackPhysical: Range<UInt64>
  public let shadowPhysical: Range<UInt64>

  @_semantics("tarwin.context.any")
  public var stackTop: UInt64 { stack.upperBound }

  /// The token location for a first thread. Its following qword is the
  /// thread-entry return continuation consumed by the first context-switch
  /// RET, matching `x64InitialSupervisorShadowStack`.
  @_semantics("tarwin.context.any")
  public var initialShadowTokenAddress: UInt64 { shadow.upperBound - 16 }

  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing X64KernelTranslation,
    stackVA: UInt64, stackPA: UInt64,
    shadowVA: UInt64, shadowPA: UInt64, shadowBytes: UInt64
  ) {
    let page = Self.pageBytes
    let physicalLimit = UInt64(1) << UInt64(tables.paBits)
    guard stackVA >= x64KernelHalfBase(la57: tables.la57) + page,
      stackVA <= UInt64.max - Self.stackBytes,
      shadowVA >= x64KernelHalfBase(la57: tables.la57),
      shadowBytes >= page, shadowBytes & (page - 1) == 0,
      shadowBytes <= Self.maximumShadowBytes,
      shadowVA <= UInt64.max - shadowBytes,
      (stackVA | stackPA | shadowVA | shadowPA) & (page - 1) == 0,
      stackPA != 0, shadowPA != 0,
      stackPA < physicalLimit, shadowPA < physicalLimit,
      stackPA <= physicalLimit - Self.stackBytes,
      shadowPA <= physicalLimit - shadowBytes
    else { return nil }

    let stackRange = stackVA..<(stackVA + Self.stackBytes)
    let shadowRange = shadowVA..<(shadowVA + shadowBytes)
    let stackPhysical = stackPA..<(stackPA + Self.stackBytes)
    let shadowPhysical = shadowPA..<(shadowPA + shadowBytes)
    let guardedReservation = (stackVA - page)..<stackRange.upperBound

    let guardVA = stackVA - page
    let guard2MiB = guardVA & ~(X64LargePageLevel.page2MiB.bytes - 1)
    let guard1GiB = guardVA & ~(X64LargePageLevel.page1GiB.bytes - 1)
    guard tables.leaf(guardVA) == nil,
      tables.largeLeaf(guard2MiB, level: .page2MiB) == nil,
      tables.largeLeaf(guard1GiB, level: .page1GiB) == nil,
      !shadowRange.overlaps(guardedReservation),
      !shadowPhysical.overlaps(stackPhysical)
    else { return nil }

    var offset: UInt64 = 0
    while offset < Self.stackBytes {
      let physical = stackPA + offset
      guard tables.leaf(stackVA + offset) == x64KernelPageCached(
        physical, paBits: tables.paBits, write: true, execute: false,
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

    stack = stackRange
    shadow = shadowRange
    self.stackPhysical = stackPhysical
    self.shadowPhysical = shadowPhysical
  }
}
