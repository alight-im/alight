import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOExtras
import NIOPosix

/// Channel pipeline for the signal stream: `[u32 BE length][JSON body]`
/// frames of ``SignalMessage``, used identically by the server and the
/// client.
enum SignalCodec {
  /// Installs the length-field decoder and JSON handlers. `onMessage`
  /// hops into the caller's concurrency — it fires on the event loop.
  static func install(
    on channel: any Channel,
    onMessage: @escaping @Sendable (SignalMessage, any Channel) -> Void
  ) -> EventLoopFuture<Void> {
    let framing = LengthFieldBasedFrameDecoder(lengthFieldLength: .four)
    let framed = ByteToMessageHandler(framing)
    let handler = MessageHandler(onMessage: onMessage)
    return channel.pipeline.addHandler(framed).flatMap {
      channel.pipeline.addHandler(handler)
    }
  }

  /// Writes one framed message directly on a channel.
  static func write(_ message: SignalMessage, on channel: any Channel) async throws {
    let body = try JSONEncoder().encode(message)
    var buffer = channel.allocator.buffer(capacity: 4 + body.count)
    buffer.writeInteger(UInt32(body.count), endianness: .big)
    buffer.writeBytes(body)
    try await channel.writeAndFlush(buffer).get()
  }
}

/// Decodes framed bodies into ``SignalMessage`` values for the pipeline's
/// owner. The last handler in the pipeline — inbound ends here.
private final class MessageHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = ByteBuffer
  typealias OutboundOut = ByteBuffer

  private let onMessage: @Sendable (SignalMessage, any Channel) -> Void

  init(onMessage: @escaping @Sendable (SignalMessage, any Channel) -> Void) {
    self.onMessage = onMessage
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    var buffer = unwrapInboundIn(data)
    guard let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
    let message: SignalMessage
    do {
      message = try JSONDecoder().decode(SignalMessage.self, from: Data(bytes))
    } catch {
      #log(.debug, "undecodable signal frame", in: "meshscale.signal") {
        "error" => "\(error)"
      }
      return
    }
    onMessage(message, context.channel)
  }
}
