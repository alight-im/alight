// `cairnd`: keeps every Cairn workspace mounted and answers the `cairn`
// command line — port of `client/src/bin/cairnd.rs`. Started on demand by
// `cairn`; runs until stopped.

import CairnExternalFramework
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if canImport(Darwin)
  import Darwin
#endif
#if canImport(Glibc)
  import Glibc
#endif

func stderr(_ text: String) {
  FileHandle.standardError.write(Data(text.utf8))
}

// One daemon per user: two `cairn` commands starting one at the same
// moment both get past the ping below, and the second could not take
// the workspaces the first already holds. The lock lasts as long as the
// process.
let home = ClientConfig.home()
do {
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
} catch {
  // Already there.
}
let lockPath = home.appendingPathComponent("daemon.lock").path
let lockDescriptor = open(lockPath, O_WRONLY | O_CREAT, 0o600)
guard lockDescriptor >= 0 else {
  stderr("cairnd: open \(lockPath): \(String(cString: strerror(errno)))\n")
  exit(1)
}
if flock(lockDescriptor, LOCK_EX | LOCK_NB) != 0 {
  if errno == EWOULDBLOCK {
    stderr("cairnd: already running\n")
    exit(0)
  }
  stderr("cairnd: lock \(lockPath): \(String(cString: strerror(errno)))\n")
  exit(1)
}

if let info = DaemonInfo.load(),
  let pingURL = URL(string: "http://127.0.0.1:\(info.port)/ping")
{
  var request = URLRequest(url: pingURL)
  request.httpMethod = "POST"
  request.setValue(info.secret, forHTTPHeaderField: "x-cairn-secret")
  request.setValue("application/json", forHTTPHeaderField: "Content-Type")
  request.httpBody = Data("{}".utf8)
  request.timeoutInterval = 5
  let running: Bool
  do {
    let (_, response) = try await URLSession.shared.data(for: request)
    running = (response as? HTTPURLResponse).map { (200 ... 299).contains($0.statusCode) }
      ?? false
  } catch {
    running = false
  }
  if running {
    stderr("cairnd: already running (pid \(info.pid))\n")
    exit(0)
  }
}

let daemon: Daemon
do {
  daemon = try Daemon()
} catch {
  stderr("cairnd: \(error)\n")
  exit(1)
}
// Listen first: reconnecting every workspace can take a while, and a
// `cairn` waiting on a daemon that is not answering yet would hang.
// Commands for a workspace still reconnecting wait for it in `find`.
Task {
  await daemon.restore()
}
do {
  try await daemon.serve()
} catch {
  stderr("cairnd: \(error)\n")
  exit(1)
}
