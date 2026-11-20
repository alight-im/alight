import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOExtras
import NIOPosix

/// Channel pipeline for relay connections: `[u32 BE length][frame body]`
/// where the body is a ``RelayFrame`` binary message. Shared by the server
/// and the client.
enum RelayCodec {
  static func install(
    on channel: any Channel,
    onFrame: @escaping @Sendable (RelayFrame, any Channel) -> Void
  ) -> EventLoopFuture<Void> {
    let framing = LengthFieldBasedFrameDecoder(lengthFieldLength: .four)
    let framed = ByteToMessageHandler(framing)
    let handler = FrameHandler(onFrame: onFrame)
    return channel.pipeline.addHandler(framed).flatMap {
      channel.pipeline.addHandler(handler)
    }
  }

  static func write(_ frame: RelayFrame, on channel: any Channel) async throws {
    let body = try frame.encode()
    var buffer = channel.allocator.buffer(capacity: 4 + body.count)
    buffer.writeInteger(UInt32(body.count), endianness: .big)
    buffer.writeBytes(body)
    try await channel.writeAndFlush(buffer).get()
  }
}

private final class FrameHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = ByteBuffer

  private let onFrame: @Sendable (RelayFrame, any Channel) -> Void

  init(onFrame: @escaping @Sendable (RelayFrame, any Channel) -> Void) {
    self.onFrame = onFrame
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    var buffer = unwrapInboundIn(data)
    guard let bytes = buffer.readBytes(length: buffer.readableBytes),
      let frame = RelayFrame(body: Data(bytes))
    else {
      #log(.debug, "unparsable relay frame", in: "meshscale.relay")
      return
    }
    onFrame(frame, context.channel)
  }
}
