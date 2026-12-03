import KCore

/// Validated memory topology for one rv64 kernel thread stack under Tarwin
/// §8.3: exactly 24 KiB (six 4 KiB pages), a guard page immediately below it,
/// and page-aligned Zicfiss supervisor shadow-stack storage beside it. The
/// type is a pre-activation proof of contiguous backing and exact initial leaf
/// shapes; pinning, alias
/// exclusion, shadow-memory publication with shadow-stack instructions and
/// CPU activation remain composition obligations.
public struct RvKernelThreadStack: Sendable {
  public static let pageBytes: UInt64 = 4096
  public static let stackBytes: UInt64 = 24576
  public static let maximumShadowBytes: UInt64 = 1 << 20

  public let stack: Range<UInt64>
  public let shadow: Range<UInt64>
  public let stackPhysical: Range<UInt64>
  public let shadowPhysical: Range<UInt64>

  @_semantics("tarwin.context.any")
  public var stackTop: UInt64 { stack.upperBound }

  /// SSP for a first thread after composition publishes one thread-entry
  /// continuation in the final qword, matching
  /// `rvInitialSupervisorShadowStack`.
  @_semantics("tarwin.context.any")
  public var initialShadowPointer: UInt64 { shadow.upperBound - 8 }

  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing RvKernelTranslation,
    stackVA: UInt64, stackPA: UInt64,
    shadowVA: UInt64, shadowPA: UInt64, shadowBytes: UInt64
  ) {
    let page = Self.pageBytes
    let physicalLimit = UInt64(1) << 56
    guard stackVA >= rvKernelHalfBase(sv57: tables.sv57) + page,
      stackVA <= UInt64.max - Self.stackBytes,
      shadowVA >= rvKernelHalfBase(sv57: tables.sv57),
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
    let guard2MiB = guardVA & ~(RvLargePageLevel.page2MiB.bytes - 1)
    let guard1GiB = guardVA & ~(RvLargePageLevel.page1GiB.bytes - 1)
    guard tables.leaf(guardVA) == nil,
      tables.largeLeaf(guard2MiB, level: .page2MiB) == nil,
      tables.largeLeaf(guard1GiB, level: .page1GiB) == nil,
      !shadowRange.overlaps(guardedReservation),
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

    stack = stackRange
    shadow = shadowRange
    self.stackPhysical = stackPhysical
    self.shadowPhysical = shadowPhysical
  }
}
