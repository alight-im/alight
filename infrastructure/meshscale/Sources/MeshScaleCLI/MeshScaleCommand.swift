import Foundation
import MeshScaleCore
import MeshScaleKit

/// The `meshscale` command line: status, peers, enrollment and the mesh's
/// up/down switch. Hand-rolled parsing like the repo's other CLIs.
public enum MeshScaleCommand {
  /// Every credential and address the CLI takes also has an environment
  /// variable, so callers (agents, the HSR plugin, launchd) can keep
  /// secrets out of the process list.
  private static let env = ProcessInfo.processInfo.environment

  private static func flag(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), arguments.count > index + 1
    else { return nil }
    return arguments[index + 1]
  }

  public static func run(arguments: [String]) async throws -> Int32 {
    guard let subcommand = arguments.first else {
      print(usage)
      return 0
    }
    var client = DaemonClient()
    if let socket = flag("--socket", in: arguments) ?? env["MESH_SOCKET"] {
      client.socketPath = socket
    }
    switch subcommand {
    case "status":
      let response = try await client.send(.init(.status))
      guard let status = response.payload(as: AgentStatus.self) else {
        fputs("error: \(response.body)\n", stderr)
        return 1
      }
      printStatus(status)
      return 0
    case "peers":
      let response = try await client.send(.init(.peers))
      guard let peers = response.payload(as: [PeerStatus].self) else {
        fputs("error: \(response.body)\n", stderr)
        return 1
      }
      printPeers(peers)
      return 0
    case "up":
      let response = try await client.send(.init(.up))
      print(response.ok ? "mesh up" : "error: \(response.body)")
      return response.ok ? 0 : 1
    case "down":
      let response = try await client.send(.init(.down))
      print(response.ok ? "mesh down" : "error: \(response.body)")
      return response.ok ? 0 : 1
    case "enroll":
      var params: [String: String] = [:]
      var iterator = arguments.dropFirst().makeIterator()
      while let argument = iterator.next() {
        switch argument {
        case "--setup-key": params["setupKey"] = iterator.next()
        case "--tcs-token": params["tcsToken"] = iterator.next()
        case "--name": params["name"] = iterator.next()
        case "--force": params["force"] = "true"
        default: break
        }
      }
      params["setupKey"] = params["setupKey"] ?? env["MESH_SETUP_KEY"]
      params["tcsToken"] = params["tcsToken"] ?? env["MESH_TCS_TOKEN"]
      params["name"] = params["name"] ?? env["MESH_NAME"]
      let response = try await client.send(.init(.enroll, params: params))
      guard let status = response.payload(as: AgentStatus.self) else {
        fputs("error: \(response.body)\n", stderr)
        return 1
      }
      print("enrolled as \(status.meshName ?? "?")")
      return 0
    case "setup-key":
      // Admin operation — goes to management, not the daemon.
      guard let adminToken = flag("--admin-token", in: arguments) ?? env["MESH_ADMIN_TOKEN"]
      else {
        fputs("setup-key needs --admin-token or MESH_ADMIN_TOKEN\n", stderr)
        return 2
      }
      let management = flag("--management", in: arguments) ?? env["MESH_MANAGEMENT"] ?? "http://[::1]:8081"
      guard let baseURL = URL(string: management) else {
        fputs("bad --management URL \(management)\n", stderr)
        return 2
      }
      let mgmt = ManagementClient(baseURL: baseURL)
      let label = arguments.dropFirst().first { !$0.hasPrefix("-") } ?? "key"
      let response = try await mgmt.createSetupKey(
        label: label, adminToken: adminToken)
      print(response.key)
      return 0
    case "federation":
      return try await federation(arguments)
    case "help", "--help", "-h":
      print(usage)
      return 0
    default:
      fputs("unknown subcommand \(subcommand)\n\n", stderr)
      print(usage)
      return 2
    }
  }

  /// `federation request | list` — admin operations against a control
  /// plane, like `setup-key`.
  private static func federation(_ arguments: [String]) async throws -> Int32 {
    guard let adminToken = flag("--admin-token", in: arguments) ?? env["MESH_ADMIN_TOKEN"]
    else {
      fputs("federation needs --admin-token or MESH_ADMIN_TOKEN\n", stderr)
      return 2
    }
    let management = flag("--management", in: arguments) ?? env["MESH_MANAGEMENT"] ?? "http://[::1]:8081"
    guard let baseURL = URL(string: management) else {
      fputs("bad --management URL \(management)\n", stderr)
      return 2
    }
    let mgmt = ManagementClient(baseURL: baseURL)

    switch arguments.dropFirst().first {
    case "request":
      guard let endpoint = flag("--endpoint", in: arguments) else {
        fputs("federation request needs --endpoint URL\n", stderr)
        return 2
      }
      let remote = try await mgmt.requestFederation(
        endpoint: endpoint,
        tcsToken: flag("--tcs-token", in: arguments) ?? env["MESH_TCS_TOKEN"],
        federationSecret: flag("--secret", in: arguments) ?? env["MESH_FED_SECRET"],
        adminToken: adminToken)
      print("federated with \(remote.name) (\(remote.id))")
      return 0
    case "list":
      let links = try await mgmt.federations(adminToken: adminToken)
      if links.isEmpty {
        print("no federation links")
        return 0
      }
      for link in links {
        let sync = link.lastSyncAt.map { "\($0)" } ?? "never"
        print("\(link.mesh.name)  \(link.mesh.id)  \(link.mesh.endpoint)"
          + "  peers:\(link.remotePeerCount)  serial:\(link.remoteSerial)  synced:\(sync)")
      }
      return 0
    default:
      fputs("usage: meshscale federation {request|list} ...\n", stderr)
      return 2
    }
  }

  private static func printStatus(_ status: AgentStatus) {
    print("mesh:      \(status.meshName ?? "not enrolled")")
    print("state:     \(status.up ? "up" : "down")")
    print("dns zone:  \(status.dnsZone)")
    print("control:   \(status.managementURL)")
    if let peer = status.peer {
      print("address:   \(peer.address)")
      print("public:    \(peer.publicKey)")
    }
    if !status.peers.isEmpty {
      print("")
      printPeers(status.peers)
    }
  }

  private static func printPeers(_ peers: [PeerStatus]) {
    print("NAME".padding(toLength: 24, withPad: " ", startingAt: 0)
      + "  ENDPOINT".padding(toLength: 24, withPad: " ", startingAt: 0)
      + "  RX/TX")
    for peer in peers {
      let endpoint = (peer.viaRelay ? "relay:" : "") + (peer.endpoint ?? "—")
      print(
        peer.meshName.padding(toLength: 24, withPad: " ", startingAt: 0)
          + "  \(endpoint)".padding(toLength: 24, withPad: " ", startingAt: 0)
          + "  \(peer.bytesReceived)/\(peer.bytesSent)")
    }
  }

  static let usage = """
    meshscale — MeshScale mesh networking

    Commands (talk to a running meshscaled):
      status                        mesh status + peer table
      peers                         live peer sessions
      enroll [--setup-key K | --tcs-token T] [--name NAME] [--force]
      up | down                     bring the mesh up or down
      setup-key [--management URL] --admin-token T [LABEL]
                                    mint an enrollment key on the control plane
      federation request [--management URL] --admin-token T
          --endpoint URL [--tcs-token T | --secret S]
                                    link this control plane to another mesh
      federation list [--management URL] --admin-token T
                                    show established federation links

    Options:
      --socket PATH                 daemon socket (default \(DaemonProtocol.defaultSocketPath))

    Every option and credential also reads an environment variable, so
    agents and services keep secrets out of the process list:
      MESH_SOCKET, MESH_SETUP_KEY, MESH_TCS_TOKEN, MESH_NAME,
      MESH_ADMIN_TOKEN, MESH_MANAGEMENT, MESH_FED_SECRET
    """
}
