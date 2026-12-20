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
  if let waiting = mirror["regeneration"], waiting != .null {
    print(
      "    regeneration\(waiting["dryRun"]?.boolean == true ? " dry run" : "") waiting, asked by "
        + "\(waiting["by"]?.string ?? "someone"): \(waiting["reason"]?.string ?? "")")
  }
}

/// `cairn mirror regenerate <repo> <id> --reason <text> [--history …] [--dry-run | --confirm]`:
/// asks the server to regenerate one mirror's whole history under its rule
/// file as it is now (`vcs/repos/{repo}/mirrors/{id}/regenerate`), then
/// waits for the server doing the mirror's work to report.
func mirrorCommand(api: ClientApi, _ arguments: Cli.Args, json: Bool) async throws {
  switch arguments.get(0) {
  case "regenerate":
    try await regenerateMirror(api: api, arguments, json: json)
  case let other?:
    throw usage("unknown mirror subcommand `\(other)`: regenerate")
  case nil:
    throw usage("mirror needs a subcommand: regenerate")
  }
}

/// How often the report is looked for while the server works.
private let regenerationPollInterval = Duration.seconds(2)

private func regenerateMirror(api: ClientApi, _ arguments: Cli.Args, json: Bool) async throws {
  let repo = try arg(arguments, 1, "repository")
  let mirrorId = try number(try arg(arguments, 2, "mirror id"), "mirror id")
  guard let reason = arguments.value("reason"), !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
    throw usage("regenerate needs --reason <text>: it is recorded with the forced push")
  }
  let dryRun = arguments.has("dry-run")
  let confirm = arguments.has("confirm")
  if dryRun && confirm {
    throw usage("--dry-run pushes nothing and --confirm replaces the branch; give one of them")
  }
  guard dryRun || confirm else {
    throw usage(
      "regenerate force-replaces the whole history of the mirror's remote branch; add --confirm, "
        + "or --dry-run to see what would change first")
  }
  var body: [String: JSONValue] = [
    "reason": .string(reason), "dryRun": .bool(dryRun), "confirm": .bool(confirm),
  ]
  if let history = arguments.value("history") {
    guard ["windowed", "backported"].contains(history) else {
      throw usage("--history is windowed or backported, not `\(history)`")
    }
    body["history"] = .string(history)
  }
  let base = "/repos/\(percentEncode(repo))/mirrors"
  let accepted = try await api.post("\(base)/\(mirrorId)/regenerate", body: .object(body))
  guard let requestedAt = accepted["mirror"]?["regeneration"]?["requestedAt"]?.unsignedInteger else {
    throw ClientError(
      "mirror \(mirrorId): the server accepted the regeneration but did not say when it was asked; "
        + "see `cairn mirrors \(repo)`")
  }
  stderr(
    "mirror \(mirrorId): \(dryRun ? "dry run" : "regeneration") requested; waiting for the mirror's server "
      + "(interrupting stops the waiting, not the regeneration)\n")
  while true {
    try await Task.sleep(for: regenerationPollInterval)
    let listing = try await api.get(base)
    guard let mirror = (listing["items"]?.array ?? []).first(where: { $0["id"]?.unsignedInteger == mirrorId }) else {
      throw ClientError("mirror \(mirrorId) is no longer listed in \(repo): it was removed while regenerating")
    }
    let waiting = mirror["regeneration"].map { $0 != .null } ?? false
    guard !waiting, let report = mirror["lastRegeneration"],
      report["request"]?["requestedAt"]?.unsignedInteger == requestedAt
    else { continue }
    if json { try printJson(report) }
    if report["outcome"]?.string == "failed" {
      throw ClientError(
        "mirror \(mirrorId): the regeneration failed: \(report["error"]?.string ?? "the server gave no reason")")
    }
    if !json { printRegeneration(report, mirrorId: mirrorId) }
    return
  }
}

/// A regeneration report: what happened, the heads, the commit counts and
/// the paths that lose versions.
private func printRegeneration(_ report: JSONValue, mirrorId: UInt64) {
  let outcome: String
  switch report["outcome"]?.string {
  case "planned": outcome = "dry run, nothing pushed"
  case "replaced": outcome = "branch replaced"
  case "extended": outcome = "branch fast-forwarded (its whole history was kept)"
  case "unchanged": outcome = "the branch already holds this history; nothing pushed"
  case let other: outcome = other ?? "no outcome reported"
  }
  print("mirror #\(mirrorId): \(outcome) (\(report["history"]?.string ?? "") history)")
  print("    old head \(report["oldHead"]?.string ?? "-") (\(shown(report["oldCommits"])) commits)")
  print(
    "    new head \(report["newHead"]?.string ?? "-") (\(shown(report["newCommits"])) commits, "
      + "through sequence \(shown(report["through"])))")
  print(
    "    \(shown(report["keptCommits"])) kept, \(shown(report["replacedCommits"])) replaced, "
      + "\(shown(report["writtenCommits"])) written")
  let paths = report["removedPaths"]?.array ?? []
  let total = report["removedPathCount"]?.unsignedInteger ?? UInt64(paths.count)
  print("    \(total) path\(total == 1 ? "" : "s") lose versions\(total > 0 ? ":" : "")")
  for path in paths {
    let remains = path["otherVersionsRemain"]?.boolean == true ? ", other versions stay" : ", gone from history"
    print("      \(path["path"]?.string ?? "") (\(shown(path["removedVersions"])) removed\(remains))")
  }
  if UInt64(paths.count) < total {
    print("      … and \(total - UInt64(paths.count)) more (--json lists the first \(paths.count))")
  }
}
