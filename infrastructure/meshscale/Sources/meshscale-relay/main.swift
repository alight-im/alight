import Foundation
import KwiftLog
import MeshScaleRelay
import NIOPosix

/// `meshscale-relay` — the fallback path for peers that can't open a
/// direct UDP path.
///
///   MESH_RELAY_HOST    bind address   (default ::)
///   MESH_RELAY_PORT    bind port      (default 8083)
let env = ProcessInfo.processInfo.environment
let host = env["MESH_RELAY_HOST"] ?? "::"
let port = Int(env["MESH_RELAY_PORT"] ?? "8083") ?? 8083

let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
let server = RelayServer()
try await server.bind(on: group, host: host, port: port)

try await server.waitUntilClosed()
