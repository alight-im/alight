import Foundation
import KwiftLog
import KwiftLogShipping

/// `kwift-log-shipper` — the machine's log shipper (docs: Logging, Spool and
/// shipper). One per machine, separate from every producer.
///
///   KWIFTLOG_SPOOL                the spool root                        (required)
///   KWIFTLOG_ENDPOINT             the log service's ingest URL           (required)
///   KWIFTLOG_CREDENTIAL_FILE      its own refreshing credential (Kten)
///   KWIFTLOG_REFRESH_URL          where the credential is refreshed
///   KWIFTLOG_ISSUE_URL            where a credential is asked for
///   KWIFTLOG_BOOTSTRAP_TOKEN_FILE the token allowed to ask for one
///   KWIFTLOG_TOKEN_FILE           a plain bearer token instead
///   KWIFTLOG_JOURNAL              1: read the machine's journal too
///   KWIFTLOG_JOURNAL_UNITS        units whose journal lines ship (comma-separated)
///   KWIFTLOG_SPOOL_LIMIT          the root's byte limit                 (default 256 MiB)
///   KWIFTLOG_MACHINE              the machine name its records carry    (default: host name)
///   KWIFTLOG_REGION, KWIFTLOG_ENVIRONMENT, KWIFTLOG_RELEASE
let environment = ProcessInfo.processInfo.environment

guard let root = environment["KWIFTLOG_SPOOL"], !root.isEmpty,
  let endpoint = environment["KWIFTLOG_ENDPOINT"].flatMap(URL.init(string:))
else {
  TextLogBackend.writeStandardError("kwift-log-shipper: KWIFTLOG_SPOOL and KWIFTLOG_ENDPOINT are required")
  exit(2)
}

let machine = environment["KWIFTLOG_MACHINE"] ?? ProcessInfo.processInfo.hostName
let source = LogSource(
  service: "kwift-log-shipper", release: environment["KWIFTLOG_RELEASE"], environment: environment["KWIFTLOG_ENVIRONMENT"],
  region: environment["KWIFTLOG_REGION"], machine: machine)
let spool: LogSpool
do {
  spool = try LogSpool.open(source: source, environment: environment)
  try LogCrashHandler.install(spool: spool)
} catch {
  TextLogBackend.writeStandardError("kwift-log-shipper: its own spool could not be opened: \(error)")
  exit(1)
}
LogRuntime.configure { configuration in
  configuration.backends = [TextLogBackend(), spool.backend]
}

func file(_ name: String) -> URL? {
  environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
}

let credentials = ShipperCredentials(configuration: .init(
  tokenFile: file("KWIFTLOG_TOKEN_FILE"), credentialFile: file("KWIFTLOG_CREDENTIAL_FILE"),
  refreshEndpoint: environment["KWIFTLOG_REFRESH_URL"].flatMap(URL.init(string:)),
  issueEndpoint: environment["KWIFTLOG_ISSUE_URL"].flatMap(URL.init(string:)),
  bootstrapTokenFile: file("KWIFTLOG_BOOTSTRAP_TOKEN_FILE"), machine: machine))

var journal: JournalSource.Configuration?
if environment["KWIFTLOG_JOURNAL"] == "1" {
  if let journalctl = JournalSource.locate(environment: environment) {
    journal = JournalSource.Configuration(
      journalctl: journalctl, cursorFile: spool.directory.appending(path: "journal.cursor"),
      lineUnits: (environment["KWIFTLOG_JOURNAL_UNITS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty },
      machine: machine)
  } else {
    #log(.error, "KWIFTLOG_JOURNAL is set but there is no journalctl on PATH", in: "kwiftlog.shipper")
  }
}

let configuration = LogSpoolShipper.Configuration(
  root: URL(fileURLWithPath: root, isDirectory: true), endpoint: endpoint, credentials: credentials, journal: journal,
  spoolLimit: environment["KWIFTLOG_SPOOL_LIMIT"].flatMap(Int.init) ?? 256 << 20)
#log(.notice, "the shipper started", in: "kwiftlog.shipper") {
  "root" => root
  "endpoint" => endpoint
  "journal" => journal != nil
}
await LogSpoolShipper(configuration: configuration, spool: spool).run()
