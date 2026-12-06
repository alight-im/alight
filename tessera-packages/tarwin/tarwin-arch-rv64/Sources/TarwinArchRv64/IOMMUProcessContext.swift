/// PPN-encoded non-leaf device/process-directory entry. Directory entries
/// use the register-style PPN field at bits 53:10, unlike ATP leaf-context
/// pointers whose PPN begins at bit zero.
@_semantics("tarwin.context.any")
public func rvIOMMUDirectoryLink(physicalChild: UInt64, capabilities: RvIOMMUCapabilities) -> UInt64? {
  let physicalLimit = UInt64(1) << capabilities.physicalAddressBits
  guard physicalChild != 0, physicalChild & 4095 == 0,
    physicalChild < UInt64(1) << 56,
    physicalChild <= physicalLimit - 4096
  else { return nil }
  return ((physicalChild >> 12) << 10) | 1
}

/// Decode a directory radix link. Leaf device/process contexts are not held
/// in this eight-byte non-leaf entry, so any R/W/X-like low bits are invalid
/// architectural evidence.
@_semantics("tarwin.context.any")
public func rvIOMMUDirectoryLinkPhysical(_ entry: UInt64) -> UInt64? {
  guard entry & 1 != 0, entry & 0x3ff == 1, entry >> 54 == 0 else { return nil }
  return ((entry >> 10) & ((UInt64(1) << 44) - 1)) << 12
}

/// Indices for one process id through a PD8, PD17 or PD20 radix tree. Index
/// zero is the leaf-level eight-bit index; higher indices are present only
/// for wider modes.
public struct RvIOMMUProcessIDPath: Equatable, Sendable {
  public let mode: RvIOMMUProcessDirectoryMode
  public let indices: InlineArray<3, UInt32>

  @_semantics("tarwin.context.any")
  public init?(processID: UInt32, mode: RvIOMMUProcessDirectoryMode) {
    guard mode != .bare else { return nil }
    var indices = InlineArray<3, UInt32>(repeating: 0)
    indices[0] = processID & 0xff
    switch mode {
    case .pd8:
      guard processID < 1 << 8 else { return nil }
    case .pd17:
      guard processID < 1 << 17 else { return nil }
      indices[1] = (processID >> 8) & 511
    case .pd20:
      guard processID < 1 << 20 else { return nil }
      indices[1] = (processID >> 8) & 511
      indices[2] = processID >> 17
    case .bare:
      return nil
    }
    self.mode = mode
    self.indices = indices
  }

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    left.mode == right.mode && left.indices[0] == right.indices[0]
      && left.indices[1] == right.indices[1] && left.indices[2] == right.indices[2]
  }
}

/// One sixteen-byte process context. ENS/SUM describe supervisor transactions
/// using this process address space; they do not weaken the device isolation
/// embodied by the first-stage page table. PSCID is the software cache scope
/// shared with IOTINVAL.VMA.
public struct RvIOMMUProcessContext: Equatable, Sendable {
  public let translationAttributes: UInt64
  public let firstStage: UInt64

  @_semantics("tarwin.context.any")
  public var words: (UInt64, UInt64) { (translationAttributes, firstStage) }

  @_semantics("tarwin.context.any")
  public init?(
    firstStageMode: RvIOMMUFirstStageMode,
    firstStageRoot: UInt64,
    processSoftContextID: UInt32,
    enableSupervisorAccess: Bool,
    supervisorUserMemoryAccess: Bool = false,
    capabilities: RvIOMMUCapabilities
  ) {
    guard processSoftContextID < 1 << 20,
      supervisorUserMemoryAccess == false || enableSupervisorAccess,
      let firstStage = rvIOMMUFirstStagePointer(
        mode: firstStageMode, physicalRoot: firstStageRoot, capabilities: capabilities)
    else { return nil }
    translationAttributes = 1
      | (enableSupervisorAccess ? UInt64(2) : 0)
      | (supervisorUserMemoryAccess ? UInt64(4) : 0)
      | (firstStageMode == .bare ? 0 : UInt64(processSoftContextID) << 12)
    self.firstStage = firstStage
  }

  /// Validate an in-memory process-context pair for Tarwin's 64-bit profile.
  /// Bits 63:32 of ta and bits 59:44 of fsc are architectural zero; the mode
  /// must also be implemented by the capabilities evidence.
  @_semantics("tarwin.context.any")
  public init?(words: (UInt64, UInt64), capabilities: RvIOMMUCapabilities) {
    let (ta, fsc) = words
    guard ta & 1 != 0, ta >> 32 == 0, ta & ~UInt64(0xfffff007) == 0,
      fsc & (UInt64(0xffff) << 44) == 0,
      let mode = RvIOMMUFirstStageMode(rawValue: fsc >> 60),
      mode.supported(by: capabilities)
    else { return nil }
    if mode == .bare {
      guard fsc == 0, ta & (UInt64(0xfffff) << 12) == 0 else { return nil }
    } else {
      let root = (fsc & ((UInt64(1) << 44) - 1)) << 12
      guard root != 0, root & 4095 == 0,
        root < UInt64(1) << capabilities.physicalAddressBits
      else { return nil }
    }
    translationAttributes = ta
    firstStage = fsc
  }

  @_semantics("tarwin.context.any")
  public var processSoftContextID: UInt32 {
    UInt32((translationAttributes >> 12) & 0xfffff)
  }

  @_semantics("tarwin.context.any")
  public var enableSupervisorAccess: Bool { translationAttributes & 2 != 0 }

  @_semantics("tarwin.context.any")
  public var supervisorUserMemoryAccess: Bool { translationAttributes & 4 != 0 }
}
