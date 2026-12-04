/// Validated memory topology for one aarch64 kernel thread stack under
/// Tarwin §8.3: exactly two 16 KiB pages (32 KiB), a guard page immediately
/// below them, and nonzero page-aligned shadow-stack storage beside them.
///
/// The shadow pages are validated in their pre-publication writable form
/// because `tarwin_aarch64_context_init` seeds the first return entry with an
/// ordinary store. The composition must subsequently give them the machine's
/// GCS treatment before activating the context when FEAT_GCS is in use, and
/// must exclude every writable alias either way. This type proves the memory
/// topology and contiguous backing; enabling GCS is a separate architectural
/// composition step.
public struct ArmKernelThreadStack: Sendable {
  public static let pageBytes: UInt64 = 16384
  public static let stackBytes: UInt64 = 32768

  public let stack: Range<UInt64>
  public let shadow: Range<UInt64>
  public let stackPhysical: Range<UInt64>
  public let shadowPhysical: Range<UInt64>

  @_semantics("tarwin.context.any")
  public var stackTop: UInt64 { stack.upperBound }
  /// Initial GCSPR value: the last eight-byte slot of the shadow storage.
  /// The context initializer writes the first return target there. After the
  /// first return the pointer becomes `shadow.upperBound`, the empty initial
  /// high-water mark; subsequent calls push downward in the normal GCS order.
  @_semantics("tarwin.context.any")
  public var initialShadowPointer: UInt64 { shadow.upperBound - 8 }

  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing ArmKernelTranslation,
    stackVA: UInt64, stackPA: UInt64,
    shadowVA: UInt64, shadowPA: UInt64, shadowBytes: UInt64
  ) {
    let page = Self.pageBytes
    let kernelBase = armKernelHalfBase(format: tables.format)
    let physicalLimit = tables.format.physicalLimit
    guard stackVA >= kernelBase,
      stackVA <= UInt64.max - Self.stackBytes,
      shadowVA >= kernelBase,
      shadowBytes != 0, shadowBytes & (page - 1) == 0,
      shadowBytes <= physicalLimit,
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

    // The guard is part of the stack reservation even though it has no frame.
    // Neither stack-like range may overlap the other in either address space.
    guard stackVA >= kernelBase + page,
      tables.isGuard(stackVA - page),
      !shadowRange.overlaps((stackVA - page)..<stackRange.upperBound),
      !shadowPhysical.overlaps(stackPhysical)
    else { return nil }

    guard tables.mapsPrivateDataPage(stackRange.lowerBound, physical: stackPhysical.lowerBound),
      tables.mapsPrivateDataPage(
        stackRange.lowerBound + page, physical: stackPhysical.lowerBound + page)
    else { return nil }

    var offset: UInt64 = 0
    while offset < shadowBytes {
      guard tables.mapsPrivateDataPage(
        shadowRange.lowerBound + offset, physical: shadowPhysical.lowerBound + offset)
      else { return nil }
      offset += page
    }

    stack = stackRange
    shadow = shadowRange
    self.stackPhysical = stackPhysical
    self.shadowPhysical = shadowPhysical
  }
}
