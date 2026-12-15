import Foundation
import Synchronization
import Testing
@testable import MeshScaleInstaller

@Suite struct InstallationTests {
  private func withHost(_ run: (Installation) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let products = directory.appendingPathComponent("products")
    let root = directory.appendingPathComponent("host")
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: directory) }
      catch { Issue.record("Cannot clean up installation fixture: \(error)") }
    }
    try run(.init(products: products, root: root))
  }

  private func executable(_ name: String, in directory: URL, server: Bool) throws {
    let location = directory.appendingPathComponent(name)
    let header = server ? Data([0x7f, 0x45, 0x4c, 0x46]) : Data([0xcf, 0xfa, 0xed, 0xfe])
    try (header + Data(name.utf8)).write(to: location)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: location.path)
  }

  @Test func linuxServicesUseInstalledProgramsAndPreserveSettings() throws {
    try withHost { host in
      for role in Service.allCases { try executable(role.name, in: host.products, server: true) }
      let plan = try Plan.server(publicHost: "2001:db8::8", authority: "https://authority.example", configured: false)
      try host.apply(plan)
      let settings = host.root.appendingPathComponent(Plan.managementFile)
      let environment = try String(contentsOf: settings, encoding: .utf8)
      #expect(environment.contains("MESH_SIGNAL_URL=[2001:db8::8]:"))
      #expect(environment.contains("MESH_RELAY_URL=[2001:db8::8]:"))
      #expect(environment.contains("TCS_ADDRESS=https://authority.example"))
      #expect(try host.hasManagementSettings())
      for role in Service.allCases {
        let unit = host.root.appendingPathComponent("etc/systemd/system/\(role.name).service")
        let contents = try String(contentsOf: unit, encoding: .utf8)
        let command = try #require(contents.split(separator: "\n").first { $0.hasPrefix("ExecStart=") })
        let program = host.root.appendingPathComponent(String(command.dropFirst("ExecStart=/".count)))
        #expect(FileManager.default.isExecutableFile(atPath: program.path))
        #expect(try Data(contentsOf: program) == Data(contentsOf: host.products.appendingPathComponent(role.name)))
      }
      let customized = Data((environment + "MESH_DNS_ZONE=custom\n").utf8)
      try customized.write(to: settings)
      try host.apply(.server(publicHost: nil, authority: nil, configured: host.hasManagementSettings()))
      #expect(try Data(contentsOf: settings) == customized)
      #expect(throws: Failure.self) { try host.apply(plan) }
      #expect(try Data(contentsOf: settings) == customized)
    }
  }

  @Test func launchDaemonReferencesInstalledBinaryAndPublishesClient() throws {
    try withHost { host in
      for name in ["meshscale", "meshscaled"] { try executable(name, in: host.products, server: false) }
      let address = "https://mesh.example"
      let group = "mesh-users"
      try host.apply(.client(management: address, group: group))
      let data = try Data(contentsOf: host.root.appendingPathComponent(Plan.daemonFile))
      let object = try PropertyListSerialization.propertyList(from: data, format: nil)
      let plist = try #require(object as? [String: Any])
      let arguments = try #require(plist["ProgramArguments"] as? [String])
      let path = try #require(arguments.first)
      #expect(FileManager.default.isExecutableFile(atPath: host.root.path + path))
      let environment = try #require(plist["EnvironmentVariables"] as? [String: String])
      #expect(environment["MESH_MANAGEMENT"] == address)
      #expect(environment["MESH_SOCKET_GROUP"] == group)
      let paths = try String(contentsOf: host.root.appendingPathComponent("private/etc/paths.d/meshscale"), encoding: .utf8)
      let directory = try #require(paths.split(separator: "\n").first)
      #expect(FileManager.default.isExecutableFile(atPath: host.root.path + directory + "/meshscale"))
    }
  }

  @Test func failedPreflightNeverPublishesPartialRelease() throws {
    try withHost { host in
      let plan = try Plan.client(management: "https://mesh.example", group: "mesh")
      try executable("meshscale", in: host.products, server: false)
      #expect(throws: Failure.self) { try host.apply(plan) }
      let client = host.root.appendingPathComponent("Library/MeshScale/bin/meshscale")
      #expect(!FileManager.default.fileExists(atPath: client.path))
      try executable("meshscaled", in: host.products, server: true)
      #expect(throws: Failure.self) { try host.apply(plan) }
      #expect(!FileManager.default.fileExists(atPath: client.path))
      try FileManager.default.removeItem(at: host.root.appendingPathComponent("Library"))
      try executable("meshscaled", in: host.products, server: false)
      let redirected = host.products.appendingPathComponent("redirected")
      try FileManager.default.createDirectory(at: redirected, withIntermediateDirectories: false)
      try FileManager.default.createSymbolicLink(at: host.root.appendingPathComponent("Library"),
                                                withDestinationURL: redirected)
      #expect(throws: Failure.self) { try host.apply(plan) }
      #expect(try FileManager.default.contentsOfDirectory(atPath: redirected.path).isEmpty)
    }
  }

  @Test func rejectsUnsafeSettings() throws {
    for invalid in ["host\nX=bad", "mesh.example:9000", "[broken]", "foo/bar", "", "[::1]:8080"] {
      #expect(throws: Failure.self) { try Plan.advertisedHost(invalid) }
    }
    for invalid in ["https://user:pass@mesh.example", "http://remote.example", "https://a.example?token=bad", ""] {
      #expect(throws: Failure.self) { try Plan.origin(invalid) }
    }
    #expect(throws: Failure.self) { try Plan.server(publicHost: nil, authority: nil, configured: false) }
    #expect(throws: Failure.self) { try Plan.client(management: "https://mesh.example", group: "staff\nbad") }
  }

  @Test func failedServiceCheckStopsActivation() {
    let restarted = Mutex<[String]>([])
    let services = Services { _, arguments in
      if arguments.first == "restart", let service = arguments.last { restarted.withLock { $0.append(service) } }
      return arguments.first != "is-active"
    }
    #expect(throws: Failure.self) { try services.startServer() }
    #expect(restarted.withLock { $0.count } == 1)
  }

  @Test func installPlanBenchmark() throws {
    let duration = try ContinuousClock().measure {
      for index in 0..<10_000 {
        let plan = try Plan.server(publicHost: "host-\(index).example", authority: "https://authority.example", configured: false)
        guard !plan.entries.isEmpty else { throw Failure("No services planned.") }
      }
    }
    print("Validated 10,000 independent service installations in \(duration)")
  }
}
