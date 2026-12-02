/// A host-physical memory window used by a nested walker or shadow page.
///
/// Addresses are byte addresses. Every primitive is one naturally aligned
/// eight-byte little-endian word, matching the little-endian targets Tarwin
/// runs. Implementations in the kernel back this with pinned frames and use
/// the architecture's atomic bit-set primitive for `atomicOr64`; the default
/// read/write sequence is for hosted conformance memory, where one actor owns
/// the bytes.
public protocol NestedPhysicalMemory {
  func load64(_ hostAddress: UInt64) -> UInt64?
  func store64(_ hostAddress: UInt64, _ value: UInt64) -> Bool
  func atomicOr64(_ hostAddress: UInt64, _ bits: UInt64) -> Bool
  func atomicUpdate64(_ hostAddress: UInt64, setBits: UInt64, clearBits: UInt64) -> Bool
}

extension NestedPhysicalMemory {
  public func atomicOr64(_ hostAddress: UInt64, _ bits: UInt64) -> Bool {
    guard let old = load64(hostAddress) else { return false }
    return store64(hostAddress, old | bits)
  }

  public func atomicUpdate64(_ hostAddress: UInt64, setBits: UInt64, clearBits: UInt64) -> Bool {
    guard let old = load64(hostAddress) else { return false }
    return store64(hostAddress, (old | setBits) & ~clearBits)
  }

  public func writeDifferent64(_ hostAddress: UInt64, _ value: UInt64) -> Bool {
    guard load64(hostAddress) != value else { return true }
    return store64(hostAddress, value)
  }
}

public enum NestedStageTwoOutcome: Equatable, Sendable {
  case translated(hostAddress: UInt64, permissions: NestedPermissions)
  case missing(intermediateAddress: UInt64)
  case permission(intermediateAddress: UInt64, operation: NestedMemoryOperation)

  public var hostAddress: UInt64? {
    guard case .translated(let address, _) = self else { return nil }
    return address
  }
}

/// The L0 guest-physical address space through which every inner-guest
/// intermediate physical access is made. Implementations must not cache a
/// translation across a shootdown they did not perform; this protocol is one
/// lookup at one instant, not a license to keep it.
///
/// As in every supported stage-two format, translation is page granular with
/// a minimum 4-KiB page: bytes in one naturally aligned 4-KiB intermediate
/// region share one host displacement and one permission set. An
/// implementation may use a larger architectural granule or large leaf, but
/// may not split that minimum region.
public protocol NestedStageTwoSpace {
  func translate(
    intermediateAddress: UInt64,
    operation: NestedMemoryOperation
  ) -> NestedStageTwoOutcome
}

func nestedRequiredPermission(_ operation: NestedMemoryOperation) -> NestedPermissions {
  switch operation {
  case .read: .read
  case .write: .write
  case .execute: .execute
  }
}

func nestedStage2Fault(
  _ outcome: NestedStageTwoOutcome,
  address: UInt64,
  operation: NestedMemoryOperation
) -> NestedFault? {
  switch outcome {
  case .missing: .stage2Missing(address)
  case .permission: .stage2Permission(address, operation)
  case .translated: nil
  }
}

func nestedHostWord<M: NestedPhysicalMemory>(
  intermediateAddress: UInt64,
  operation: NestedMemoryOperation,
  stage2: some NestedStageTwoSpace,
  memory: M
) -> Result<(host: UInt64, permissions: NestedPermissions), NestedFault> {
  guard nestedAligned(intermediateAddress, to: 8) else {
    return .failure(.unalignedAddress(intermediateAddress))
  }
  let outcome = stage2.translate(intermediateAddress: intermediateAddress, operation: operation)
  switch outcome {
  case .missing:
    return .failure(.stage2Missing(intermediateAddress))
  case .permission:
    return .failure(.stage2Permission(intermediateAddress, operation))
  case .translated(let host, let permissions):
    guard permissions.contains(nestedRequiredPermission(operation)) else {
      return .failure(.stage2Permission(intermediateAddress, operation))
    }
    return .success((host, permissions))
  }
}

func nestedLoadTableWord<M: NestedPhysicalMemory>(
  intermediateAddress: UInt64,
  stage2: some NestedStageTwoSpace,
  memory: M
) -> Result<(value: UInt64, host: UInt64), NestedFault> {
  switch nestedHostWord(
    intermediateAddress: intermediateAddress, operation: .read, stage2: stage2, memory: memory)
  {
  case .failure(let fault): return .failure(fault)
  case .success(let translated):
    guard let value = memory.load64(translated.host) else {
      return .failure(.memoryMissing(translated.host))
    }
    return .success((value, translated.host))
  }
}

func nestedSetTableBits<M: NestedPhysicalMemory>(
  hostAddress: UInt64,
  intermediateAddress: UInt64,
  bits: UInt64,
  stage2: some NestedStageTwoSpace,
  memory: M
) -> NestedFault? {
  if bits == 0 { return nil }
  switch nestedHostWord(
    intermediateAddress: intermediateAddress, operation: .write, stage2: stage2, memory: memory)
  {
  case .failure(let fault): return fault
  case .success(let translated):
    guard translated.host == hostAddress else { return .stage2Missing(intermediateAddress) }
    return memory.atomicOr64(hostAddress, bits) ? nil : .memoryMissing(hostAddress)
  }
}
