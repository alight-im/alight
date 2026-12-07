/// Session and direct-access-window composition for one virtio-fs device.
///
/// The device/queue code establishes transports, but a correct mount is not
/// three independent objects: the one-way hiprio lane and ordinary request
/// lane must be joined before INIT, MAP_ALIGNMENT may be offered only when a
/// validated machine window exists, the negotiated alignment decides whether
/// the window exists, CPU mappings must be revoked before DESTROY or reset,
/// and the session may be destroyed at most once. This object is that single
/// ownership boundary. BAR placement, interrupt policy, CPU-cache attributes
/// and the machine reset operation itself remain machine-composition inputs.
public final class VirtioFSSession {
  /// The serialized FUSE client used by the volume and DAX window. It is
  /// exposed because DAX setup/remove operations are volume methods that
  /// compose through the same serialized transaction stream.
  public let client: FuseClient
  /// The writable A.5 volume. It becomes terminal when the session ends.
  public let volume: FuseVolume
  /// The negotiated DAX window owner, or nil when no validated window was
  /// supplied or the server did not accept FUSE_MAP_ALIGNMENT. Nil is the
  /// truthful ordinary READ/WRITE fallback, not an error.
  public private(set) var dax: VirtioFSDaxWindow?

  private let ordinary: FuseMessageTransport
  private let hiprio: FuseMessageTransport
  private let notificationQueue: VirtioFSNotificationQueue?
  private var ended = false

  public enum Error: Swift.Error, Equatable {
    /// A DAX window was half-supplied, or the caller asked to offer
    /// FUSE_MAP_ALIGNMENT without supplying both window length and CPU map
    /// operations. Offering the bit without ownership would publish direct
    /// access the machine cannot control.
    case invalidDaxComposition
  }

  /// Construct the mounted session. `ordinary` must be an ordinary request
  /// queue and `hiprio` queue zero; the lane router makes cross-lane fallback
  /// impossible. `notificationQueue`, when supplied for a device that
  /// negotiated VIRTIO_FS_F_NOTIFICATION, becomes session-owned coherence
  /// evidence and is invalidated with the same teardown edge as the lanes.
  /// Supplying `daxLength` and `cpu` offers MAP_ALIGNMENT. If the
  /// server declines it the mount still succeeds with `dax == nil`; if it
  /// accepts with an alignment that cannot describe the window, construction
  /// fails closed because silently exposing a partial interpretation of the
  /// negotiated unit would corrupt mapping ownership.
  public init(
    ordinary: FuseMessageTransport,
    hiprio: FuseMessageTransport,
    daxLength: UInt64? = nil,
    cpu: VirtioFSDaxCpuBoundary? = nil,
    wantedFuseFlags: UInt32 = 0,
    notificationQueue: VirtioFSNotificationQueue? = nil
  ) throws {
    self.ordinary = ordinary
    self.hiprio = hiprio
    self.notificationQueue = notificationQueue
    let router = VirtioFSLaneRouter(ordinary: ordinary, hiprio: hiprio)
    client = FuseClient(transport: router)
    let wantsDax = daxLength != nil || cpu != nil
      || wantedFuseFlags & FuseWire.mapAlignmentFlag != 0
    guard wantsDax == (daxLength != nil && cpu != nil) else {
      throw Error.invalidDaxComposition
    }
    var offered = wantedFuseFlags
    if wantsDax { offered |= FuseWire.mapAlignmentFlag }
    do {
      volume = try FuseVolume(
        client: client, wantedFuseFlags: offered,
        notificationSource: notificationQueue)
    } catch {
      // A failed INIT or malformed session boundary cannot be retried on the
      // same device queues. Retire their ownership explicitly rather than
      // depending on whether class deinitialization runs after a throwing
      // initializer.
      ordinary.invalidate()
      hiprio.invalidate()
      notificationQueue?.invalidate()
      throw error
    }
    if wantsDax, let length = daxLength, let cpu {
      guard let session = client.session else {
        volume.endSessionAfterTransportLoss()
        ordinary.invalidate()
        hiprio.invalidate()
        notificationQueue?.invalidate()
        throw FuseClientError.transport
      }
      if session.flags & FuseWire.mapAlignmentFlag != 0 {
        guard let window = VirtioFSDaxWindow(length: length, session: session, cpu: cpu)
        else {
          volume.endSession()
          ordinary.invalidate()
          hiprio.invalidate()
          notificationQueue?.invalidate()
          throw Error.invalidDaxComposition
        }
        dax = window
      }
    }
  }

  /// End the session in ownership order: CPU translations first, DESTROY
  /// second, transport invalidation last. DESTROY ends server-side mappings,
  /// so REMOVEMAPPING frames are neither needed nor correct on this path.
  /// The operation is idempotent; an unmap failure makes the DAX object
  /// terminal but cannot delay session teardown because the translations are
  /// already untrusted machine state.
  public func end() {
    guard !ended else { return }
    ended = true
    if let dax {
      _ = dax.dropSessionMappings()
      dax.close()
    }
    volume.endSession()
    ordinary.invalidate()
    hiprio.invalidate()
    notificationQueue?.invalidate()
  }

  /// End local state after the machine reset the device. Reset ends every
  /// server-side DAX mapping without REMOVEMAPPING and no further frame may
  /// be published on retired queues, so DESTROY is not transmitted. CPU
  /// revocation still happens exactly and in the same ownership order.
  public func deviceReset() {
    guard !ended else { return }
    ended = true
    if let dax {
      _ = dax.dropSessionMappings()
      dax.close()
    }
    volume.endSessionAfterTransportLoss()
    ordinary.invalidate()
    hiprio.invalidate()
    notificationQueue?.invalidate()
  }

  deinit {
    if !ended { end() }
  }
}
