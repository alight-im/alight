public enum FaultBacking: UInt8, Equatable, Sendable {
  case demandZero = 0
  case copyOnWrite = 1
  case file = 2
  case compressed = 3
  case swapped = 4
}

public enum FaultAction: UInt8, Equatable, Sendable {
  case exception = 0
  case zeroFill = 1
  case privateCopy = 2
  case filePage = 3
  case decompress = 4
  case swapIn = 5
}

/// Ordered fault resolution: backing storage state determines the mechanism;
/// an unavailable pinned/restored frame never falls back to another object or
/// to zero-filled data. The architecture fault entry only supplies a resident
/// frame after this decision succeeds.
public func faultAction(_ backing: FaultBacking?, writable: Bool, executable: Bool) -> FaultAction {
  guard let backing else { return .exception }
  switch backing {
  case .demandZero: return .zeroFill
  case .copyOnWrite: return writable ? .privateCopy : .exception
  case .file: return .filePage
  case .compressed: return .decompress
  case .swapped: return .swapIn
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
  return min(wanted, available, 32)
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
