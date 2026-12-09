import Foundation
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOPosix
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Bionic)
  import Bionic
#endif

/// Magic DNS: the per-device resolver that answers mesh names straight out
/// of the network map and forwards everything else to the configured
/// upstreams. This is what makes "connect by name, never by IP" true —
/// the system resolver is pointed at it for the mesh zone by the
/// platform's resolver integration.
///
/// WireGuard's transport does the encryption; DNS here is ordinary UDP on
/// the device, scoped so only mesh names are claimed and the rest pass
/// through.
public final class MagicDNSServer: @unchecked Sendable {
  private let registry: NameRegistry
  private let forwarder: UpstreamForwarder
  /// The listener channel once bound; tests reach its address and pipeline.
  private(set) var channel: Channel?

  public init(registry: NameRegistry, upstreams: [Endpoint]) {
    self.registry = registry
    self.forwarder = UpstreamForwarder(upstreams: upstreams)
  }

  /// Binds the resolver socket. Production installs bind the mesh zone to
  /// loopback through the platform's resolver plumbing; the port is
  /// configurable because claiming `:53` takes privileges or an
  /// entitlement on most OSes.
  public func bind(
    on group: any EventLoopGroup, host: String, port: Int
  ) async throws {
    let handler = QueryHandler(registry: registry, forwarder: forwarder, group: group)
    channel = try await DatagramBootstrap(group: group)
      .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
      .bind(host: host, port: port) { channel in
        channel.pipeline.addHandler(handler).map { channel }
      }
    #log(.info, "magic dns listening", in: "meshscale.dns") {
      "address" => "\(host):\(port)"
    }
  }

  public func close() async throws {
    if let channel, channel.isActive { try await channel.close() }
    try await forwarder.close()
  }
}

/// Answers one query: mesh names from the registry, others relayed
/// upstream with the client's address remembered for the reply.
private final class QueryHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = AddressedEnvelope<ByteBuffer>
  typealias OutboundOut = AddressedEnvelope<ByteBuffer>

  private let registry: NameRegistry
  private let forwarder: UpstreamForwarder
  private let group: any EventLoopGroup

  init(registry: NameRegistry, forwarder: UpstreamForwarder, group: any EventLoopGroup) {
    self.registry = registry
    self.forwarder = forwarder
    self.group = group
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    let envelope = unwrapInboundIn(data)
    var buffer = envelope.data
    guard let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
    let query = Data(bytes)
    let client = context.channel
    let clientAddress = envelope.remoteAddress
    Task {
      await answer(
        query: query, client: client, clientAddress: clientAddress)
    }
  }

  private func answer(
    query: Data, client: Channel, clientAddress: SocketAddress
  ) async {
    let request: DNSWire.Message
    do {
      request = try DNSWire.decodeQuery(query)
    } catch {
      #log(.debug, "unparsable dns query", in: "meshscale.dns") {
        "error" => "\(error)"
      }
      return
    }
    guard let question = request.questions.first else { return }

    if await registry.isMeshQuery(question.name) {
      var response = DNSWire.Message(id: request.id, isResponse: true)
      response.recursionDesired = request.recursionDesired
      response.authoritative = true
      response.questions = request.questions
      switch DNSWire.QType(rawValue: question.type) {
      case .aaaa:
        if let address = await registry.lookup(question.name) {
          response.answers.append(
            DNSWire.Answer(
              name: question.name, type: DNSWire.QType.aaaa.rawValue,
              ttl: 120, rdata: DNSWire.aaaaRecord(address)))
        } else {
          response.rcode = 3  // NXDOMAIN inside our zone
        }
      case .ptr:
        if let target = await registry.reverseLookup(question.name) {
          var rdata = Data()
          for label in target.split(separator: ".") {
            rdata.append(UInt8(label.utf8.count))
            rdata.append(contentsOf: label.utf8)
          }
          rdata.append(0)
          response.answers.append(
            DNSWire.Answer(
              name: question.name, type: DNSWire.QType.ptr.rawValue,
              ttl: 120, rdata: rdata))
        } else {
          response.rcode = 3
        }
      case .a:
        // The mesh is IPv6 only: a known name has no A record, which is
        // NODATA (an empty answer), not NXDOMAIN.
        if await registry.lookup(question.name) == nil { response.rcode = 3 }
      default:
        response.rcode = 5  // REFUSED — the zone is ours, the type isn't
      }
      send(response, to: clientAddress, on: client)
      return
    }

    do {
      let reply = try await forwarder.forward(query, on: group)
      var buffer = client.allocator.buffer(capacity: reply.count)
      buffer.writeBytes(reply)
      client.writeAndFlush(
        wrapOutboundOut(
          AddressedEnvelope(remoteAddress: clientAddress, data: buffer)),
        promise: nil)
    } catch {
      #log(.notice, "upstream forward failed", in: "meshscale.dns") {
        "error" => "\(error)"
      }
      var response = DNSWire.Message(id: request.id, isResponse: true)
      response.rcode = 2  // SERVFAIL
      response.questions = request.questions
      send(response, to: clientAddress, on: client)
    }
  }

  private func send(
    _ message: DNSWire.Message, to address: SocketAddress, on channel: Channel
  ) {
    let encoded = DNSWire.encode(message)
    var buffer = channel.allocator.buffer(capacity: encoded.count)
    buffer.writeBytes(encoded)
    channel.writeAndFlush(
      wrapOutboundOut(AddressedEnvelope(remoteAddress: address, data: buffer)),
      promise: nil)
  }

  /// A datagram socket reports per-packet failures here — an ICMP port
  /// unreachable for a reply to a client that already gave up, a send
  /// to an unreachable upstream — and none of them is a fault of the
  /// listener. It stays open: the system resolver points only at Magic
  /// DNS, so closing it would end name resolution for the whole host.
  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    #if !os(Windows)
      if let ioError = error as? IOError,
        [ECONNREFUSED, EHOSTUNREACH, ENETUNREACH, EMSGSIZE, ENOBUFS].contains(ioError.errnoCode)
      {
        #log(.notice, "datagram error; the listener stays open", in: "meshscale.dns") {
          "error" => "\(error)"
        }
        return
      }
    #endif
    #log(.notice, "fatal datagram channel error; closing listener", in: "meshscale.dns") {
      "error" => "\(error)"
    }
    context.close(promise: nil)
  }
}
