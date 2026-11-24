import KCore
/// The encoding is fixed for the lifetime of both roots. W1 indirection
/// uses 64-bit descriptors, TCR2_EL2.PIE only and no hardware dirty updates.
public enum ArmPermissionLayout: Sendable {
  case direct, guarded

  // PIIndex uses {UXN, PXN, DBM, AP[1]}. All unspecified entries deny.
  // EL2: 8 = kernel RX; 9 = kernel GCS (ordinary read, no ordinary write);
  // 10 = kernel RO; 12 = kernel RW. EL0: 5 = RX; 13 = RW;
  // 14 = GCS (ordinary read, no ordinary write); 15 = RO.
  public static let pir: UInt64 = 0x000c_089a_0000_0000
  public static let pire0: UInt64 = 0x89c0_0000_00a0_0000

  @_semantics("tarwin.context.any")
  func userLeaf(
    _ pa: UInt64, write: Bool, execute: Bool, format: ArmDescriptorFormat = .bits48
  ) -> UInt64 {
    let leaf = armUserPage(pa, write: write, execute: execute, lpa2: format == .bits52)
    guard leaf != 0 else { return 0 }
    return self == .guarded && !write && !execute ? leaf | (1 << 51) : leaf
  }

  @_semantics("tarwin.context.any")
  func userLeafCached(
    _ pa: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy,
    format: ArmDescriptorFormat = .bits48
  ) -> UInt64 {
    let leaf = armUserPageCached(
      pa, write: write, execute: execute, lpa2: format == .bits52, cachePolicy: cachePolicy)
    guard leaf != 0 else { return 0 }
    return self == .guarded && !write && !execute ? leaf | (1 << 51) : leaf
  }

  @_semantics("tarwin.context.any")
  func controlLeaf(_ pa: UInt64, format: ArmDescriptorFormat = .bits48) -> UInt64 {
    guard self == .guarded, pa > 0, pa < format.physicalLimit, pa & 16383 == 0 else { return 0 }
    return format.addressBits(pa, shareability: 3) | 0xc03 | (1 << 51) | (1 << 53) | (1 << 54)
  }
}
