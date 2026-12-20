import Foundation
import KwiftLog
import KwiftLogShipping
import MeshScaleAgent
import MeshScaleCore
import MeshScaleDNS
import MeshScaleKit
import MeshScaleWireGuard
import Synchronization
#if canImport(Dispatch)
import Dispatch
#endif

/// `meshscaled` — the MeshScale device agent.
///
///   MESH_MANAGEMENT    control plane URL    (default http://[::1]:8081)
///   MESH_STATE_DIR     identity/enrollment  (default /var/lib/meshscale,
///                       falls back to ~/.meshscale)
///   MESH_SETUP_KEY     enroll on boot
///   MESH_TCS_TOKEN     enroll through the TCS bridge instead
///   MESH_NAME          device name          (default hostname)
///   MESH_LISTEN_PORT   wireguard udp port   (default 0 = kernel-chosen)
///   MESH_DNS_LISTEN    magic dns bind       (default [::1]:53 on Linux, [::1]:5354 elsewhere)
///   MESH_SOCKET        ipc socket path      (default /var/run/meshscaled.sock)
///   MESH_SOCKET_GROUP  group allowed to use the socket (mode 0660;
///                       default none: 0600, owner only)
///   MESH_DNS_NAME      full magic dns name  (e.g. tcs.us-east-1.control-plane.ab3k9;
///                       default MESH_NAME inside the mesh zone)
///   MESH_ENDPOINTS     public [ipv6]:port list peers elsewhere reach our
///                       wireguard port at (local addresses are automatic)
///   MESH_TUNNEL        kernel (default) or none — none keeps the control
///                       plane running without carrying packets
///   MESH_TUNNEL_NAME   linux interface name (default meshscale0)
///   MESH_RESOLVER      system (default) or none — whether to point the
///                       system resolver at magic dns
///   MESH_ACS_AUTHORITY the ACS key authority this device enrolls and
///                       rotates pair keys through; wins over the one the
///                       enrollment answers (ACS machines: their region's
///                       control plane over the private network)
///   MESH_LOG_LEVEL     trace, debug, info (default), notice, warning, error
///   MESH_LOG_URL       a log service to send entries to as well as standard
///                       error (ACS: https://control-plane/v1/logs/system/…)
///   MESH_LOG_TOKEN     bearer token for MESH_LOG_URL
///   KWIFTLOG_SPOOL     the spool root its events and crashes are written to
///                       for the machine's shipper (docs: Logging)
///   KWIFTLOG_MACHINE   the machine name its events carry (default hostname)
let env = ProcessInfo.processInfo.environment

let logShipper = HTTPLogShipper.install(endpoint: env["MESH_LOG_URL"], token: env["MESH_LOG_TOKEN"])
// Every event also goes to the spool, written before anything can lose it,
// and a crash is recorded there as the process dies: 1,225 silent restarts
// in a day left nothing behind before.
do {
  let source = LogSource(service: "meshscaled", machine: env["KWIFTLOG_MACHINE"] ?? env["MESH_NAME"] ?? ProcessInfo.processInfo.hostName)
  let spool = try LogSpool.open(source: source, environment: env)
  try LogCrashHandler.install(spool: spool)
  LogRuntime.configure { configuration in
    configuration.backends.append(spool.backend)
  }
} catch {
  #log(.error, "the log spool could not be opened; crashes will not be recorded", in: "meshscale.agent") { "error" => error }
}
#log(.notice, "the process started", in: "meshscale.agent") { "pid" => Int(ProcessInfo.processInfo.processIdentifier) }

// MESH_LOG_LEVEL lowers (or raises) the runtime threshold; trace and debug
// lines exist only in builds compiled with KWIFTLOG_ENABLE_LOW_LEVELS.
if let name = env["MESH_LOG_LEVEL"] {
  if let level = LogLevel.allCases.first(where: { $0.name == name }) {
    LogRuntime.setMinimumLevel(level)
  } else {
    #log(.error, "ignoring unknown MESH_LOG_LEVEL", in: "meshscale.agent") { "value" => name }
  }
}

let management = URL(string: env["MESH_MANAGEMENT"] ?? "http://[::1]:8081")
guard let management else {
  #log(.error, "invalid MESH_MANAGEMENT", in: "meshscale.agent")
  exit(2)
}

let defaultStateDir = FileManager.default.homeDirectoryForCurrentUser
  .appending(path: ".meshscale")
let stateDir = URL(filePath: env["MESH_STATE_DIR"] ?? "/var/lib/meshscale")
let usableStateDir =
  FileManager.default.isWritableFile(atPath: stateDir.deletingLastPathComponent().path())
  ? stateDir : defaultStateDir


func parseEndpoints(_ text: String) -> [Endpoint] {
  text.split(separator: ",").compactMap { entry in
    guard let endpoint = Endpoint(parsing: entry) else {
      #log(.error, "ignoring malformed MESH_ENDPOINTS entry", in: "meshscale.agent") { "entry" => String(entry) }
      return nil
    }
    return endpoint
  }
}

// The host's own resolvers before the integration points everything at
// Magic DNS: they become the upstreams of last resort, so an enrollment
// with empty or wrong upstreams never costs ordinary resolution.
// Loopback entries are unusable as upstreams (they are the integration's
// own handwriting or resolved's stub) and are skipped.
func originalResolvers() -> [Endpoint] {
  guard let contents = try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8) else { return [] }
  return contents.split(separator: "\n").compactMap { line in
    let fields = line.split(separator: " ", omittingEmptySubsequences: true)
    guard fields.count >= 2, fields[0] == "nameserver" else { return nil }
    let host = String(fields[1])
    guard !host.hasPrefix("127."), host != "::1" else { return nil }
    return Endpoint(host: host, port: 53)
  }
}

#if os(Linux)
// The Linux integration writes resolv.conf, which cannot carry a port.
let defaultDNSListen = Endpoint(host: "::1", port: 53)
#else
let defaultDNSListen = Endpoint(host: "::1", port: 5354)
#endif

var configuration = AgentConfiguration(
  stateDir: usableStateDir,
  managementURL: management,
  setupKey: env["MESH_SETUP_KEY"],
  tcsToken: env["MESH_TCS_TOKEN"],
  deviceName: env["MESH_NAME"] ?? ProcessInfo.processInfo.hostName,
  listenPort: Int(env["MESH_LISTEN_PORT"] ?? "0") ?? 0,
  dnsListen: env["MESH_DNS_LISTEN"].flatMap { Endpoint(parsing: $0) } ?? defaultDNSListen,
  socketPath: env["MESH_SOCKET"] ?? DaemonProtocol.defaultSocketPath,
  socketGroup: env["MESH_SOCKET_GROUP"],
  dnsName: env["MESH_DNS_NAME"],
  publicEndpoints: parseEndpoints(env["MESH_ENDPOINTS"] ?? ""),
  acsAuthorityURL: env["MESH_ACS_AUTHORITY"].flatMap { $0.isEmpty ? nil : URL(string: $0) })
configuration.fallbackUpstreams = originalResolvers()

let tunnel: any TunnelDevice
if env["MESH_TUNNEL"] == "none" {
  tunnel = NullTunnelDevice()
} else {
  do {
    let device = try KernelTunnelDevice(requestedName: env["MESH_TUNNEL_NAME"] ?? "meshscale0")
    #log(.info, "tunnel open", in: "meshscale.agent") { "interface" => device.interfaceName }
    tunnel = device
  } catch {
    #log(.error, "cannot open the tunnel device (needs root); MESH_TUNNEL=none runs without one", in: "meshscale.agent") {
      "error" => "\(error)"
    }
    exit(1)
  }
}

var resolver: (any ResolverIntegration)?
if env["MESH_RESOLVER"] != "none" {
  #if os(Linux)
  resolver = SystemdResolvedIntegration()
  #elseif os(macOS)
  resolver = DarwinResolverIntegration()
  #endif
}

let agent = MeshAgent(
  configuration: configuration,
  tunnel: tunnel,
  resolver: resolver)

#log(.info, "meshscaled starting", in: "meshscale.agent") {
  "management" => management.absoluteString
  "state" => usableStateDir.path()
}
#if !os(Windows)
// systemd stops the agent with SIGTERM (a restart, a rollout, a mesh sync):
// bring the mesh down and close the control socket, so run() returns, the
// socket file is removed and the next start binds cleanly.
signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
termination.setEventHandler {
  #log(.notice, "meshscaled stopping", in: "meshscale.agent")
  Task { await agent.stop() }
}
termination.resume()
#endif

/// Serves until the agent stops and returns the process's exit status. A
/// failure is logged with its error and exits 1: never a trap, whose core
/// dump would turn a restart loop into one that holds the CPU.
func serve() async -> Int32 {
  do {
    try await agent.run()
    #log(.notice, "meshscaled stopped", in: "meshscale.agent")
    return 0
  } catch {
    #log(.critical, "meshscaled failed", in: "meshscale.agent") { "error" => "\(error)" }
    return 1
  }
}

let exitStatus = Mutex<Int32>(0)
if let logShipper {
  do {
    try await logShipper.sending {
      let status = await serve()
      exitStatus.withLock { $0 = status }
    }
  } catch {
    #log(.critical, "log shipping failed", in: "meshscale.agent") { "error" => "\(error)" }
    exitStatus.withLock { $0 = 1 }
  }
} else {
  let status = await serve()
  exitStatus.withLock { $0 = status }
}
exit(exitStatus.withLock { $0 })
