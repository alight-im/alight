/// A guest-hypervisor register page in outer-guest physical memory.
///
/// This is the common contract of AH-056: slot `n` is the eight little-endian
/// bytes at `base + 8 * n`; reads and writes are ordinary memory accesses
/// translated through the outer guest's stage-two tables. An unmapped or
/// wrongly permuted page is the stage-two fault of that memory access, never
/// a virtualization-instruction error. The type deliberately assigns no
/// meaning to slots; architecture adapters own their layouts.
public struct NestedRegisterPage: Equatable, Sendable {
  public let baseIntermediateAddress: UInt64
  public let slotCount: UInt64

  public init?(baseIntermediateAddress: UInt64, pageBytes: UInt64) {
    guard pageBytes == 4096 || pageBytes == 16384,
      nestedAligned(baseIntermediateAddress, to: pageBytes)
    else { return nil }
    self.baseIntermediateAddress = baseIntermediateAddress
    slotCount = pageBytes / 8
  }

  public func contains(architecturalRegister offset: UInt64) -> Bool {
    offset < slotCount
  }

  /// Translate the first stage-two page backing this register page. The 51
  /// architecturally used control slots occupy only its first 408 bytes, while
  /// every supported stage-two format has a minimum 4-KiB page. Their host
  /// displacement is therefore exact: translating each control slot
  /// independently repeats the same page walk without admitting another shape.
  /// Slots outside the architecturally used control area are not covered by
  /// this helper and still translate independently below.
  func translatedPage<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    operation: NestedMemoryOperation, stage2: S, memory: M
  ) -> Result<UInt64, NestedFault> {
    switch nestedHostWord(
      intermediateAddress: baseIntermediateAddress, operation: operation,
      stage2: stage2, memory: memory)
    {
    case .failure(let fault): return .failure(fault)
    case .success(let translated): return .success(translated.host)
    }
  }

  private func translated<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    slot: UInt64, operation: NestedMemoryOperation, stage2: S, memory: M
  ) -> Result<UInt64, NestedFault> {
    guard slot < slotCount else { return .failure(.limit) }
    let ipa = baseIntermediateAddress + slot * 8
    switch nestedHostWord(
      intermediateAddress: ipa, operation: operation, stage2: stage2, memory: memory)
    {
    case .failure(let fault): return .failure(fault)
    case .success(let translated): return .success(translated.host)
    }
  }

  public func load<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    slot: UInt64, stage2: S, memory: M
  ) -> Result<UInt64, NestedFault> {
    switch translated(slot: slot, operation: .read, stage2: stage2, memory: memory) {
    case .failure(let fault): return .failure(fault)
    case .success(let host):
      guard let value = memory.load64(host) else { return .failure(.memoryMissing(host)) }
      return .success(value)
    }
  }

  public func store<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    slot: UInt64, value: UInt64, stage2: S, memory: M
  ) -> NestedFault? {
    switch translated(slot: slot, operation: .write, stage2: stage2, memory: memory) {
    case .failure(let fault): return fault
    case .success(let host):
      return memory.store64(host, value) ? nil : .memoryMissing(host)
    }
  }

  public func exchange<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    slot: UInt64, value: UInt64, stage2: S, memory: M
  ) -> Result<UInt64, NestedFault> {
    switch load(slot: slot, stage2: stage2, memory: memory) {
    case .failure(let fault): return .failure(fault)
    case .success(let old):
      if let fault = store(slot: slot, value: value, stage2: stage2, memory: memory) {
        return .failure(fault)
      }
      return .success(old)
    }
  }
}

/// Which side consumes a nested virtualization event. L0 is the VMM that owns
/// the outer virtual machine; L1 is the guest hypervisor whose register page
/// describes the inner virtual CPU.
public enum NestedExitConsumer: UInt8, Sendable {
  case outerVMM
  case guestHypervisor
}

public struct NestedExitReflection: Equatable, Sendable {
  public let consumer: NestedExitConsumer
  public let cause: UInt64
  public let qualification: UInt64
  public let address: UInt64
  public let instructionRegister: UInt64
  public let skipNestedEntry: Bool

  public init(
    consumer: NestedExitConsumer, cause: UInt64, qualification: UInt64,
    address: UInt64, instructionRegister: UInt64, skipNestedEntry: Bool
  ) {
    self.consumer = consumer
    self.cause = cause
    self.qualification = qualification
    self.address = address
    self.instructionRegister = instructionRegister
    self.skipNestedEntry = skipNestedEntry
  }
}

/// Decides whether an inner-guest exit is intercepted by the outer VMM or
/// reflected to the guest hypervisor. Bits in the intercept masks are exact
/// inputs from the two control structures; this function only defines the
/// precedence the three architectures share: an outer intercept wins, and an
/// exit reflected to L1 completes the nested-entry instruction.
public func nestedExitReflection(
  cause: UInt64,
  qualification: UInt64,
  address: UInt64,
  instructionRegister: UInt64,
  outerInterceptMask: UInt64,
  guestHypervisorInterceptMask: UInt64
) -> NestedExitReflection {
  let bit = cause < 64 ? UInt64(1) << cause : 0
  if bit != 0, outerInterceptMask & bit != 0 {
    return NestedExitReflection(
      consumer: .outerVMM, cause: cause, qualification: qualification,
      address: address, instructionRegister: instructionRegister, skipNestedEntry: false)
  }
  let reflected = bit != 0 && guestHypervisorInterceptMask & bit != 0
  return NestedExitReflection(
    consumer: reflected ? .guestHypervisor : .outerVMM,
    cause: cause, qualification: qualification, address: address,
    instructionRegister: instructionRegister, skipNestedEntry: reflected)
}
