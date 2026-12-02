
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

/// Choose the raw-SoC kernel's virtual and physical placements from fresh
/// platform entropy words, binding both to the exact measured kernel image.
///
/// The virtual draw uses one fresh word and selects uniformly among the
/// section 7.6 power-of-two 2^18 aligned positions in `virtualRegion`. The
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
/// itself remains `installMeasuredKernel`'s separate validation boundary.
@unsafe public func placeMeasuredKernelOnSoC(
  measured: MeasuredBootSet,
  archive: UnsafeRawBufferPointer,
  machine: UInt16,
  virtualRegion: Range<UInt64>,
  memoryBanks: UnsafeBufferPointer<SoCMemorySpan>,
  reservations: UnsafeBufferPointer<SoCMemorySpan>,
  pinned: UnsafeBufferPointer<SoCMemorySpan>,
  cuts: UnsafeMutableBufferPointer<UInt64>,
  entropyWord: () -> UInt64?
) -> SoCMeasuredKernelPlacement? {
  guard let geometry = measuredKernelGeometry(measured: measured, archive: archive, machine: machine),
    let virtualWord = entropyWord(),
    let virtual = virtualBase(
      region: virtualRegion, bytes: geometry.bytes,
      alignment: geometry.alignment, word: virtualWord)
  else { return nil }

  var draws = 0
  while draws < 8 {
    draws += 1
    guard let physicalWord = entropyWord() else { return nil }
    switch chooseSoCPhysicalPlacement(
      memoryBanks: memoryBanks,
      reservations: reservations,
      pinned: pinned,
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
      return nil
    }
  }
  return nil
}
