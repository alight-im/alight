import Foundation
import MeshScaleCore
import NIOCore
import NIOPosix
import Testing

@testable import MeshScaleDNS

struct UpstreamForwarderTests {
  @Test func aDeadUpstreamDoesNotStarveALiveOne() async throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    let echo = try await DatagramBootstrap(group: group)
      .bind(host: "::1", port: 0) { channel in
        channel.pipeline.addHandler(UDPEchoHandler()).map { channel }
      }
    let echoPort = echo.localAddress?.port ?? 0
    #expect(echoPort != 0)

    let forwarder = UpstreamForwarder(upstreams: [
      Endpoint(host: "::1", port: 1),
      Endpoint(host: "::1", port: echoPort),
    ])
    let query = Data([0xAB, 0xCD, 1, 2, 3, 4])
    let reply = try await forwarder.forward(query, on: group)
    #expect(reply == query)

    try await forwarder.close()
    try await echo.close()
    try await group.shutdownGracefully()
  }
}

private final class UDPEchoHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>
  typealias OutboundOut = AddressedEnvelope<ByteBuffer>

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    context.writeAndFlush(wrapOutboundOut(unwrapInboundIn(data)), promise: nil)
  }
}
