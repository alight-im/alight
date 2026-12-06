
/// Proof-carrying randomized placement for the measured kernel in a raw SoC
/// payload. Construction is internal: the virtual base, physical base and
/// geometry all come from one successful placement composition over the exact
/// authenticated and measured kernel member.
public struct SoCMeasuredKernelPlacement {
  public let measured: MeasuredBootSet
  public let geometry: MeasuredKernelGeometry
  public let virtualBase: UInt64
  public let physicalBase: UInt64

  /// The complete physical extent that must remain out of the usable memory
  /// map. Its length is already rounded to the target architecture's page.
  public var physicalExtent: SoCMemorySpan {
    SoCMemorySpan(base: physicalBase, length: geometry.bytes)
  }

  init(
    measured: MeasuredBootSet, geometry: MeasuredKernelGeometry,
    virtualBase: UInt64, physicalBase: UInt64
  ) {
    self.measured = measured
    self.geometry = geometry
    self.virtualBase = virtualBase
    self.physicalBase = physicalBase
  }
}

/// Exact reason raw-SoC measured-kernel placement cannot be produced.
///
/// Placement has no recovery fallback: measured-image geometry must be exact,
/// every virtual or physical draw must be fresh, and the selected extent must
/// satisfy the platform memory evidence. These cases distinguish those inputs
/// without weakening the all-or-nothing placement proof.
public enum SoCMeasuredKernelPlacementRefusal: Equatable, Sendable {
  /// The measured kernel bytes could not produce reservation geometry; the
  /// nested evidence is exact.
  case geometry(MeasuredKernelGeometryRefusal)
  /// No fresh entropy word was available for the independent virtual draw.
  case virtualEntropyUnavailable
  /// The virtual-position evidence cannot represent the measured geometry.
  case virtualPlacementUnavailable
  /// No fresh entropy word was available for a required physical draw.
  case physicalEntropyUnavailable
  /// Every admissible physical draw was rejected, the sampler reported no
  /// suitable extent, or eight fresh draws did not produce one placement.
  case physicalPlacementUnavailable
}

/// Choose the raw-SoC kernel's virtual and physical placements from fresh
/// platform entropy words, binding both to the exact measured kernel image and
/// preserving exact refusal evidence.
///
/// The virtual draw uses one fresh word and selects uniformly among the
/// section 7.6 power-of-two 2^18 positions of `positions`. The
/// physical draw uses separate fresh words and the unbiased rejection sampler
/// over every suitable position in normalized `memoryBanks`, excluding the
/// normalized static `reservations` and already pinned extents (the incoming
/// boot set, TBIB, outward-rounded device tree, tarboot payload and every
/// other firmware-owned extent). A `.drawAgain` word is never reused; at most
/// eight fresh physical draws are consumed before boot fails closed.
///
/// This performs no memory write and creates no mapping. The returned
/// `physicalExtent` must be passed as the kernel reservation to
/// `writeSoCMemoryMap` before image bytes are installed there; installation
/// itself remains `installMeasuredKernelAdmission`'s separate validation
/// boundary. Nil stores the first exact refusal in `refusal`.
@unsafe public func placeMeasuredKernelOnSoCAdmission(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  machine: UInt16,
  positions: KernelPositions,
  memoryBanks: UnsafeBufferPointer<SoCMemorySpan>,
  reservations: UnsafeBufferPointer<SoCMemorySpan>,
  pinned: UnsafeBufferPointer<SoCMemorySpan>,
  pageSize: UInt64,
  cuts: UnsafeMutableBufferPointer<UInt64>,
  entropyWord: () -> UInt64?,
  refusal: inout SoCMeasuredKernelPlacementRefusal?
) -> SoCMeasuredKernelPlacement? {
  refusal = nil
  func fail(_ why: SoCMeasuredKernelPlacementRefusal) -> SoCMeasuredKernelPlacement? {
    refusal = why
    return nil
  }
  var geometryRefusal: MeasuredKernelGeometryRefusal?
  guard
    let geometry = measuredKernelGeometryAdmission(
      measured: measured, archive: archive, machine: machine, refusal: &geometryRefusal)
  else { return fail(.geometry(geometryRefusal ?? .inconsistentLoadImage)) }
  guard let virtualWord = entropyWord() else { return fail(.virtualEntropyUnavailable) }
  guard
    let virtual = positions.base(bytes: geometry.bytes, alignment: geometry.alignment, word: virtualWord)
  else { return fail(.virtualPlacementUnavailable) }

  var draws = 0
  while draws < 8 {
    draws += 1
    guard let physicalWord = entropyWord() else { return fail(.physicalEntropyUnavailable) }
    switch chooseSoCPhysicalPlacement(
      memoryBanks: memoryBanks,
      reservations: reservations,
      pinned: pinned,
      pageSize: pageSize,
      bytes: geometry.bytes,
      alignment: geometry.alignment,
      randomWord: physicalWord,
      cuts: cuts)
    {
    case .placement(let physical)?:
      return SoCMeasuredKernelPlacement(
        measured: measured, geometry: geometry,
        virtualBase: virtual, physicalBase: physical)
    case .drawAgain?:
      continue
    case .unavailable?, .none:
      return fail(.physicalPlacementUnavailable)
    }
  }
  return fail(.physicalPlacementUnavailable)
}

/// Erasing compatibility form of `placeMeasuredKernelOnSoCAdmission`.
@unsafe public func placeMeasuredKernelOnSoC(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  machine: UInt16,
  positions: KernelPositions,
  memoryBanks: UnsafeBufferPointer<SoCMemorySpan>,
  reservations: UnsafeBufferPointer<SoCMemorySpan>,
  pinned: UnsafeBufferPointer<SoCMemorySpan>,
  pageSize: UInt64,
  cuts: UnsafeMutableBufferPointer<UInt64>,
  entropyWord: () -> UInt64?
) -> SoCMeasuredKernelPlacement? {
  var refusal: SoCMeasuredKernelPlacementRefusal?
  return placeMeasuredKernelOnSoCAdmission(
    measured: measured, archive: archive, machine: machine, positions: positions,
    memoryBanks: memoryBanks, reservations: reservations, pinned: pinned,
    pageSize: pageSize, cuts: cuts, entropyWord: entropyWord, refusal: &refusal)
}
