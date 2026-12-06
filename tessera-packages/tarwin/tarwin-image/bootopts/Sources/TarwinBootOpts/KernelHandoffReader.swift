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

/// Why the kernel's complete handoff admission fails. The two-case sum keeps
/// TarwinBoot's byte, train-window and shallow ownership evidence distinct
/// from the kernel image's deeper measured-geometry and policy evidence. A
/// composition that collapses these cases is choosing the terminal bad-boot
/// compatibility path; it must not do so accidentally because the wire reader
/// returned nil.
public enum KernelHandoffAdmissionFailure: Error, Equatable {
  /// The fixed block bytes, producer train window, memory-map wire shape or
  /// shallow object coverage failed TarwinBoot's checked admission. The
  /// associated value is the exact public structural cause.
  case wire(HandoffAdmissionFailure)
  /// The wire handoff decoded, but failed the kernel's exact image-position,
  /// measured-extent, entropy, command-option and deep ownership validation.
  case kernel(KernelHandoffRejection)
}

/// Admit the kernel's boot information block with exact structural failure
/// evidence.
///
/// This composition is deliberately ordered:
///
/// 1. TarwinBoot's checked `admitHandoff` validates the whole fixed-size
///    block, all reserved bytes, the producer train against the approved
///    52-train window, the sorted memory map and containment of the block,
///    map, boot set, first kernel page and event log.
/// 2. `validateKernelHandoffStructure` validates the architecture's exact
///    KASLR position set, page granularity and measured load alignment, the
///    exact measured kernel reservation, nonzero entropy, command-option
///    meaning, framebuffer shape and allocator ownership, panic-record
///    ownership, firmware-table ownership and pairwise disjointness of the
///    physical extents the block names.
///
/// `block` and `map` must be stable mappings supplied by an independent
/// authority. Their physical addresses are not derived from the block. No
/// physical address carried inside the handoff is dereferenced.
// Invariant: the caller of this `@unsafe` function vouches that both byte
// mappings are stable for the call and cover the physical addresses passed
// separately as `address` and `mapAddress`.
@unsafe public func admitKernelHandoff(
  block: UnsafeRawBufferPointer, at address: UInt64,
  map: UnsafeRawBufferPointer, at mapAddress: UInt64,
  geometry: KernelImagePlacementGeometry,
  currentTrain: TarwinTrainVersion,
  trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
) -> Result<KernelHandoff, KernelHandoffAdmissionFailure> {
  let decoded = unsafe admitHandoff(
    block: unsafe block, at: address,
    map: unsafe map, at: mapAddress,
    currentTrain: currentTrain, trainHistory: unsafe trainHistory)
  let info: BootInfo
  switch decoded {
  case .success(let value): info = value
  case .failure(let failure): return .failure(.wire(failure))
  }
  switch validateKernelHandoffStructure(
    info: info, geometry: geometry,
    blockAddress: address, regionCount: info.mapCount,
    regionAt: { index in unsafe kernelHandoffMapRegion(map, index: index) })
  {
  case .success(let admission):
    return .success(KernelHandoff(boot: info, admission: admission))
  case .failure(let rejection):
    return .failure(.kernel(rejection))
  }
}

/// Read and admit the kernel's boot information block to the depth §§7.5
/// and 7.6 require before the kernel trusts any field of it.
///
/// This is the compatibility form for boot compositions that already collapse
/// every wire-level structural refusal into the terminal bad-boot path. New
/// kernel consumers use `admitKernelHandoff` so malformed bytes, train-window
/// refusal, memory-map malformation and missing shallow ownership remain
/// distinguishable public evidence.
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
  switch unsafe admitKernelHandoff(
    block: unsafe block, at: address,
    map: unsafe map, at: mapAddress,
    geometry: geometry,
    currentTrain: currentTrain, trainHistory: unsafe trainHistory)
  {
  case .success(let handoff): return .success(handoff)
  case .failure(.wire): return .failure(.invalidBootInformation)
  case .failure(.kernel(let rejection)): return .failure(rejection)
  }
}
