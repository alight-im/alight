import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleKit
import NIOCore
import NIOPosix
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The daemon's unix-domain control socket: newline-delimited
/// ``DaemonRequest`` in, ``DaemonResponse`` out. One handler instance per
/// connection; requests dispatch into the agent's isolation.
actor IPCServer {
  private let path: String
  private let socketGroup: String?
  private let handle:
    @Sendable (DaemonProtocol.DaemonRequest) async -> DaemonProtocol.DaemonResponse

  init(
    path: String, group: String? = nil,
    handle: @escaping @Sendable (DaemonProtocol.DaemonRequest) async -> DaemonProtocol.DaemonResponse
  ) {
    self.path = path
    self.socketGroup = group
    self.handle = handle
  }

  /// The listening channel while ``run(on:)`` serves.
  private var channel: (any Channel)?

  /// Binds the socket and serves until the channel closes. Mode `0600` —
  /// the daemon's surface is root/user-only — or `0660` owned by `group`
  /// when one is set. A group that does not exist fails the daemon rather
  /// than silently locking its users out.
  ///
  /// The path is claimed first (``IPCSocketPath/claim(_:)``): a socket file
  /// an earlier run left behind is removed, one a live daemon serves is
  /// refused. The file is removed again when serving ends, so a restart
  /// always binds cleanly.
  func run(on group: any EventLoopGroup) async throws {
    let handle = self.handle
    _ = try IPCSocketPath.claim(path)
    let channel = try await ServerBootstrap(group: group)
      .childChannelInitializer { child in
        child.pipeline.addHandler(RequestHandler(handle: handle))
      }
      .bind(unixDomainSocketPath: path)
      .get()
    self.channel = channel
    defer {
      self.channel = nil
      IPCSocketPath.release(path)
    }
    #if !os(Windows)
    if let socketGroup {
      guard let entry = getgrnam(socketGroup) else {
        try? await channel.close()
        throw MeshScaleError.malformed("socket group \(socketGroup) does not exist")
      }
      guard chown(path, uid_t.max, entry.pointee.gr_gid) == 0, chmod(path, 0o660) == 0 else {
        try? await channel.close()
        throw MeshScaleError.malformed("cannot give \(path) to group \(socketGroup): errno \(errno)")
      }
    } else {
      _ = chmod(path, 0o600)
    }
    #endif
    #log(.info, "ipc socket listening", in: "meshscale.agent") {
      "path" => path
    }
    try await channel.closeFuture.get()
  }

  /// Stops serving: ``run(on:)`` returns and removes the socket file.
  func close() async {
    guard let channel else { return }
    do {
      try await channel.close()
    } catch ChannelError.alreadyClosed {
      // Closed already; run(on:) is returning.
    } catch {
      #log(.warning, "ipc socket close failed", in: "meshscale.agent") {
        "error" => "\(error)"
      }
    }
  }
}

/// Accumulates bytes, splits on newlines, answers one request per line.
private final class RequestHandler: ChannelInboundHandler, @unchecked Sendable {
  typealias InboundIn = ByteBuffer
  typealias OutboundOut = ByteBuffer

  private let handle:
    @Sendable (DaemonProtocol.DaemonRequest) async -> DaemonProtocol.DaemonResponse
  private var buffered = Data()

  init(
    handle: @escaping @Sendable (DaemonProtocol.DaemonRequest) async -> DaemonProtocol.DaemonResponse
  ) {
    self.handle = handle
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    var buffer = unwrapInboundIn(data)
    guard let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
    buffered.append(contentsOf: bytes)
    while let newline = buffered.firstIndex(of: 0x0A) {
      let line = buffered.prefix(upTo: newline)
      buffered = Data(buffered.suffix(from: buffered.index(after: newline)))
      let request: DaemonProtocol.DaemonRequest
      do {
        request = try JSONDecoder().decode(
          DaemonProtocol.DaemonRequest.self, from: line)
      } catch {
        write(.failure("bad request: \(error)"), on: context.channel)
        continue
      }
      let handle = self.handle
      let channel = context.channel
      let eventLoop = context.eventLoop
      Task {
        let response = await handle(request)
        eventLoop.execute {
          self.write(response, on: channel)
        }
      }
    }
  }

  private func write(
    _ response: DaemonProtocol.DaemonResponse, on channel: any Channel
  ) {
    do {
      var out = try JSONEncoder().encode(response)
      out.append(0x0A)
      var buffer = channel.allocator.buffer(capacity: out.count)
      buffer.writeBytes(out)
      channel.writeAndFlush(wrapOutboundOut(buffer), promise: nil)
    } catch {
      #log(.notice, "ipc reply encode failed", in: "meshscale.agent") {
        "error" => "\(error)"
      }
    }
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    #log(.notice, "ipc channel error", in: "meshscale.agent") {
      "error" => "\(error)"
    }
    context.close(promise: nil)
  }
}
