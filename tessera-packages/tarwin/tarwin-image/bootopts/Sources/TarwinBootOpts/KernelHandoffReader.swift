import TarwinBoot
import TarwinImage

/// A boot information block that passed both TarwinBoot's byte-level
/// handoff validation and this package's deeper structural proof.
public struct KernelHandoff {
  public let boot: BootInfo
  public let admission: KernelHandoffAdmission

  public init(boot: BootInfo, admission: KernelHandoffAdmission) {
    self.boot = boot
    self.admission = admission
  }
}

// Invariant: the caller of this `@unsafe` function vouches that `map` is a
// stable readable mapping of at least `(index + 1) * 32` bytes for every
// index below the block's map count. The function only reads those bytes;
// it never follows a physical address as a pointer.
@unsafe private func kernelHandoffMapRegion(
  _ map: UnsafeRawBufferPointer, index: UInt64
) -> PhysicalRegion? {
  guard index <= UInt64.max / 32 else { return nil }
  let count = UInt64(map.count)
  let byteOffset = index * 32
  guard count >= 32, byteOffset <= count - 32 else { return nil }
  let offset = Int(byteOffset)
  func word(_ plus: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 {
      value |= UInt64(unsafe map[offset + plus + byte]) << UInt64(byte * 8)
    }
    return value
  }
  let typeAndAttributes = word(16)
  // The fourth word is Appendix A.1's reserved word. TarwinBoot's byte
  // validator has already rejected a nonzero one; preserve the check here
  // because this parser is the indexed view handed to the deep validator.
  guard word(24) == 0 else { return nil }
  return PhysicalRegion(
    base: word(0), length: word(8),
    kind: UInt32(truncatingIfNeeded: typeAndAttributes),
    attributes: UInt32(truncatingIfNeeded: typeAndAttributes >> 32))
}

/// Read and admit the kernel's boot information block to the depth §§7.5
/// and 7.6 require before the kernel trusts any field of it.
///
/// This composition is deliberately ordered:
///
/// 1. TarwinBoot validates the whole fixed-size block, all reserved bytes,
///    the producer train against the approved 52-train window, the sorted
///    memory map and the basic containment of block, map, boot set, kernel
///    and event log.
/// 2. `validateKernelHandoffStructure` validates the architecture's exact
///    KASLR position set, page granularity and measured load alignment, the
///    exact measured kernel reservation, nonzero entropy, command-option
///    meaning, framebuffer shape and allocator ownership, panic-record
///    ownership, firmware-table ownership
///    and pairwise disjointness of the physical extents the block names.
///
/// `block` and `map` must be stable mappings supplied by an independent
/// authority. Their physical addresses are not derived from the block. No
/// physical address carried inside the handoff is dereferenced.
// Invariant: the caller of this `@unsafe` function vouches that both byte
// mappings are stable for the call and cover the physical addresses passed
// separately as `address` and `mapAddress`.
@unsafe public func readKernelHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  geometry: KernelImagePlacementGeometry,
  currentTrain: TarwinTrainVersion,
  trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> Result<KernelHandoff, KernelHandoffRejection> {
  guard let info = unsafe readHandoff(
    block: unsafe block, at: address,
    map: unsafe map, at: mapAddress,
    currentTrain: currentTrain, trainHistory: unsafe trainHistory)
  else { return .failure(.invalidBootInformation) }
  switch validateKernelHandoffStructure(
    info: info, geometry: geometry,
    blockAddress: address, regionCount: info.mapCount,
    regionAt: { index in unsafe kernelHandoffMapRegion(map, index: index) })
  {
  case .success(let admission):
    return .success(KernelHandoff(boot: info, admission: admission))
  case .failure(let rejection):
    return .failure(rejection)
  }
}
