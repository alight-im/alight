import Foundation
import KwiftLog
import KwiftLogShipping

/// `kwift-log-shipper` — the machine's log shipper (docs: Logging, Spool and
/// shipper). One per machine, separate from every producer.
///
///   KWIFTLOG_SPOOL        the spool root                       (required)
///   KWIFTLOG_ENDPOINT     the log service's ingest URL          (required)
///   KWIFTLOG_TOKEN_FILE   a file holding the bearer token       (optional)
///   KWIFTLOG_SPOOL_LIMIT  the root's byte limit                 (default 256 MiB)
///   KWIFTLOG_MACHINE      the machine name its own records carry (default: host name)
///   KWIFTLOG_REGION, KWIFTLOG_ENVIRONMENT, KWIFTLOG_RELEASE
let environment = ProcessInfo.processInfo.environment

guard let root = environment["KWIFTLOG_SPOOL"], !root.isEmpty,
  let endpoint = environment["KWIFTLOG_ENDPOINT"].flatMap(URL.init(string:))
else {
  TextLogBackend.writeStandardError("kwift-log-shipper: KWIFTLOG_SPOOL and KWIFTLOG_ENDPOINT are required")
  exit(2)
}

let source = LogSource(
  service: "kwift-log-shipper", release: environment["KWIFTLOG_RELEASE"], environment: environment["KWIFTLOG_ENVIRONMENT"],
  region: environment["KWIFTLOG_REGION"], machine: environment["KWIFTLOG_MACHINE"] ?? ProcessInfo.processInfo.hostName)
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

let configuration = LogSpoolShipper.Configuration(
  root: URL(fileURLWithPath: root, isDirectory: true), endpoint: endpoint,
  tokenFile: environment["KWIFTLOG_TOKEN_FILE"].map { URL(fileURLWithPath: $0) },
  spoolLimit: environment["KWIFTLOG_SPOOL_LIMIT"].flatMap(Int.init) ?? 256 << 20)
#log(.notice, "the shipper started", in: "kwiftlog.shipper") {
  "root" => root
  "endpoint" => endpoint
}
await LogSpoolShipper(configuration: configuration, spool: spool).run()
