import NIOCore
import NIOPosix
import Synchronization

/// A loopback UDP relay between a link and its host that can go silent or
/// change the address the host sees.
///
/// The link dials the relay's port; the relay forwards each datagram to the
/// host and each answer back. While ``blackhole`` is on, it drops every
/// datagram both ways without telling either side, the way a dead network
/// path, a lost NAT mapping or a proxy that forgot the flow does. Turned back
/// on, it forwards again, so a link that redials gets through. After
/// ``rebind(afterForwarding:)`` it moves the link's datagrams to another
/// source port mid-connection, the way a NAT rebinding or a client changing
/// networks does.
final class DatagramRelay: Sendable {
  /// The port links dial.
  let port: Int

  private let front: any Channel
  private let back: any Channel
  /// The socket the link's datagrams leave from once the relay rebinds.
  private let rebound: any Channel
  private let state: Shared

  private struct State {
    var blackhole = false
    var client: SocketAddress?
    var upstream: SocketAddress
    /// Bytes passed from the host to the link so far.
    var forwardedToLink = 0
    /// The ``forwardedToLink`` count at which the relay rebinds, if asked to.
    var rebindAt: Int?
    var hasRebound = false
  }

  /// The relay's state, shared by both directions.
  private final class Shared: Sendable {
    let mutex: Mutex<State>
    init(_ state: State) { mutex = Mutex(state) }
    func withLock<Result>(_ body: (inout State) -> Result) -> Result { mutex.withLock { body(&$0) } }
  }

  /// Starts relaying from a new loopback port to `upstream` on loopback.
  ///
  /// Both sockets bind the address `localhost` resolves to first, the one a
  /// link dialing `localhost` sends to.
  static func start(upstream port: Int) async throws -> DatagramRelay {
    guard let loopback = try SocketAddress.makeAddressResolvingHost("localhost", port: 0).ipAddress else {
      throw RelayFailure.unbound
    }
    let state = Shared(State(upstream: try SocketAddress(ipAddress: loopback, port: port)))
    let back = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: loopback, port: 0).get()
    let rebound = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: loopback, port: 0).get()
    let front = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .channelInitializer { channel in
        channel.pipeline.addHandler(Forward(state: state, toward: { envelope in
          let (upstream, hasRebound) = state.withLock { ($0.upstream, $0.hasRebound) }
          (hasRebound ? rebound : back).writeAndFlush(AddressedEnvelope(remoteAddress: upstream, data: envelope.data), promise: nil)
        }, remember: true))
      }
      .bind(host: loopback, port: 0).get()
    // Answers reach the link through the front socket whichever socket they
    // arrived on, so the link never sees the change.
    let toLink: @Sendable (AddressedEnvelope<ByteBuffer>) -> Void = { envelope in
      let client = state.withLock { state -> SocketAddress? in
        state.forwardedToLink += envelope.data.readableBytes
        if let rebindAt = state.rebindAt, state.forwardedToLink >= rebindAt { state.hasRebound = true }
        return state.client
      }
      guard let client else { return }
      front.writeAndFlush(AddressedEnvelope(remoteAddress: client, data: envelope.data), promise: nil)
    }
    try await back.pipeline.addHandler(Forward(state: state, toward: toLink, remember: false)).get()
    try await rebound.pipeline.addHandler(Forward(state: state, toward: toLink, remember: false)).get()
    guard let bound = front.localAddress?.port else { throw RelayFailure.unbound }
    return DatagramRelay(port: bound, front: front, back: back, rebound: rebound, state: state)
  }

  private init(port: Int, front: any Channel, back: any Channel, rebound: any Channel, state: Shared) {
    self.port = port
    self.front = front
    self.back = back
    self.rebound = rebound
    self.state = state
  }

  /// Whether every datagram is dropped.
  var blackhole: Bool {
    get { state.withLock { $0.blackhole } }
    set { state.withLock { $0.blackhole = newValue } }
  }

  /// Sends what the link writes to another loopback port from now on, the way
  /// a load balancer moves a flow to another server instance.
  func redirect(to port: Int) throws {
    let current = state.withLock { $0.upstream }
    guard let address = current.ipAddress else { throw RelayFailure.unbound }
    let moved = try SocketAddress(ipAddress: address, port: port)
    state.withLock { $0.upstream = moved }
  }

  /// Sends the link's datagrams from another source port once `bytes` more
  /// have passed from the host to the link, so the host sees the link's
  /// address change in the middle of what it is sending.
  func rebind(afterForwarding bytes: Int) {
    state.withLock { $0.rebindAt = $0.forwardedToLink + bytes }
  }

  /// Whether the link's datagrams now leave from the other source port.
  var hasRebound: Bool { state.withLock { $0.hasRebound } }

  /// Closes every socket.
  func stop() async throws {
    try await front.close()
    try await back.close()
    try await rebound.close()
  }

  private enum RelayFailure: Error { case unbound }

  /// Passes each datagram one way unless the relay is silent.
  private final class Forward: ChannelInboundHandler, Sendable {
    typealias InboundIn = AddressedEnvelope<ByteBuffer>

    private let state: Shared
    private let toward: @Sendable (AddressedEnvelope<ByteBuffer>) -> Void
    private let remember: Bool

    init(state: Shared, toward: @escaping @Sendable (AddressedEnvelope<ByteBuffer>) -> Void, remember: Bool) {
      self.state = state
      self.toward = toward
      self.remember = remember
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
      let envelope = unwrapInboundIn(data)
      let silent = state.withLock { state in
        // A redial comes from a new socket: answers go to the newest one.
        if remember, !state.blackhole { state.client = envelope.remoteAddress }
        return state.blackhole
      }
      guard !silent else { return }
      toward(envelope)
    }
  }
}
