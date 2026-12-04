/// Operation classes a context can be created for (Tarwin.md section 22).
/// The values are the bits Tarwin's GPU package uses for the same classes.
public enum KMetalOperation {
  public static let render: UInt64 = 1 << 0
  public static let compute: UInt64 = 1 << 1
  public static let videoDecode: UInt64 = 1 << 2
  public static let videoEncode: UInt64 = 1 << 3
  public static let protected: UInt64 = 1 << 4
  public static let lowLatencyPresent: UInt64 = 1 << 5
  public static let performance: UInt64 = 1 << 6
  public static let all: UInt64 = (1 << 7) - 1
}

/// What the driver told the client about its epoch (Tarwin.md sections 22.6 and 22.10).
public enum KMetalEpochIndication: Equatable {
  case reset
  case deviceLost
}

public enum KMetalContextState: Equatable {
  case live
  /// The epoch ended in a reset; the client creates a new context.
  case reset
  /// The epoch ended with the device or its state gone.
  case lost
}

/// The client's view of one context (Tarwin.md section 22): one process, one
/// adapter, one device epoch and the operation classes it was admitted for.
/// The driver's context ticket is the identity; this value carries no
/// authority of its own, since the driver validates every command again.
///
/// An epoch never comes back. After any indication the context refuses new
/// work, and every object created in it resolves to nothing.
public struct KMetalContext: ~Copyable {
  public let process: UInt64
  public let adapter: UInt64
  public let id: UInt64
  public let epoch: UInt64
  public let operations: UInt64
  public private(set) var state = KMetalContextState.live

  public init?(
    process: UInt64, adapter: UInt64, id: UInt64, epoch: UInt64, operations: UInt64
  ) {
    guard process != 0, adapter != 0, id != 0, epoch != 0, operations != 0,
      operations & ~KMetalOperation.all == 0
    else { return nil }
    self.process = process
    self.adapter = adapter
    self.id = id
    self.epoch = epoch
    self.operations = operations
  }

  public var acceptsWork: Bool { state == .live }

  public func permits(_ operations: UInt64) -> Bool {
    operations != 0 && self.operations & operations == operations
  }

  /// Record the driver's indication. A loss is never softened by a later
  /// reset indication for the same epoch.
  public mutating func indicate(_ indication: KMetalEpochIndication) {
    switch indication {
    case .deviceLost: state = .lost
    case .reset: if state == .live { state = .reset }
    }
  }
}
