import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS

/// The A.5 ring server for one virtio-fs volume.
///
/// This is the production composition point between the strict FUSE client
/// and the kernel filesystem wire. Ordinary requests use the generic
/// writable-volume handler, while the one volume-wide long-poll watch is
/// driven by server-originated notification-queue evidence. Without a
/// negotiated notification queue the watch operation answers unsupported;
/// the server never polls a host path or invents a change signal.
public struct FuseFileServer: ~Copyable {
  private var server: FsWatchableRequestServer<WritableRequestHandler<FuseVolume>>

  /// The volume whose requests this server executes. It remains the sole
  /// owner of FUSE session state; exposing it lets composition perform exact
  /// DAX mapping setup and controlled session teardown without a second
  /// client path around the ring.
  public var volume: FuseVolume { server.handler.volume }

  public init?(
    volume: FuseVolume, epoch: UInt64, requests: consuming RingEndpoint,
    replies: consuming RingEndpoint
  ) {
    let handler = WritableRequestHandler(volume)
    guard let server = FsWatchableRequestServer(
      handler: handler, watch: volume, epoch: epoch,
      requests: requests, replies: replies)
    else { return nil }
    self.server = server
  }

  /// Drive one ring or notification servicing edge. Completion ordering and
  /// reply retention are the shared `FsWatchableRequestServer` contract.
  public mutating func step<S: ReadOnlyShares & ~Copyable>(
    shares: inout S, signalSpace: () -> Void, signalReply: () -> Void
  ) -> ReadOnlyStep {
    server.step(shares: &shares, signalSpace: signalSpace, signalReply: signalReply)
  }
}
