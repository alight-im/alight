import CairnExternalFramework
import Foundation

/// `cairn mirrors <repo> [add <remote> | set <id> | sync <id> | remove <id>]`:
/// a repository's git mirrors, through `vcs/repos/{repo}/mirrors`.
func mirrorsCommand(api: ClientApi, _ arguments: Cli.Args, json: Bool) async throws {
  let repo = try arg(arguments, 0, "repository")
  let base = "/repos/\(percentEncode(repo))/mirrors"
  switch arguments.get(1) {
  case nil:
    let result = try await api.get(base)
    if json { return try printJson(result) }
    let items = result["items"]?.array ?? []
    if items.isEmpty { print("no mirrors") }
    for mirror in items { printMirror(mirror) }
  case "add":
    let remote = try arg(arguments, 2, "remote")
    var body: [String: JSONValue] = ["remote": .string(remote)]
    if let path = arguments.value("path") { body["path"] = .string(path) }
    if let branch = arguments.value("branch") { body["branch"] = .string(branch) }
    if let allowList = arguments.value("allow-list") { body["allowList"] = .string(allowList) }
    if let from = arguments.value("from") { body["from"] = .string(from) }
    if let history = arguments.value("history") { body["history"] = .string(history) }
    if let minutes = arguments.value("window-minutes") {
      body["windowMinutes"] = .number(Double(try number(minutes, "window minutes")))
    }
    if let pushAs = arguments.value("push-as") { body["pushAs"] = .string(pushAs) }
    let result = try await api.post(base, body: .object(body))
    if json { return try printJson(result) }
    if let mirror = result["mirror"] { printMirror(mirror) }
  case "set":
    let mirrorId = try number(try arg(arguments, 2, "mirror id"), "mirror id")
    var body: [String: JSONValue] = [:]
    if arguments.has("enable") && arguments.has("disable") {
      throw usage("--enable and --disable are opposites")
    }
    if arguments.has("enable") { body["enabled"] = .bool(true) }
    if arguments.has("disable") { body["enabled"] = .bool(false) }
    if let allowList = arguments.value("allow-list") { body["allowList"] = .string(allowList) }
    if arguments.has("whole") { body["allowList"] = .null }
    if let history = arguments.value("history") { body["history"] = .string(history) }
    if let minutes = arguments.value("window-minutes") {
      body["windowMinutes"] = .number(Double(try number(minutes, "window minutes")))
    }
    guard !body.isEmpty else {
      throw usage("set needs --enable, --disable, --allow-list, --whole, --history or --window-minutes")
    }
    let result = try await api.post("\(base)/\(mirrorId)", body: .object(body))
    if json { return try printJson(result) }
    if let mirror = result["mirror"] { printMirror(mirror) }
  case "sync":
    let mirrorId = try number(try arg(arguments, 2, "mirror id"), "mirror id")
    let result = try await api.post("\(base)/\(mirrorId)/sync", body: .object([:]))
    if json { return try printJson(result) }
    print("mirror \(mirrorId): sync queued")
  case "remove":
    let mirrorId = try number(try arg(arguments, 2, "mirror id"), "mirror id")
    let result = try await api.deleteApi("/vcs\(base)/\(mirrorId)")
    if json { return try printJson(result) }
    print("mirror \(mirrorId): removed")
  case let other?:
    throw usage("unknown mirrors subcommand `\(other)`: add, set, sync or remove")
  }
}

/// One mirror: its id, what it publishes and where, its state, and the
/// deploy key the remote needs.
private func printMirror(_ mirror: JSONValue) {
  let path = mirror["path"]?.string ?? ""
  let scope = path.isEmpty ? "whole repository" : path
  let filter = mirror["allowList"]?.string.map { "allow list \($0)" } ?? "everything"
  let enabled = mirror["enabled"] == .bool(true)
  print(
    "#\(shown(mirror["id"]))  \(mirror["remote"]?.string ?? "")@\(mirror["branch"]?.string ?? "main")  \(scope), \(filter)"
  )
  print(
    "    \(enabled ? "enabled" : "disabled"), \(mirror["status"]?.string ?? "idle"), synced to \(shown(mirror["synced"]))"
      + (mirror["error"]?.string.map { "  error: \($0)" } ?? ""))
  if let key = mirror["publicKey"]?.string {
    print("    deploy key (write access): \(key)")
  }
}
