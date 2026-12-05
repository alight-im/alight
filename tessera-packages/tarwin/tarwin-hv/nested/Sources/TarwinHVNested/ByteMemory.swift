/// Byte-granularity host memory behind a translated guest access. Values are
/// little-endian in the low bytes of the returned or supplied word. A store
/// is atomic for the access width the contract uses: either every byte is
/// written or the answer is false and no byte is written.
public protocol NestedByteMemory {
  func loadBytes(_ hostAddress: UInt64, width: Int) -> UInt64?
  func storeBytes(_ hostAddress: UInt64, width: Int, value: UInt64) -> Bool
}

public enum NestedTranslationMode: Equatable, Sendable {
  /// Guest addresses are already intermediate physical addresses; only the
  /// outer virtual machine's stage-two translation applies.
  case direct
  /// Guest virtual addresses first go through the inner guest's stage-one
  /// tables, whose walkers themselves make their table accesses through
  /// stage two.
  case stage1(NestedStageOneDescription)
}

/// The all-or-nothing page-spanning memory bus TVISA instructions use. An
/// access is at most sixteen bytes and therefore touches at most two pages of
/// the smallest supported translation granule. Both page translations are
/// resolved before any byte is moved. A write that cannot complete writes no
/// byte, including when the access crosses a page boundary.
public struct NestedTranslatedMemoryBus<M: NestedPhysicalMemory & NestedByteMemory, S: NestedStageTwoSpace>: TVISAMemoryBus {
  public let mode: NestedTranslationMode
  public let memory: M
  public let stage2: S
  public let pageBytes: UInt64
  public let privilege: NestedPrivilege

  public init(
    mode: NestedTranslationMode, memory: M, stage2: S,
    pageBytes: UInt64 = 4096, privilege: NestedPrivilege = .user
  ) {
    self.mode = mode
    self.memory = memory
    self.stage2 = stage2
    self.pageBytes = pageBytes
    self.privilege = privilege
  }

  private func fault(
    _ address: UInt64, _ operation: NestedMemoryOperation, _ cause: NestedFault
  ) -> TVISAMemoryFault {
    let permission: Bool
    switch cause {
    case .stage1Permission, .stage2Permission: permission = true
    default: permission = false
    }
    return TVISAMemoryFault(
      address: address, operation: operation, isPermission: permission,
      width: 0, register: 0, value: 0, cause: cause)
  }

  private func directHost(
    _ intermediate: UInt64, _ operation: NestedMemoryOperation
  ) -> Result<(host: UInt64, permissions: NestedPermissions), NestedFault> {
    switch stage2.translate(intermediateAddress: intermediate, operation: operation) {
    case .missing: return .failure(.stage2Missing(intermediate))
    case .permission: return .failure(.stage2Permission(intermediate, operation))
    case .translated(let host, let permissions):
      guard permissions.contains(nestedRequiredPermission(operation)) else {
        return .failure(.stage2Permission(intermediate, operation))
      }
      return .success((host, permissions))
    }
  }

  private func translatedHost(
    _ address: UInt64, _ operation: NestedMemoryOperation
  ) -> Result<UInt64, NestedFault> {
    switch mode {
    case .direct:
      switch directHost(address, operation) {
      case .failure(let fault): return .failure(fault)
      case .success(let translated): return .success(translated.host)
      }
    case .stage1(let description):
      let result = description.translate(
        virtualAddress: address, operation: operation, privilege: privilege,
        stage2: stage2, memory: memory)
      switch result {
      case .fault(let fault): return .failure(fault)
      case .translated(let host, _, let permissions):
        guard permissions.contains(nestedRequiredPermission(operation)) else {
          return .failure(.stage1Permission(address, operation))
        }
        return .success(host)
      }
    }
  }

  /// Resolves the one or two pages an access touches before any byte moves.
  /// The fault address of a boundary-crossing access is the first byte of the
  /// page that failed, matching the architectural stage-two report.
  private func resolve(
    address: UInt64, width: Int, operation: NestedMemoryOperation
  ) -> Result<(UInt64, UInt64?), TVISAMemoryFault> {
    guard width > 0, width <= 8 else {
      return .failure(fault(address, operation, .invalidState))
    }
    guard pageBytes == 4096 || pageBytes == 16384 else {
      return .failure(fault(address, operation, .unsupported))
    }
    let first: UInt64
    switch translatedHost(address, operation) {
    case .failure(let cause): return .failure(fault(address, operation, cause))
    case .success(let host): first = host
    }
    let last = address &+ UInt64(width - 1)
    let pageMask = pageBytes - 1
    if last >= address, last & ~pageMask == address & ~pageMask {
      return .success((first, nil))
    }
    let boundary = (address & ~pageMask) &+ pageBytes
    guard last >= address, boundary != 0 else {
      return .failure(fault(boundary, operation, .memoryMissing(boundary)))
    }
    switch translatedHost(boundary, operation) {
    case .failure(let cause): return .failure(fault(boundary, operation, cause))
    case .success(let second): return .success((first, second))
    }
  }

  public func load(
    address: UInt64, width: Int, operation: NestedMemoryOperation
  ) -> Result<UInt64, TVISAMemoryFault> {
    switch resolve(address: address, width: width, operation: operation) {
    case .failure(let fault): return .failure(fault)
    case .success(let pages):
      let pageMask = pageBytes - 1
      let within = Int(address & pageMask)
      let head = min(width, Int(pageBytes) - within)
      guard head >= 0, let low = memory.loadBytes(pages.0, width: head) else {
        return .failure(fault(address, operation, .memoryMissing(pages.0)))
      }
      guard head < width, let second = pages.1 else { return .success(low) }
      guard let high = memory.loadBytes(second, width: width - head) else {
        return .failure(fault((address & ~pageMask) &+ pageBytes, operation, .memoryMissing(second)))
      }
      return .success(low | high << UInt64(head * 8))
    }
  }

  public func store(address: UInt64, width: Int, value: UInt64) -> TVISAMemoryFault? {
    switch resolve(address: address, width: width, operation: .write) {
    case .failure(let fault): return fault
    case .success(let pages):
      let pageMask = pageBytes - 1
      let within = Int(address & pageMask)
      let head = min(width, Int(pageBytes) - within)
      // Translation resolution proves permission, not backing-store presence.
      // Probe every destination before the first write and keep the original
      // bytes: a backing failure in the second half rolls the first half back,
      // so even a page-spanning access never becomes a half-written store.
      guard let originalLow = memory.loadBytes(pages.0, width: head) else {
        return fault(address, .write, .memoryMissing(pages.0))
      }
      if head < width, let second = pages.1,
        memory.loadBytes(second, width: width - head) == nil
      {
        return fault(
          (address & ~pageMask) &+ pageBytes, .write, .memoryMissing(second))
      }
      guard memory.storeBytes(pages.0, width: head, value: value) else {
        return fault(address, .write, .memoryMissing(pages.0))
      }
      guard head < width, let second = pages.1 else { return nil }
      let rest = value >> UInt64(head * 8)
      guard memory.storeBytes(second, width: width - head, value: rest) else {
        // This restore cannot fail in memory that honors the serialized lane:
        // the same bytes just accepted a write through the same backing. Its
        // result is deliberately not a second fault the caller could act on.
        _ = memory.storeBytes(pages.0, width: head, value: originalLow)
        return fault(
          (address & ~pageMask) &+ pageBytes, .write, .memoryMissing(second))
      }
      return nil
    }
  }
}
