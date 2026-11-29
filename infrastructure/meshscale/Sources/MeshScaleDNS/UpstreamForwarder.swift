import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix

/// Forwards non-mesh queries to real upstream resolvers and returns the
/// raw reply datagram. One shared client socket, replies matched to
/// pending queries by DNS transaction ID.
///
/// Every query races all upstreams at once and the first reply wins: a
/// dead upstream then costs nothing, where round-robin made every other
/// query wait out the timeout — the fleet's subnets are IPv6-native, so
/// any legacy IPv4 resolver in the list is dead weight that poisoned half
/// the queries. The client's transaction ID is rewritten to a
/// forwarder-unique one going out and restored in the reply, so concurrent
/// queries from different clients can never collide on the ID they happen
/// to share.
actor UpstreamForwarder {
  private let upstreams: [Endpoint]
  private var channel: Channel?
  private var pending: [UInt16: (originalID: UInt16, continuation: CheckedContinuation<Data, any Error>)] = [:]
  private var lastID: UInt16 = .random(in: 0...UInt16.max)
  private static let timeout: TimeInterval = 5

  init(upstreams: [Endpoint]) {
    self.upstreams = upstreams
  }

  /// Sends `query` to every upstream and awaits the first reply.
  /// `group` supplies the event loop the client socket binds on first use.
  func forward(_ query: Data, on group: any EventLoopGroup) async throws -> Data {
    guard !upstreams.isEmpty else {
      throw MeshScaleError.malformed("no upstream resolvers configured")
    }
    guard query.count >= 2 else { throw MeshScaleError.malformed("dns query too short") }
    if channel == nil {
      try await bind(on: group)
    }
    let originalID = UInt16(query[0]) << 8 | UInt16(query[1])
    let forwardID = allocateID()
    var outbound = query
    outbound[0] = UInt8(forwardID >> 8)
    outbound[1] = UInt8(forwardID & 0xff)

    return try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Data, any Error>) in
      pending[forwardID] = (originalID, continuation)
      Task { await self.sendToAll(outbound, id: forwardID) }
    }
  }

  /// An ID no pending query uses. IDs wrap; collisions skip forward.
  private func allocateID() -> UInt16 {
    var id = lastID &+ 1
    while pending[id] != nil { id &+= 1 }
    lastID = id
    return id
  }

  private func sendToAll(_ query: Data, id: UInt16) async {
    guard let channel else { return }
    for upstream in upstreams {
      do {
        var buffer = channel.allocator.buffer(capacity: query.count)
        buffer.writeBytes(query)
        let remote = try SocketAddress(ipAddress: upstream.host, port: upstream.port)
        try await channel.writeAndFlush(
          AddressedEnvelope(remoteAddress: remote, data: buffer)
        ).get()
      } catch {
        // One upstream refusing the write must not fail the race: the
        // others may still answer, and the timeout covers the all-dead case.
        continue
      }
    }
    armTimeout(id: id)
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
    let forwardID = UInt16(data[0]) << 8 | UInt16(data[1])
    finish(forwardID, result: .success(data))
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
    guard let entry = pending.removeValue(forKey: id) else { return }
    switch result {
    case .success(var data):
      // The client expects its own transaction ID back, whatever the
      // forwarder rewrote it to for the upstreams.
      if data.count >= 2 {
        data[0] = UInt8(entry.originalID >> 8)
        data[1] = UInt8(entry.originalID & 0xff)
      }
      entry.continuation.resume(returning: data)
    case .failure(let error):
      entry.continuation.resume(throwing: error)
    }
  }

  func close() async throws {
    try await channel?.close()
    channel = nil
    let stranded = pending
    pending = [:]
    for (_, entry) in stranded {
      entry.continuation.resume(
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
