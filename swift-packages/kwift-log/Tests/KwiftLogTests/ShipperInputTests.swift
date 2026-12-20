import Foundation
import Kten
import KwiftLog
@testable import KwiftLogShipping
import Testing

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A credential service: issues and refreshes pairs, refusing a spent
/// refresh token.
actor FakeCredentialService {
  private(set) var issued = 0
  private(set) var refreshed = 0
  private var valid: Set<String> = []
  var lifetime: TimeInterval = 3_600

  func answer(_ request: URLRequest) throws -> (status: Int, body: Data) {
    let path = request.url?.path ?? ""
    if path.hasSuffix("issue") {
      guard request.value(forHTTPHeaderField: "authorization") == "Bearer bootstrap" else { return (403, Data()) }
      issued += 1
      return (201, try pair())
    }
    let body = try KtenDecoder().decode(ShipperRefreshRequest.self, from: request.httpBody ?? Data())
    guard valid.remove(body.refreshToken) != nil else { return (401, Data()) }
    refreshed += 1
    return (200, try pair())
  }

  func spendEverything() { valid = [] }

  private func pair() throws -> Data {
    let refresh = "r-\(UUID().uuidString)"
    valid.insert(refresh)
    return try KtenEncoder().encode(ShipperCredential(
      identity: "sa-agent-log-shipper-h1", accessToken: "a-\(UUID().uuidString)", accessExpiresAt: Date().addingTimeInterval(lifetime),
      refreshToken: refresh, refreshExpiresAt: Date().addingTimeInterval(30 * 86_400)))
  }
}

@Suite("shipper credentials")
struct ShipperCredentialTests {
  private func credentials(_ folder: TemporaryFolder, _ service: FakeCredentialService) throws -> ShipperCredentials {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let bootstrap = folder.url.appending(path: "bootstrap")
    try Data("bootstrap\n".utf8).write(to: bootstrap)
    return ShipperCredentials(configuration: .init(
      credentialFile: folder.url.appending(path: "credential"), refreshEndpoint: URL(string: "http://[::1]:1/refresh")!,
      issueEndpoint: URL(string: "http://[::1]:1/issue")!, bootstrapTokenFile: bootstrap, machine: "h1"
    )) { request in try await service.answer(request) }
  }

  @Test func aMissingCredentialIsIssuedAndKept() async throws {
    let folder = TemporaryFolder()
    let service = FakeCredentialService()
    let first = try await credentials(folder, service).bearer()
    let again = try await credentials(folder, service).bearer()

    #expect(first != nil)
    #expect(again == first)
    #expect(await service.issued == 1)
  }

  @Test func aCredentialNearItsExpiryIsRefreshedAndTheNewPairKept() async throws {
    let folder = TemporaryFolder()
    let service = FakeCredentialService()
    await service.setLifetime(60)
    let credentials = try credentials(folder, service)

    let first = try await credentials.bearer()
    let second = try await credentials.bearer()
    let stored = try KtenDecoder().decode(ShipperCredential.self, from: Data(contentsOf: folder.url.appending(path: "credential")))

    #expect(second != first)
    #expect(stored.accessToken == second)
    #expect(await service.refreshed == 1)
  }

  @Test func aRefusedChainStartsANewOne() async throws {
    let folder = TemporaryFolder()
    let service = FakeCredentialService()
    await service.setLifetime(60)
    let credentials = try credentials(folder, service)
    _ = try await credentials.bearer()
    await service.spendEverything()

    let renewed = try await credentials.bearer()

    #expect(renewed != nil)
    #expect(await service.issued == 2)
  }
}

extension FakeCredentialService {
  func setLifetime(_ seconds: TimeInterval) { lifetime = seconds }
}

@Suite("journal input")
struct JournalInputTests {
  private let source = JournalSource(configuration: .init(
    journalctl: URL(fileURLWithPath: "journalctl"), cursorFile: URL(fileURLWithPath: "journal.cursor"), lineUnits: ["cloudflared"],
    machine: "h1"))

  @Test func exportEntriesParseWithTextAndBinaryFields() {
    var data = Data("__CURSOR=c1\n__REALTIME_TIMESTAMP=1766000000000000\nMESSAGE=hello\n\n__CURSOR=c2\nMESSAGE\n".utf8)
    var length = UInt64(5).littleEndian
    data.append(Data(bytes: &length, count: 8))
    data.append(Data("a\nb c\n\n__CURSOR=c3\nMESSAGE=cut".utf8))

    let entries = JournalExport.entries(data)

    #expect(entries.map { $0["__CURSOR"] } == ["c1", "c2"])
    #expect(entries[1]["MESSAGE"] == "a\nb c")
  }

  @Test func aFailedExitAnOOMKillAndACoreDumpBecomeRecordsOfTheirUnit() throws {
    let entries: [[String: String]] = [
      ["__CURSOR": "1", "__REALTIME_TIMESTAMP": "1766000000000001", "_BOOT_ID": "b", "MESSAGE_ID": JournalSource.processExited,
       "UNIT": "meshscaled.service", "EXIT_CODE": "killed", "EXIT_STATUS": "SEGV"],
      ["__CURSOR": "2", "__REALTIME_TIMESTAMP": "1766000000000002", "_BOOT_ID": "b", "MESSAGE_ID": JournalSource.killedByOOM,
       "UNIT": "acshostd.service"],
      ["__CURSOR": "3", "__REALTIME_TIMESTAMP": "1766000000000003", "_BOOT_ID": "b", "MESSAGE_ID": JournalSource.coreDumped,
       "COREDUMP_UNIT": "meshscaled.service", "COREDUMP_SIGNAL": "11", "COREDUMP_EXE": "/opt/acs/bin/meshscaled"],
      ["__CURSOR": "4", "__REALTIME_TIMESTAMP": "1766000000000004", "_BOOT_ID": "b", "_SYSTEMD_UNIT": "cloudflared.service",
       "MESSAGE": "connection lost", "PRIORITY": "4"],
    ]

    let batches = source.batches(entries)
    let mesh = try #require(batches.first { $0.source.service == "meshscaled" })
    let agent = try #require(batches.first { $0.source.service == "acshostd" })
    let tunnel = try #require(batches.first { $0.source.service == "cloudflared" })

    #expect(mesh.records.map(\.kind) == [.exit, .crash])
    #expect(mesh.records.first?.event.level == .error)
    #expect(mesh.records.last?.event.fields.contains(LogField("signal_name", "SIGSEGV")) == true)
    #expect(agent.records.first?.event.fields.contains(LogField("oom", true)) == true)
    #expect(tunnel.records.first?.kind == .line)
    #expect(tunnel.records.first?.event.level == .warning)
    #expect(Set(batches.map(\.source.machine)) == ["h1"])
    #expect(mesh.records.allSatisfy { $0.incarnation == mesh.source.incarnation })
  }

  @Test func theReadAsksForExitsCrashesAndTheListedUnitsLines() {
    let arguments = source.arguments(after: "c9", now: Date())

    #expect(arguments.contains("--after-cursor=c9"))
    #expect(arguments.contains("MESSAGE_ID=\(JournalSource.processExited)"))
    #expect(arguments.contains("MESSAGE_ID=\(JournalSource.coreDumped)"))
    #expect(arguments.suffix(2) == ["+", "_SYSTEMD_UNIT=cloudflared.service"])
  }
}
