import KwiftDB
import Logging
import NIOCore
import NIOPosix
import NIOQUIC
import NIOQUICHelpers

/// One dialed QUIC connection of a `SyncLink` and its session stream.
///
/// Each session binds its own UDP socket, so closing the session releases
/// everything it holds. Writes go through an ordered queue that a single task
/// drains into the stream, so frames leave in the order the link produced
/// them even though the link's actor may interleave its calls.
@available(anyAppleOS 27, *)
final class SyncLinkSession: Sendable {
  private typealias Multiplexer = QUICHandler<QUICStreamChannels>.ConnectionMultiplexer<Never>

  /// How long a closing session waits for CONNECTION_CLOSE to go out before
  /// it closes the socket anyway, and how long a session whose connection
  /// closed waits for its stream to report why before closing the stream.
  private static let closeGrace: Duration = .seconds(2)

  private let datagram: any Channel
  private let connection: QUICConnection<Never>
  private let stream: SyncStreamChannel
  private let logger: Logger
  private let outgoing: AsyncStream<ByteBuffer>
  private let outgoingSink: AsyncStream<ByteBuffer>.Continuation

  private init(datagram: any Channel, connection: QUICConnection<Never>, stream: SyncStreamChannel, logger: Logger) {
    self.datagram = datagram
    self.connection = connection
    self.stream = stream
    self.logger = logger
    (outgoing, outgoingSink) = AsyncStream.makeStream(of: ByteBuffer.self, bufferingPolicy: .unbounded)
  }

  /// Resolves `host`, completes the QUIC handshake and opens the session's
  /// bidirectional stream.
  ///
  /// - Throws: `SyncTransportError.connection` when any step fails.
  static func open(host: String, port: Int, trust: SyncTrust, logger: Logger) async throws -> SyncLinkSession {
    let remote = try await resolve(host, port: port)
    let configuration = trust.configuration
    let local = remote.protocol == .inet ? "0.0.0.0" : "::"

    let bound: (any Channel, Multiplexer)
    do {
      bound = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .bind(host: local, port: 0) { channel in
          channel.eventLoop.makeCompletedFuture {
            let (handler, multiplexer) = try QUICHandler.makeHandlerAndConnectionMultiplexer(
              channel: channel,
              quicConfiguration: configuration,
              logger: logger,
              inboundStreamChannelInitializer: { channel -> EventLoopFuture<Never> in
                channel.eventLoop.makeFailedFuture(SyncTransportError.unexpectedStream)
              }
            )
            try channel.pipeline.syncOperations.addHandler(handler)
            return (channel, multiplexer)
          }
        }
    } catch {
      throw SyncTransportError.connection(String(describing: error))
    }

    let (datagram, multiplexer) = bound
    do {
      let connection = try await multiplexer.createNewConnection(
        serverName: host,
        remoteAddress: remote,
        inboundStreamInitializer: { channel -> EventLoopFuture<Never> in
          // Sync streams are opened by the client only (spec section 8.6).
          channel.eventLoop.makeFailedFuture(SyncTransportError.unexpectedStream)
        }
      )
      let stream = try await connection.createBidirectionalStream { parameters in
        SyncStreamChannel.wrapping(parameters.channel)
      }
      return SyncLinkSession(datagram: datagram, connection: connection, stream: stream, logger: logger)
    } catch {
      do { try await datagram.close() } catch let closeError {
        logger.warning("closing failed sync socket failed", metadata: ["error": "\(closeError)"])
      }
      throw SyncTransportError.connection(String(describing: error))
    }
  }

  /// Resolves `host` with the system resolver, which blocks, so it runs on
  /// the global executor rather than the caller's.
  @concurrent
  private static func resolve(_ host: String, port: Int) async throws -> SocketAddress {
    do { return try SocketAddress.makeAddressResolvingHost(host, port: port) } catch {
      throw SyncTransportError.connection("cannot resolve \(host): \(error)")
    }
  }

  /// Queues bytes for the stream, after everything queued before them.
  func write(_ bytes: ByteBuffer) {
    outgoingSink.yield(bytes)
  }

  func withTransientStream<Result: Sendable>(
    _ operation: @escaping @Sendable (TransientStream) async throws -> Result
  ) async throws -> Result {
    let stream = try await connection.createBidirectionalStream { parameters in
      SyncStreamChannel.wrapping(parameters.channel)
    }
    return try await stream.executeThenClose { incoming, outgoing in
      try await operation(TransientStream(incoming: incoming, outgoing: outgoing))
    }
  }

  /// Runs the stream until the session ends, passing each chunk read to
  /// `receive`.
  ///
  /// `receive` returns false to stop reading. The session also ends when a
  /// write fails, and when the QUIC connection or the socket under it closes
  /// even though the stream did not end: an idle timeout, a stateless reset
  /// or a dead socket close the connection, and the link has to disconnect
  /// then (spec section 8.6) rather than wait on a stream nothing will ever
  /// end. Returns how the session ended: clean when the host finished the
  /// stream or closed with code 0, a failure otherwise.
  func read(_ receive: @escaping @Sendable (ByteBuffer) async -> Bool) async -> SyncClose {
    let transport = Self.closings(of: [datagram] + (stream.channel.parent.map { [$0] } ?? []))
    return await withTaskGroup(of: Ending.self) { group in
      group.addTask { .stream(await self.exchange(receive)) }
      group.addTask {
        for await _ in transport { return .transportClosed }
        return .watchEnded
      }
      var forced = false
      for await ending in group {
        switch ending {
        case .stream(let close):
          group.cancelAll()
          // A stream that ended only because it was closed under it says
          // nothing about why; the connection is what went away.
          return forced && close == .clean ? .failure(Self.connectionLost) : close
        case .transportClosed:
          // The stream normally reports the end itself, with the peer's
          // code. If it has not after a moment, it never will.
          group.addTask {
            do { try await Task.sleep(for: Self.closeGrace) } catch { return .watchEnded }
            return .stalled
          }
        case .stalled:
          logger.notice("sync connection closed under its stream; ending the session")
          forced = true
          stream.channel.close(promise: nil)
        case .watchEnded:
          continue
        }
      }
      return .failure(Self.connectionLost)
    }
  }

  /// What a session task of ``read(_:)`` reports.
  private enum Ending: Sendable {
    /// The stream ended, and how.
    case stream(SyncClose)
    /// The connection or the socket closed.
    case transportClosed
    /// The stream had not ended a moment after the connection closed.
    case stalled
    /// A watch ended without news.
    case watchEnded
  }

  /// The failure a session reports when its connection went away without
  /// the stream saying how.
  static let connectionLost = "the sync connection closed"

  /// Writes queued frames and passes what arrives to `receive` until the
  /// stream ends, `receive` returns false or a write fails.
  private func exchange(_ receive: @escaping @Sendable (ByteBuffer) async -> Bool) async -> SyncClose {
    let outgoing = outgoing
    do {
      return try await stream.executeThenClose { inbound, outbound in
        try await withThrowingTaskGroup(of: SyncClose?.self, returning: SyncClose.self) { group in
          // A failed write ends the session: its error comes out of `next()`.
          group.addTask {
            for await bytes in outgoing { try await outbound.write(bytes) }
            return nil
          }
          group.addTask {
            for try await bytes in inbound {
              guard await receive(bytes) else { return .clean }
            }
            return .clean
          }
          defer { group.cancelAll() }
          while let ended = try await group.next() {
            if let ended { return ended }
          }
          return .clean
        }
      }
    } catch {
      return SyncClose(ending: error)
    }
  }

  /// One element when the first of `channels` closes, then the end; ending
  /// early when the reading task is cancelled.
  private static func closings(of channels: [any Channel]) -> AsyncStream<Void> {
    let (closed, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    for channel in channels {
      channel.closeFuture.whenComplete { _ in
        signal.yield()
        signal.finish()
      }
    }
    return closed
  }

  /// Closes the QUIC connection with `close`, then the socket.
  ///
  /// The socket closes once the connection has gone, or after a short grace
  /// period, so CONNECTION_CLOSE reaches the host rather than leaving it to
  /// time the connection out.
  func close(_ close: SyncClose) async {
    outgoingSink.finish()
    if let connection = stream.channel.parent {
      stream.channel.closeConnection(close)
      // Both waits stop when cancelled; a future's `get()` would not, and a
      // connection whose close never completes would hold the session forever.
      let gone = Self.closings(of: [connection])
      await withTaskGroup(of: Void.self) { group in
        group.addTask { for await _ in gone { return } }
        group.addTask {
          do { try await Task.sleep(for: Self.closeGrace) } catch let cancellation as CancellationError {
            self.logger.debug("sync close grace cancelled", metadata: ["error": "\(cancellation)"])
          } catch {
            self.logger.warning("sync close grace failed", metadata: ["error": "\(error)"])
          }
        }
        await group.next()
        group.cancelAll()
      }
    }
    do { try await datagram.close() } catch ChannelError.alreadyClosed {
      logger.debug("sync link socket was already closed")
    } catch {
      logger.warning("closing sync link socket failed", metadata: ["error": "\(error)"])
    }
  }
}
