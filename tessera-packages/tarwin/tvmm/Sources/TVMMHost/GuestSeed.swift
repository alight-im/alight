import Foundation

/// Assembles the NoCloud seed for a guest from its `--dir` contents:
/// `user-data` verbatim (a minimal `#cloud-config` when absent), `meta-data`
/// carrying instance-id, local-hostname, the IPAM address and the
/// `authorized_keys` lines as `public-keys`. cloud-init takes it from there —
/// SSH keys, hostname and first-boot scripts never need in-guest plumbing.
public func noCloudFiles(spec: RunSpec) throws -> [SeedEntry] {
  let dir = spec.directory
  let userData: Data
  let userDataPath = dir.appendingPathComponent("user-data")
  if FileManager.default.fileExists(atPath: userDataPath.path) {
    userData = try Data(contentsOf: userDataPath)
  } else {
    userData = Data("#cloud-config\n".utf8)
  }

  var meta = "instance-id: \(spec.instance)\nlocal-hostname: \(spec.instance)\n"
  if let ip = spec.ip { meta += "tcs-private-ip: \(ip)\n" }
  let keysPath = dir.appendingPathComponent("authorized_keys")
  if let data = try? Data(contentsOf: keysPath),
     let text = String(data: data, encoding: .utf8) {
    let keys = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    if !keys.isEmpty {
      meta += "public-keys:\n" + keys.map { "  - \($0)\n" }.joined()
    }
  }
  return [
    SeedEntry(name: "meta-data", data: Data(meta.utf8)),
    SeedEntry(name: "user-data", data: userData),
  ]
}
