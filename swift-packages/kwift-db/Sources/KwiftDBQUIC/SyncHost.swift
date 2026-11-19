import Foundation
import KwiftDB
import Logging
import NIOCore
import NIOPosix
import NIOQUIC

/// Serves a `SyncServer` to replicas over QUIC (spec section 8.6, `hostSync`).
///
/// `bind` opens the UDP socket; `run` serves until its task is cancelled.
/// The host accepts QUIC connections that negotiate `kiradb`. On each
/// connection the first bidirectional stream the client opens carries that
/// client's sync session; other streams are stopped unless a transient
/// stream handler is configured. The host
/// feeds the session's frames to the engine and writes back every message the
/// engine queues, including transitions caused by other clients' mutations
/// and by server-owned writes (`SyncServer.outboxSignals`).
///
/// A host consumes its server's `outboxSignals`, so one server has at most
/// one host.
///
/// ```swift
/// let host = try await SyncHost.bind(server: server, port: 4433, certificate: certificate)
/// try await withThrowingDiscardingTaskGroup { group in
///   group.addTask { await host.run() }
///   // ...
/// }
/// ```
@available(anyAppleOS 27, *)
public actor SyncHost {
  /// Handles a transient stream belonging to an authenticated sync caller.
  public typealias TransientStreamHandler =
    @Sendable (Caller, TransientStream) async throws -> Void

  private typealias Multiplexer = QUICHandler<QUICStreamChannels>.ConnectionMultiplexer<SyncStreamChannel>

  /// The UDP port the host is bound to.
  public nonisolated let port: Int

  private let server: SyncServer
  private let channel: any Channel
  private let multiplexer: Multiplexer
  private let transientStreams: TransientStreamHandler?
  private let transientStreamLimit: Int
  private var sessions: [UUID: AsyncStream<SyncHostInput>.Continuation] = [:]
  /// Where the host reports refusals and sessions that end in failure.
  nonisolated let logger: Logger

  private init(
    server: SyncServer, channel: any Channel, multiplexer: Multiplexer, port: Int,
    transientStreams: TransientStreamHandler?, transientStreamLimit: Int, logger: Logger
  ) {
    self.server = server
    self.logger = logger
    self.channel = channel
    self.multiplexer = multiplexer
    self.port = port
    self.transientStreams = transientStreams
    self.transientStreamLimit = transientStreamLimit
  }

  /// Binds the host's UDP socket. Nothing is served until `run`.
  ///
  /// - Parameters:
  ///   - server: The engine holding the database of record.
  ///   - address: The local address to bind; `::` takes every IPv6 and IPv4
  ///     address on dual-stack systems.
  ///   - port: The UDP port; 0 lets the system choose (read it from `port`).
  ///   - certificate: The certificate presented to links.
  ///   - transientStreams: Handles additional streams after authentication;
  ///     nil preserves the original sync-only transport.
  ///   - transientStreamLimit: Maximum active additional streams per connection.
  ///   - logger: Where SwiftNIO QUIC logs, and where the host reports
  ///     refusals and sessions that end in failure.
  /// - Throws: `SyncTransportError.listener` when the socket cannot be bound
  ///   or the certificate cannot be loaded.
  public static func bind(
    server: SyncServer,
    address: String = "::",
    port: Int,
    certificate: SyncHostCertificate,
    transientStreams: TransientStreamHandler? = nil,
    transientStreamLimit: Int = 16,
    logger: Logger = Logger(label: "kwiftdb.sync.host")
  ) async throws -> SyncHost {
    guard transientStreamLimit > 0 else {
      throw SyncTransportError.listener("the transient stream limit must be positive")
    }
    let configuration = certificate.configuration
    do {
      let (channel, multiplexer) = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
        .bind(host: address, port: port) { channel in
          channel.eventLoop.makeCompletedFuture {
            let (handler, multiplexer) = try QUICHandler.makeHandlerAndConnectionMultiplexer(
              channel: channel,
              quicConfiguration: configuration,
              logger: logger,
              inboundStreamChannelInitializer: { SyncStreamChannel.wrapping($0) }
            )
            try channel.pipeline.syncOperations.addHandler(handler)
            return (channel, multiplexer)
          }
        }
      guard let bound = channel.localAddress?.port else {
        do { try await channel.close() } catch {
          logger.warning("closing unbound sync socket failed", metadata: ["error": "\(error)"])
        }
        throw SyncTransportError.listener("the socket has no local port")
      }
      return SyncHost(
        server: server, channel: channel, multiplexer: multiplexer, port: bound,
        transientStreams: transientStreams, transientStreamLimit: transientStreamLimit, logger: logger)
    } catch let error as SyncTransportError {
      throw error
    } catch {
      throw SyncTransportError.listener(String(describing: error))
    }
  }

  /// Serves connections until the calling task is cancelled.
  ///
  /// Cancellation ends every session, each closing its connection with
  /// code 0, and then closes the socket.
  public nonisolated func run() async {
    await withDiscardingTaskGroup { group in
      group.addTask { await self.relayOutboxSignals() }
      group.addTask { await self.accept() }
    }
    do { try await channel.close() } catch {
      logger.warning("closing sync host socket failed", metadata: ["error": "\(error)"])
    }
  }

  func register(_ connection: UUID, _ inputs: AsyncStream<SyncHostInput>.Continuation) {
    sessions[connection] = inputs
  }

  func unregister(_ connection: UUID) {
    sessions.removeValue(forKey: connection)
  }

  /// Turns the engine's outbox signals into `drain` inputs for their sessions.
  private nonisolated func relayOutboxSignals() async {
    for await connection in server.outboxSignals {
      await signal(connection)
    }
  }

  private func signal(_ connection: UUID) {
    sessions[connection]?.yield(.drain)
  }

  private nonisolated func accept() async {
    await withDiscardingTaskGroup { group in
      for await connection in multiplexer.inboundConnections {
        group.addTask { await self.serve(connection) }
      }
    }
  }

  /// Runs a connection's session on its first stream.
  private nonisolated func serve(_ connection: QUICConnection<SyncStreamChannel>) async {
    let peer = SyncHostPeer(limit: transientStreamLimit)
    await withDiscardingTaskGroup { group in
      var adopted = false
      for await stream in connection.inboundStreams {
        if adopted {
          if let handler = transientStreams, let (streamID, caller) = await peer.admit(stream.channel) {
            group.addTask {
              await self.runTransient(stream, peer: peer, streamID: streamID, caller: caller, handler: handler)
            }
          } else {
            stream.channel.stopUnusedStream()
          }
        } else {
          adopted = true
          group.addTask { await self.run(stream, peer: peer) }
        }
      }
      group.cancelAll()
    }
  }

  /// Reads the session stream into a `SyncHostSession` and closes the
  /// connection with the session's outcome.
  private nonisolated func run(_ stream: SyncStreamChannel, peer: SyncHostPeer) async {
    let (queue, inputs) = AsyncStream.makeStream(of: SyncHostInput.self, bufferingPolicy: .unbounded)
    let close: SyncClose
    do {
      close = try await stream.executeThenClose { inbound, outbound in
        await withTaskGroup(of: Void.self, returning: SyncClose.self) { group in
          group.addTask {
            do {
              for try await bytes in inbound { inputs.yield(.bytes(bytes)) }
              inputs.yield(.ended(.clean))
            } catch {
              inputs.yield(.ended(SyncClose(ending: error)))
            }
          }
          var session = SyncHostSession(
            server: server, host: self, peer: peer, channel: stream.channel,
            outbound: outbound, inputs: inputs)
          let close = await session.run(queue)
          group.cancelAll()
          return close
        }
      }
    } catch {
      close = .failure(String(describing: error))
    }
    inputs.finish()
    if close != .clean {
      logger.warning("sync session failed", metadata: ["code": "\(close.code)", "reason": "\(close.reason ?? "")"])
    }
    stream.channel.closeConnection(close)
  }

  private nonisolated func runTransient(
    _ stream: SyncStreamChannel, peer: SyncHostPeer, streamID: UUID,
    caller: Caller, handler: TransientStreamHandler
  ) async {
    do {
      try await stream.executeThenClose { incoming, outgoing in
        try await handler(caller, TransientStream(incoming: incoming, outgoing: outgoing))
      }
    } catch let cancellation as CancellationError {
      logger.debug("transient stream cancelled", metadata: ["error": "\(cancellation)"])
    } catch {
      logger.warning("transient stream failed", metadata: ["error": "\(error)"])
    }
    await peer.remove(streamID)
  }
}
