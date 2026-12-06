public enum FaultBacking: UInt8, Equatable, Sendable {
  case demandZero = 0
  case copyOnWrite = 1
  case file = 2
  case compressed = 3
  case swapped = 4
  case resident = 5
}

public enum FaultAction: UInt8, Equatable, Sendable {
  case exception = 0
  case zeroFill = 1
  case privateCopy = 2
  case filePage = 3
  case decompress = 4
  case swapIn = 5
  case mapResident = 6
}

/// Ordered fault resolution: backing storage state determines the mechanism;
/// an unavailable pinned/restored frame never falls back to another object or
/// to zero-filled data. The architecture fault entry only supplies a resident
/// frame after this decision succeeds.
public func faultAction(_ backing: FaultBacking?, writable: Bool, executable: Bool) -> FaultAction {
  guard let backing else { return .exception }
  switch backing {
  case .demandZero: return .zeroFill
  case .copyOnWrite: return writable ? .privateCopy : .mapResident
  case .file: return .filePage
  case .compressed: return .decompress
  case .swapped: return .swapIn
  case .resident: return .mapResident
  }
}

/// Whether resolving a fault with this backing can consume a free ordinary
/// frame. Demand-zero materialization, decompression and swap-in always do;
/// copy-on-write and file backing do only for the write that privately
/// materializes them. The predicate belongs to the fault policy so processor
/// and device fault service make exactly the same reclamation-wait decision.
public func faultNeedsMemoryFrame(_ backing: FaultBacking?, write: Bool) -> Bool {
  guard let backing else { return false }
  switch backing {
  case .demandZero, .compressed, .swapped: return true
  case .copyOnWrite, .file: return write
  case .resident: return false
  }
}

public enum FaultQoS: UInt8, Equatable, Sendable {
  case userInteractive = 0
  case userInitiated = 1
  case utility = 2
  case background = 3
}

public enum FileAccessPattern: UInt8, Equatable, Sendable {
  case random = 0
  case sequential = 1
  case strided = 2
}

/// Caller-supplied execution context for opportunistic file readahead. The
/// memory manager detects the access pattern from file faults; QoS and the
/// memory reserve floor belong to the faulting execution context and system
/// pressure composition.
public struct FileReadAheadContext: Equatable, Sendable {
  public let qos: FaultQoS
  public let reservePages: UInt64

  public init(qos: FaultQoS, reservePages: UInt64) {
    self.qos = qos
    self.reservePages = reservePages
  }
}

/// Conservative readahead in base pages. Readahead is opportunistic file-cache
/// work, never counted as demand resident memory, and it stops below the
/// caller's reserve floor. Appendix B records the fixed initial table.
public func readAheadPages(
  pattern: FileAccessPattern, qos: FaultQoS, stridePages: UInt64,
  freePages: UInt64, reservePages: UInt64
) -> UInt64 {
  guard freePages > reservePages else { return 0 }
  let available = freePages - reservePages
  let wanted: UInt64
  switch (pattern, qos) {
  case (.random, _):
    wanted = 0
  case (.sequential, .userInteractive):
    wanted = 8
  case (.sequential, .userInitiated):
    wanted = 6
  case (.sequential, .utility):
    wanted = 4
  case (.sequential, .background):
    wanted = 2
  case (.strided, .userInteractive), (.strided, .userInitiated):
    wanted = stridePages == 0 ? 0 : min(4, 32 / stridePages)
  case (.strided, .utility):
    wanted = stridePages == 0 ? 0 : min(2, 16 / stridePages)
  case (.strided, .background):
    wanted = stridePages == 1 ? 1 : 0
  }
  // The variadic stdlib overload materializes even an empty trailing array;
  // kernel code uses only the scalar binary operation.
  return min(min(wanted, available), 32)
}

public enum CompressionPoint: UInt8, Equatable, Sendable {
  case reclaimPath = 0
  case backgroundCompactor = 1
}

/// §13.6 codec selection. Reclaim latency uses LZ4; only the background
/// compactor publishes zstd level-1 frames.
public func compressionCodec(_ point: CompressionPoint) -> CompressedCodec {
  point == .reclaimPath ? .lz4Reclaim : .zstdLevel1Background
}

/// Memory tags are part of the logical compressed frame. A mismatched tag
/// state or tag check failure makes the fault unresolved; it is never ignored
/// or regenerated.
public func taggedFrameFaultValid(
  frameTagged: Bool, objectTagged: Bool, tagCheckPassed: Bool
) -> Bool {
  frameTagged == objectTagged && tagCheckPassed
}

public struct FaultResolution: Equatable, Sendable {
  public let action: FaultAction
  public let largePage: Bool

  public init(action: FaultAction, largePage: Bool) {
    self.action = action
    self.largePage = largePage
  }
}

/// Compose the §13.5 fault policy before the architecture layer installs a
/// translation. Memory-tag validation is part of resolution, and large-page
/// publication is permitted only for a resolvable fault whose surrounding
/// mapping satisfies the transparent-promotion predicate.
public func resolveFault(
  backing: FaultBacking?, writable: Bool, executable: Bool,
  frameTagged: Bool, objectTagged: Bool, tagCheckPassed: Bool,
  architecture: MemoryArchitecture, largePageKind: LargePageKind,
  mappingBase: UInt64, mappingSize: UInt64, largeBase: UInt64,
  populatedBytes: UInt64, uniformPermissions: Bool
) -> FaultResolution {
  let action = faultAction(backing, writable: writable, executable: executable)
  guard action != .exception,
    taggedFrameFaultValid(
      frameTagged: frameTagged, objectTagged: objectTagged, tagCheckPassed: tagCheckPassed)
  else { return FaultResolution(action: .exception, largePage: false) }
  let large = canPromoteLargePage(
    architecture: architecture, kind: largePageKind, mappingBase: mappingBase,
    mappingSize: mappingSize, largeBase: largeBase, populatedBytes: populatedBytes,
    uniformPermissions: uniformPermissions)
  return FaultResolution(action: action, largePage: large)
}

public enum ObjectFaultPermission: UInt8, Equatable, Sendable {
  case exception = 0
  case mapReadOnly = 1
  case mapWritable = 2
  /// Execute publication of a read-execute mapping. The object-level CPU
  /// fault driver historically needed only read/write because the processor
  /// fault entry already decoded execution; SVA answers must carry the exact
  /// device permission explicitly because PRI/ATS requests carry read, write
  /// and execute bits independently.
  case mapExecutable = 3
}

/// Translation the architecture layer may publish after the object-level
/// fault driver runs. Read-only publication is mandatory for shared
/// copy-on-write frames: a writable translation would bypass the private
/// copy. Writable publication is correct only for exclusively owned frames.
/// The cache attribute travels with the successful translation because the
/// object operation that changes it must affect later translation
/// publication; an exception publishes nothing and carries the default.
public struct ObjectFaultResolution: Equatable, Sendable {
  public let permission: ObjectFaultPermission
  public let cachePolicy: MemoryCachePolicy

  public init(permission: ObjectFaultPermission, cachePolicy: MemoryCachePolicy) {
    self.permission = permission
    self.cachePolicy = cachePolicy
  }

  public static let exception = ObjectFaultResolution(
    permission: .exception, cachePolicy: .writeBack)
  public static let mapReadOnly = ObjectFaultResolution(
    permission: .mapReadOnly, cachePolicy: .writeBack)
  public static let mapWritable = ObjectFaultResolution(
    permission: .mapWritable, cachePolicy: .writeBack)
  public static let mapExecutable = ObjectFaultResolution(
    permission: .mapExecutable, cachePolicy: .writeBack)

  public func withCachePolicy(_ policy: MemoryCachePolicy) -> ObjectFaultResolution {
    ObjectFaultResolution(permission: permission, cachePolicy: policy)
  }
}
