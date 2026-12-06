/// Queued-invalidation descriptors for legacy VT-d translation state.
///
/// `VtdInvalidation.swift` owns the register-based IOTLB interface. Modern
/// units commonly make queued invalidation the only interface, and interrupt
/// remapping already uses the same queue for interrupt-entry-cache state.
/// These constructors cover the translation-side descriptors Tarwin's legacy
/// device-isolation profile needs: context-cache invalidation after context
/// entry replacement and IOTLB invalidation after second-level leaf
/// retirement. PASID-cache, extended-IOTLB and device-IOTLB forms belong to
/// scalable mode or ATS admission and are deliberately not invented here.
///
/// Every constructor returns a complete 128-bit descriptor but performs no
/// memory write, tail publication or completion wait. Ring ownership and the
/// wait descriptor that proves completion remain serialized by the queue
/// composition.

/// Context-cache invalidation granularity in a queued VT-d descriptor.
/// Device-selective is exact for one requester replacement, domain-selective
/// for one domain teardown and global only for boot/recovery or a shape the
/// narrower forms cannot express.
public enum X64VtdContextCacheGranularity: UInt64, Equatable, Sendable {
  case global = 1
  case domainSelective = 2
  case deviceSelective = 3
}

/// Compose a legacy queued context-cache invalidation descriptor.
///
/// Low-qword layout: descriptor type 1 in bits [3:0], granularity in
/// bits [5:4], domain in bits [31:16], source identifier in bits [47:32],
/// and function mask in bits [49:48]. The upper qword is zero. The function
/// mask exists only for device-selective invalidation and names how many low
/// function bits are masked. Tarwin requires the masked bits of the source to
/// be zero as well: coverage then has one canonical spelling and cannot hide
/// an unintended requester inside an ambiguous base operand.
@_semantics("tarwin.context.any")
public func x64VtdQueuedContextInvalidation(
  granularity: X64VtdContextCacheGranularity,
  domain: UInt16,
  maxDomain: UInt16,
  source: X64VtdSourceID = X64VtdSourceID(rawValue: 0),
  functionMask: UInt8 = 0
) -> X64VtdQueuedInvalidationDescriptor? {
  var low = UInt64(1)
  low |= granularity.rawValue << 4
  switch granularity {
  case .global:
    guard domain == 0, source.rawValue == 0, functionMask == 0 else { return nil }
  case .domainSelective:
    guard domain != 0, domain <= maxDomain,
      source.rawValue == 0, functionMask == 0
    else { return nil }
    low |= UInt64(domain) << 16
  case .deviceSelective:
    guard domain != 0, domain <= maxDomain, functionMask <= 3,
      source.rawValue & UInt16((UInt16(1) << functionMask) - 1) == 0
    else { return nil }
    low |= UInt64(domain) << 16
    low |= UInt64(source.rawValue) << 32
    low |= UInt64(functionMask) << 48
  }
  return X64VtdQueuedInvalidationDescriptor(low: low, high: 0)
}

/// Compose a queued legacy IOTLB invalidation descriptor with exactly the
/// same domain, aperture and coverage validation as the register-based form.
///
/// Low-qword layout: descriptor type 2 in bits [3:0], granularity in
/// bits [5:4], write-drain in bit 6, read-drain in bit 7 and domain in
/// bits [31:16]. For page-selective invalidation the high qword carries the
/// aligned address in bits [63:12], invalidation hint zero in bit 6 and the
/// address mask in bits [5:0]. Both drain bits are set because retirement of
/// device visibility cannot publish before either direction of in-flight DMA
/// translation use has drained.
@_semantics("tarwin.context.any")
public func x64VtdQueuedIotlbInvalidation(
  granularity: X64IotlbGranularity,
  domain: UInt16,
  maxDomain: UInt16,
  iova: UInt64 = 0,
  addressMask: UInt64 = 0
) -> X64VtdQueuedInvalidationDescriptor? {
  var low = UInt64(2) | UInt64(granularity.rawValue) << 4 | (1 << 6) | (1 << 7)
  switch granularity {
  case .global:
    guard domain == 0, iova == 0, addressMask == 0 else { return nil }
    return X64VtdQueuedInvalidationDescriptor(low: low, high: 0)
  case .domainSelective:
    guard domain != 0, domain <= maxDomain, iova == 0, addressMask == 0 else { return nil }
    low |= UInt64(domain) << 16
    return X64VtdQueuedInvalidationDescriptor(low: low, high: 0)
  case .pageSelective:
    guard domain != 0, domain <= maxDomain, addressMask <= 8,
      iova != 0, iova & 4095 == 0, iova < (UInt64(1) << 39),
      iova & (((UInt64(1) << addressMask) - 1) << 12) == 0
    else { return nil }
    guard iova + (((UInt64(1) << addressMask) - 1) << 12) < (UInt64(1) << 39)
    else { return nil }
    low |= UInt64(domain) << 16
    return X64VtdQueuedInvalidationDescriptor(
      low: low, high: (iova & ~UInt64(0xfff)) | addressMask)
  }
}

