import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

enum Service: String, CaseIterable {
  case signal, relay, management

  var name: String { "meshscale-\(rawValue)" }

  var unit: String {
    let settings = self == .management
      ? "EnvironmentFile=%E/meshscale/management.env\nStateDirectory=meshscale-management\nStateDirectoryMode=0700"
      : "EnvironmentFile=-%E/meshscale/\(rawValue).env"
    return """
      [Unit]
      Description=MeshScale \(rawValue)
      After=network-online.target
      Wants=network-online.target

      [Service]
      ExecStart=/usr/local/bin/\(name)
      \(settings)
      DynamicUser=yes
      Restart=on-failure
      RestartSec=2
      MemoryMax=256M
      NoNewPrivileges=yes
      ProtectSystem=strict
      ProtectHome=yes
      PrivateTmp=yes
      PrivateDevices=yes
      ProtectKernelTunables=yes
      ProtectKernelModules=yes
      ProtectControlGroups=yes
      RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
      LockPersonality=yes
      SystemCallArchitectures=native

      [Install]
      WantedBy=multi-user.target

      """
  }
}

struct Plan {
  enum Platform {
    case linux, macOS
  }
  enum Content {
    case product(String)
    case configuration(Data)
    case initialize(Data)
  }

  static let daemonLabel = "com.tessera.meshscaled"
  static let daemonFile = "Library/LaunchDaemons/\(daemonLabel).plist"
  static let managementFile = "etc/meshscale/management.env"

  let platform: Platform
  let entries: [(path: String, content: Content)]

  static func origin(_ input: String) throws -> String {
    guard !input.contains(where: { $0.isWhitespace || $0.isNewline }),
          let parts = URLComponents(string: input), let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          parts.path.isEmpty || parts.path == "/",
          parts.port.map({ (1...65535).contains($0) }) ?? true,
          parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "[::1]", "::1", "127.0.0.1"].contains(host)),
          let url = parts.url, url.absoluteString == input else {
      throw Failure("Use an HTTPS origin without credentials or a loopback HTTP origin.")
    }
    return input
  }

  static func advertisedHost(_ input: String) throws -> String {
    let host = input.hasPrefix("[") && input.hasSuffix("]") ? String(input.dropFirst().dropLast()) : input
    var ip = in6_addr()
    if !host.utf8.contains(0), inet_pton(AF_INET6, host, &ip) == 1 { return "[\(host)]" }
    guard input == host, host.utf8.count <= 253,
          host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-"
              && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
          }) else { throw Failure("Supply a public DNS name or IPv6 literal without a port.") }
    return host
  }

  static func server(publicHost: String?, authority: String?, configured: Bool) throws -> Self {
    var files: [(String, Content)] = []
    if configured {
      guard publicHost == nil, authority == nil else {
        throw Failure("An existing management.env is preserved. Omit first-install settings.")
      }
    } else {
      guard let publicHost, let authority else {
        throw Failure("First installation needs --public-host and --authority.")
      }
      let host = try advertisedHost(publicHost)
      let address = try origin(authority)
      // Enrollment credentials must never cross an unencrypted public interface.
      // Management is reached through the host's HTTPS reverse proxy.
      let environment = """
        MESH_MGMT_HOST=::1
        MESH_SIGNAL_URL=\(host):8082
        MESH_RELAY_URL=\(host):8083
        TCS_ADDRESS=\(address)

        """
      files.append((managementFile, .initialize(Data(environment.utf8))))
    }
    for service in Service.allCases {
      files.append(("usr/local/bin/\(service.name)", .product(service.name)))
      files.append(("etc/systemd/system/\(service.name).service", .configuration(Data(service.unit.utf8))))
    }
    return Self(platform: .linux, entries: files)
  }

  static func client(management: String, group: String) throws -> Self {
    guard !group.isEmpty, group.utf8.count <= 255,
          group.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }) else {
      throw Failure("Supply the local group that may access the daemon socket.")
    }
    // A user-managed package manager may own /usr/local/bin. Never run a
    // root daemon from there. macOS path_helper publishes both products.
    let directory = "Library/MeshScale/bin"
    let daemon: [String: Any] = [
      "Label": daemonLabel,
      "ProgramArguments": ["/\(directory)/meshscaled"],
      "EnvironmentVariables": ["MESH_MANAGEMENT": try origin(management), "MESH_SOCKET_GROUP": group],
      "KeepAlive": true, "RunAtLoad": true,
      "StandardOutPath": "/var/log/meshscaled.log",
      "StandardErrorPath": "/var/log/meshscaled.log"
    ]
    let plist = try PropertyListSerialization.data(fromPropertyList: daemon, format: .xml, options: 0)
    return Self(platform: .macOS, entries: [
      ("\(directory)/meshscale", .product("meshscale")),
      ("\(directory)/meshscaled", .product("meshscaled")),
      ("private/etc/paths.d/meshscale", .configuration(Data("/\(directory)\n".utf8))),
      (daemonFile, .configuration(plist))
    ])
  }
}
