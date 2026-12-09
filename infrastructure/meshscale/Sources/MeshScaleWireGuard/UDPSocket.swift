import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Bionic)
  import Bionic
#endif

/// The engine's UDP socket: binds the WireGuard listen port, forwards
/// inbound datagrams to the engine, and sends outbound ones — it is the
/// default ``WireGuardTransport`` every direct session uses.
///
/// `@unchecked Sendable` because it wraps a NIO `Channel`, which is
/// thread-safe by design; the class has no mutable state of its own after
/// `bind` returns.
public final class UDPSocket: WireGuardTransport, @unchecked Sendable {
  private let channel: Channel

  /// The port the socket actually bound — `0` asks the kernel for one and
  /// the reflexive endpoint the signal channel learns takes this value.
  public var localPort: Int {
    channel.localAddress?.port ?? 0
  }

  private init(channel: Channel) {
    self.channel = channel
  }

  /// Binds the socket. `deliver` runs on the channel's event loop for each
  /// inbound datagram — the engine installs a hop into its own isolation.
  public static func bind(
    on group: any EventLoopGroup, host: String, port: Int,
    deliver: @escaping @Sendable (Data, Endpoint) -> Void
  ) async throws -> UDPSocket {
    let handler = DatagramHandler(deliver: deliver)
    let channel = try await DatagramBootstrap(group: group)
      .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
      .bind(host: host, port: port) { channel in
        channel.pipeline.addHandler(handler).map { channel }
      }
    return UDPSocket(channel: channel)
  }

  /// Sends a datagram to an endpoint. `host` must be an IP literal —
  /// endpoints come from the network map and signal channel as literals.
  public func send(_ datagram: Data, to endpoint: Endpoint) async throws {
    let remote: SocketAddress
    do {
      remote = try SocketAddress(ipAddress: endpoint.host, port: endpoint.port)
    } catch {
      throw MeshScaleError.malformed("endpoint host is not an IP literal: \(endpoint.host)")
    }
    var buffer = channel.allocator.buffer(capacity: datagram.count)
    buffer.writeBytes(datagram)
    try await channel.writeAndFlush(
      AddressedEnvelope(remoteAddress: remote, data: buffer)
    ).get()
  }

  /// Closes the socket; the engine calls this from `close()`.
  public func close() async throws {
    try await channel.close()
  }
}

/// Channel handler translating datagram envelopes into `Data` + endpoint
/// for the engine.
private final class DatagramHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>

  private let deliver: @Sendable (Data, Endpoint) -> Void

  init(deliver: @escaping @Sendable (Data, Endpoint) -> Void) {
    self.deliver = deliver
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let envelope = unwrapInboundIn(data)
    guard let host = envelope.remoteAddress.ipAddress,
      let port = envelope.remoteAddress.port
    else { return }
    var buffer = envelope.data
    let bytes = buffer.readBytes(length: buffer.readableBytes) ?? []
    deliver(Data(bytes), Endpoint(host: host, port: port))
  }

  /// Per-datagram failures (an ICMP unreachable from a peer that went
  /// away, a send to a dead endpoint) arrive here; they say nothing about
  /// the socket itself, which every peer of this engine shares, so it
  /// stays open.
  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    #if !os(Windows)
      if let ioError = error as? IOError,
        [ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, EMSGSIZE, ENOBUFS].contains(ioError.errnoCode)
      {
        #log(.notice, "datagram error; the listener stays open", in: "meshscale.wg") {
          "error" => "\(error)"
        }
        return
      }
    #endif
    #log(.notice, "fatal datagram channel error; closing listener", in: "meshscale.wg") {
      "error" => "\(error)"
    }
    context.close(promise: nil)
  }
}
