/// One access to a doorbell page as the hosting machine delivers it to the
/// device model: the page is never backed by memory, so every access arrives
/// here.
public enum TvGpuDoorbellAccess: Equatable, Sendable {
  case load
  case store
  case fetch
}

/// What the device model does with one access.
public enum TvGpuDoorbellOutcome: Equatable, Sendable {
  /// The access was the queue's notification store. It completes normally.
  case edge
  /// Fail the access to the accessing processor as a fault. No data is
  /// returned and no device state changed.
  case fault
  /// A store outside the queue's notification bytes. Fail the access as a
  /// fault and quarantine the lane: the client wrote where it holds no grant.
  case violation
}

/// The device-model side of one queue pair's doorbell page (MosaicDisplay
/// transport profile 1, "Doorbell page").
///
/// The page carries no data in either direction. The only accepted access is
/// one naturally aligned 32-bit store at offset zero; its value is not looked
/// at, so the page cannot become a channel beside the rings. Loads and
/// fetches always fault, which is what makes the guest's mapping of the page
/// write-only whatever its own translation allows. Edges coalesce: the ring
/// positions say how much work there is, an edge only says to look.
///
/// One serialized owner (the device service handling the machine's access
/// exits for this page) calls every method. Nothing here allocates.
public struct TvGpuDoorbellPage: ~Copyable {
  public static let edgeOffset: UInt64 = 0
  public static let edgeBytes = 4

  /// The queue pair this page notifies.
  public let negotiation: TvGpuQueueNegotiation
  public let pageBytes: UInt64
  private var pending = false
  private var open = true

  /// `pageBytes` is the guest's page size for the mapping. A negotiation
  /// without the trapped-doorbell contract has no doorbell page.
  public init?(negotiation: TvGpuQueueNegotiation, pageBytes: UInt64) {
    guard negotiation.features & TvGpuParavirtualFeature.trappedDoorbell != 0,
      pageBytes >= 4096, pageBytes & (pageBytes - 1) == 0
    else { return nil }
    self.negotiation = negotiation
    self.pageBytes = pageBytes
  }

  /// Whether the page still accepts notification stores.
  public var isOpen: Bool { open }

  /// Handle one access exit. `offset` is the byte offset in the page and
  /// `bytes` the access width.
  public mutating func access(
    _ kind: TvGpuDoorbellAccess, offset: UInt64, bytes: Int
  ) -> TvGpuDoorbellOutcome {
    guard open, kind == .store else { return .fault }
    guard offset == Self.edgeOffset, bytes == Self.edgeBytes else {
      open = false
      pending = false
      return .violation
    }
    pending = true
    return .edge
  }

  /// Consume the coalesced edge. The device pump polls the command ring
  /// after a true result; a false result means no store arrived since the
  /// last call.
  public mutating func takeEdge() -> Bool {
    let was = pending
    pending = false
    return was
  }

  /// The first teardown step (`TvGpuQueueTeardown`), and the device half of
  /// revoking the grant with the driver's slot: from here every access
  /// faults and no edge is delivered, including one that arrived and was not
  /// yet consumed. Returns true once stopped; repeating it is harmless.
  public mutating func stop() -> Bool {
    open = false
    pending = false
    return true
  }
}
