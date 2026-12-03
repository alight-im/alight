/// IOTLB invalidation granularity for register-based VT-d invalidation.
/// Page-selective is the exact form for one device mapping retirement;
/// domain-selective is exact at domain teardown; global is boot-time or
/// recovery only, never a substitute for a narrower exact form. Register
/// sequencing (IVA before IOTLB), completion polling, timeout handling and
/// queue-vs-register selection are composition work.
public enum X64IotlbGranularity: UInt8, Equatable, Sendable {
  case global = 1
  case domainSelective = 2
  case pageSelective = 3
}

/// One register-based VT-d IOTLB invalidation, fully validated. `iva` is
/// present only for page-selective invalidation and must reach the IVA
/// register before `iotlb` reaches the IOTLB register. Bits: IVA carries
/// ADDR[63:12], address-mask count in [5:0], invalidation-hint 0 in bit 6;
/// IOTLB carries IVT 63, IRG in [61:60], DR 49, DW 48 and DID in [47:32].
public struct X64IotlbWrite: Equatable, Sendable {
  public let iva: UInt64?
  public let iotlb: UInt64
}

/// Construct the exact operand pair. A 4 KiB leaf invalidation is
/// page-selective with mask zero; a mask of n covers 2^n pages and must
/// stay within the unit's maximum guest-address width (never above 39 bits
/// for the legacy profile) and never invent coverage beyond the aperture.
/// Domain IDs must fit the unit's width as validated at unit discovery.
@_semantics("tarwin.context.any")
public func x64IotlbInvalidation(
  granularity: X64IotlbGranularity, domain: UInt16, maxDomain: UInt16,
  iova: UInt64, addressMask: UInt64
) -> X64IotlbWrite? {
  let drain: UInt64 = 3 << 48
  switch granularity {
  case .global:
    guard domain == 0, iova == 0, addressMask == 0 else { return nil }
    return X64IotlbWrite(iva: nil, iotlb: (1 << 63) | (1 << 60) | drain)
  case .domainSelective:
    guard domain != 0, domain <= maxDomain, iova == 0, addressMask == 0 else { return nil }
    let iotlb = (UInt64(1) << 63) | (UInt64(2) << 60) | drain | (UInt64(domain) << 32)
    return X64IotlbWrite(iva: nil, iotlb: iotlb)
  case .pageSelective:
    guard domain != 0, domain <= maxDomain, addressMask <= 8,
      iova != 0, iova & 4095 == 0, iova < (UInt64(1) << 39),
      iova & (((UInt64(1) << addressMask) - 1) << 12) == 0
    else { return nil }
    guard iova + (((UInt64(1) << addressMask) - 1) << 12) < (UInt64(1) << 39) else { return nil }
    let iva = (iova & ~(UInt64(0xfff))) | addressMask
    let iotlb = (UInt64(1) << 63) | (UInt64(3) << 60) | drain | (UInt64(domain) << 32)
    return X64IotlbWrite(iva: iva, iotlb: iotlb)
  }
}
