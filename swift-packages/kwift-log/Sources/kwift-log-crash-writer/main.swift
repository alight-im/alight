import Foundation
import KwiftLog

/// `kwift-log-crash-writer <spool folder> <events>` — opens a spool, installs
/// the crash handler, logs `events` events and then traps with a fatal
/// error, so the crash capture tests watch a real process die.
let arguments = CommandLine.arguments
guard arguments.count == 3, let count = Int(arguments[2]) else {
  TextLogBackend.writeStandardError("usage: kwift-log-crash-writer <spool folder> <events>")
  exit(2)
}
let spool = try LogSpool(
  directory: URL(fileURLWithPath: arguments[1], isDirectory: true), source: LogSource(service: "kwift-log-crash-writer"))
try LogCrashHandler.install(spool: spool)
LogRuntime.configure { configuration in
  configuration.backends = [spool.backend]
}
for index in 1...max(1, count) {
  #log(.info, "the crash writer wrote an event", in: "kwiftlog.crash-writer") { "index" => index }
}
fatalError("the crash writer was told to crash")
