import NIOCore

/// An ephemeral, bidirectional byte stream on an authenticated sync connection.
///
/// Bytes are not stored or replayed. Reads do not preserve write boundaries;
/// applications supply their own framing and negotiate support over sync first.
@available(anyAppleOS 27, *)
public struct TransientStream: Sendable {
  /// The stream's single-consumer incoming bytes.
  public let incoming: TransientStreamInput
  private let outgoing: NIOAsyncChannelOutboundWriter<ByteBuffer>

  init(
    incoming: NIOAsyncChannelInboundStream<ByteBuffer>,
    outgoing: NIOAsyncChannelOutboundWriter<ByteBuffer>
  ) {
    self.incoming = TransientStreamInput(incoming)
    self.outgoing = outgoing
  }

  /// Writes bytes, suspending when the transport applies backpressure.
  public func write(_ bytes: [UInt8]) async throws {
    var buffer = ByteBuffer()
    buffer.writeBytes(bytes)
    try await outgoing.write(buffer)
  }

  /// Finishes writing while allowing the incoming side to continue.
  public func finishWriting() {
    outgoing.finish()
  }
}

/// The incoming side of a ``TransientStream``. Create only one iterator.
@available(anyAppleOS 27, *)
public struct TransientStreamInput: AsyncSequence, Sendable {
  public typealias Element = [UInt8]
  private let stream: NIOAsyncChannelInboundStream<ByteBuffer>

  init(_ stream: NIOAsyncChannelInboundStream<ByteBuffer>) {
    self.stream = stream
  }

  public func makeAsyncIterator() -> Iterator {
    Iterator(stream.makeAsyncIterator())
  }

  public struct Iterator: AsyncIteratorProtocol {
    private var iterator: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator

    init(_ iterator: NIOAsyncChannelInboundStream<ByteBuffer>.AsyncIterator) {
      self.iterator = iterator
    }

    public mutating func next() async throws -> [UInt8]? {
      guard let buffer = try await iterator.next(isolation: #isolation) else { return nil }
      return Array(buffer.readableBytesView)
    }
  }
}
