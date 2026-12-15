import ArgumentParser
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

@main
struct Install: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "meshscale-install", abstract: "Install trusted MeshScale release binaries on this standalone host.")

  @Option(help: "Directory containing the native executable products from the release.")
  var products: String

  #if os(macOS)
  @Option(help: "HTTPS management origin, or an HTTP loopback origin.")
  var management: String

  @Option(help: "Existing local group whose members may operate the MeshScale daemon.")
  var socketGroup: String
  #elseif os(Linux)
  @Option(help: "First install only. DNS name or IPv6 address peers use for signal and relay.")
  var publicHost: String?

  @Option(help: "First install only. HTTPS origin validating enrollment sessions. Management binds to [::1]:8081 behind the host's TLS proxy.")
  var authority: String?
  #endif

  func run() throws {
    guard geteuid() == 0 else { throw Failure("Installation requires root privileges.") }
    let lock = open("/var/run/meshscale-install.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard lock >= 0 else { throw Failure("Cannot open the installation lock.") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure("A MeshScale installation is already running.") }
    let manager = Services.system
    let installation = Installation(products: URL(fileURLWithPath: products), root: URL(fileURLWithPath: "/"))
    #if os(macOS)
    let plan = try Plan.client(management: management, group: socketGroup)
    guard let group = getgrnam(socketGroup) else { throw Failure("Unknown local socket group.") }
    let gid = group.pointee.gr_gid
    try installation.apply(plan)
    try manager.startClient()
    try manager.checkClient(group: gid)
    print("MeshScale is running. The CLI is available at /Library/MeshScale/bin/meshscale and in new login sessions.")
    #elseif os(Linux)
    guard !FileManager.default.fileExists(atPath: "/etc/acs/boot-loader.env"),
          !FileManager.default.fileExists(atPath: "/etc/acs/meshscale-management.env") else {
      throw Failure("Use the fleet's MeshScale rollout for managed machines.")
    }
    let configured = try installation.hasManagementSettings()
    try installation.apply(.server(publicHost: publicHost, authority: authority, configured: configured))
    try manager.startServer()
    Thread.sleep(forTimeInterval: 2)
    for service in Service.allCases {
      guard try manager.invoke("systemctl", ["is-active", "--quiet", service.name]) else {
        throw Failure("\(service.name) did not remain active.")
      }
    }
    print("MeshScale management, signal and relay are active.")
    #else
    throw Failure("This installer supports macOS and Linux service hosts.")
    #endif
  }
}
