import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS

extension HostFolderVolume: FsRequestHandler {}

extension HostFolderVolume: FsWatchOverflowSource {
  public var canWatchOverflow: Bool { canWatch }
  public func takeWatchOverflow() -> Bool { takeWatchEvents() }
}

/// The A.5 ring loop for a granted host folder. The generic watchable
/// writable-server loop owns request ordering, retained replies and the one
/// parked long-poll watch; this type preserves the host-folder composition's
/// public construction and volume access without a second ring
/// implementation.
public struct HostFolderServer: ~Copyable {
  private var server: FsWatchableRequestServer<HostFolderVolume>

  public var volume: HostFolderVolume { server.handler }

  public init?(
    volume: HostFolderVolume, epoch: UInt64, requests: consuming RingEndpoint,
    replies: consuming RingEndpoint
  ) {
    guard let server = FsWatchableRequestServer(
      handler: volume, watch: volume, epoch: epoch,
      requests: requests, replies: replies)
    else { return nil }
    self.server = server
  }

  public mutating func step<S: ReadOnlyShares & ~Copyable>(
    shares: inout S, signalSpace: () -> Void, signalReply: () -> Void
  ) -> ReadOnlyStep {
    server.step(shares: &shares, signalSpace: signalSpace, signalReply: signalReply)
  }
}
