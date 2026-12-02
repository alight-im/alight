import Foundation
import KwiftLog
import MeshScaleSignal
import NIOPosix

/// `meshscale-signal` — the rendezvous channel peers exchange sealed
/// endpoint offers over.
///
///   MESH_SIGNAL_HOST   bind address   (default ::)
///   MESH_SIGNAL_PORT   bind port      (default 8082)
let env = ProcessInfo.processInfo.environment
let host = env["MESH_SIGNAL_HOST"] ?? "::"
let port = Int(env["MESH_SIGNAL_PORT"] ?? "8082") ?? 8082

let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
let server = SignalServer()
try await server.bind(on: group, host: host, port: port)

// The daemon lives as long as its listener.
try await server.waitUntilClosed()
