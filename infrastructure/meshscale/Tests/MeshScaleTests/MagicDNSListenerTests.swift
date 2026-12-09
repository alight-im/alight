import Foundation
import MeshScaleCore
import NIOCore
import NIOPosix
import Testing

@testable import MeshScaleDNS

/// The Magic DNS listener is the host's only resolver once the resolver
/// integration repoints `/etc/resolv.conf`, so it must outlive any one
/// datagram's failure.
struct MagicDNSListenerTests {
  @Test func theListenerKeepsAnsweringAfterADatagramError() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let upstream = try await DatagramBootstrap(group: group)
      .bind(host: "::1", port: 0) { channel in
        channel.pipeline.addHandler(UpstreamEcho()).map { channel }
      }
    let upstreamPort = try #require(upstream.localAddress?.port)
    let server = MagicDNSServer(registry: NameRegistry(), upstreams: [Endpoint(host: "::1", port: upstreamPort)])
    try await server.bind(on: group, host: "::1", port: 0)
    let listener = try #require(server.channel)
    let serverPort = try #require(listener.localAddress?.port)

    var query = DNSWire.Message(id: 0x2A2A)
    query.recursionDesired = true
    query.questions = [.init(name: "example.com", type: 28, qclass: 1)]
    let encoded = DNSWire.encode(query)

    #expect(try await ask(encoded, port: serverPort, group: group) == encoded)
    // What a reply to a client that already went away produces on Linux.
    listener.pipeline.fireErrorCaught(IOError(errnoCode: ECONNREFUSED, reason: "recvmsg"))
    #expect(listener.isActive)
    #expect(try await ask(encoded, port: serverPort, group: group) == encoded)

    // A bad descriptor is a channel failure, not a transient packet failure.
    listener.pipeline.fireErrorCaught(IOError(errnoCode: EBADF, reason: "recvmsg"))
    try await listener.closeFuture.get()
    #expect(!listener.isActive)

    try await server.close()
    try await upstream.close()
    try await group.shutdownGracefully()
  }

  /// Sends one query from a fresh socket and waits for its reply.
  private func ask(_ query: Data, port: Int, group: any EventLoopGroup) async throws -> Data {
    let reply = group.next().makePromise(of: Data.self)
    let client = try await DatagramBootstrap(group: group)
      .bind(host: "::1", port: 0) { channel in
        channel.pipeline.addHandler(FirstReply(promise: reply)).map { channel }
      }
    let target = try SocketAddress(ipAddress: "::1", port: port)
    var buffer = client.allocator.buffer(capacity: query.count)
    buffer.writeBytes(query)
    try await client.writeAndFlush(AddressedEnvelope(remoteAddress: target, data: buffer))
    group.next().scheduleTask(in: .seconds(5)) { reply.fail(ChannelError.connectTimeout(.seconds(5))) }
    defer { client.close(promise: nil) }
    return try await reply.futureResult.get()
  }
}

/// An upstream that answers every query with the query itself.
private final class UpstreamEcho: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>
  typealias OutboundOut = AddressedEnvelope<ByteBuffer>
  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    context.writeAndFlush(wrapOutboundOut(unwrapInboundIn(data)), promise: nil)
  }
}

private final class FirstReply: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>
  let promise: EventLoopPromise<Data>
  init(promise: EventLoopPromise<Data>) { self.promise = promise }
  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    var buffer = unwrapInboundIn(data).data
    promise.succeed(Data(buffer.readBytes(length: buffer.readableBytes) ?? []))
  }
}
