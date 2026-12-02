import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// Forwards non-mesh queries to real upstream resolvers and returns the
/// raw reply datagram. One shared client socket, replies matched to
/// pending queries by DNS transaction ID.
actor UpstreamForwarder {
  private let upstreams: [Endpoint]
  private var channel: Channel?
  private var pending: [UInt16: CheckedContinuation<Data, any Error>] = [:]
  private var roundRobin = 0
  private static let timeout: TimeInterval = 5

  init(upstreams: [Endpoint]) {
    self.upstreams = upstreams
  }

  /// Sends `query` to the next upstream and awaits its reply.
  /// `group` supplies the event loop the client socket binds on first use.
  func forward(_ query: Data, on group: any EventLoopGroup) async throws -> Data {
    guard let upstream = nextUpstream() else {
      throw MeshScaleError.malformed("no upstream resolvers configured")
    }
    guard query.count >= 2 else { throw MeshScaleError.malformed("dns query too short") }
    if channel == nil {
      try await bind(on: group)
    }
    let queryID = UInt16(query[0]) << 8 | UInt16(query[1])

    return try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Data, any Error>) in
      pending[queryID] = continuation
      Task { await self.send(query, to: upstream, id: queryID) }
    }
  }

  private func send(_ query: Data, to upstream: Endpoint, id: UInt16) async {
    guard let channel else { return }
    do {
      var buffer = channel.allocator.buffer(capacity: query.count)
      buffer.writeBytes(query)
      let remote = try SocketAddress(ipAddress: upstream.host, port: upstream.port)
      try await channel.writeAndFlush(
        AddressedEnvelope(remoteAddress: remote, data: buffer)
      ).get()
      armTimeout(id: id)
    } catch {
      finish(id, result: .failure(error))
    }
  }

  /// Lazily binds the client socket on the forwarding event loop.
  private func bind(on group: any EventLoopGroup) async throws {
    let handler = ReplyHandler { [weak self] data in
      Task { await self?.receive(data) }
    }
    channel = try await DatagramBootstrap(group: group)
      .bind(host: "::", port: 0) { channel in
        channel.pipeline.addHandler(handler).map { channel }
      }
  }

  /// An upstream reply arrived — complete the matching pending query.
  private func receive(_ data: Data) {
    guard data.count >= 2 else { return }
    let queryID = UInt16(data[0]) << 8 | UInt16(data[1])
    finish(queryID, result: .success(data))
  }

  private func armTimeout(id: UInt16) {
    Task {
      do {
        try await Task.sleep(for: .seconds(Self.timeout))
      } catch is CancellationError {
        return
      } catch {
        return
      }
      finish(
        id,
        result: .failure(MeshScaleError.sessionFailed("upstream dns timed out")))
    }
  }

  private func finish(_ id: UInt16, result: Result<Data, any Error>) {
    guard let continuation = pending.removeValue(forKey: id) else { return }
    switch result {
    case .success(let data): continuation.resume(returning: data)
    case .failure(let error): continuation.resume(throwing: error)
    }
  }

  private func nextUpstream() -> Endpoint? {
    guard !upstreams.isEmpty else { return nil }
    let upstream = upstreams[roundRobin % upstreams.count]
    roundRobin += 1
    return upstream
  }

  func close() async throws {
    try await channel?.close()
    channel = nil
    let stranded = pending
    pending = [:]
    for (_, continuation) in stranded {
      continuation.resume(
        throwing: MeshScaleError.sessionFailed("forwarder closed"))
    }
  }
}

/// Delivers upstream replies into the forwarder's isolation.
private final class ReplyHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>
  private let deliver: @Sendable (Data) -> Void

  init(deliver: @escaping @Sendable (Data) -> Void) {
    self.deliver = deliver
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let envelope = unwrapInboundIn(data)
    var buffer = envelope.data
    guard let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
    deliver(Data(bytes))
  }
}
