// `cairn`: the command line for Cairn — port of `client/src/bin/cairn.rs`.
//
// Workspaces are virtual folders kept by the `cairnd` daemon (started on
// demand): files appear at once and download when opened, and no history is
// ever stored locally. Review commands talk to the server directly.
//
// The grammar of every command (flags, `--help`, argument counts) lives in
// `CairnClient.Cli`; this file runs the commands. Results go to stdout,
// errors to stderr, and a failed command exits non-zero. Nothing prompts or
// pages.

import CairnExternalFramework
import Foundation
#if canImport(Darwin)
  import Darwin
#endif
#if canImport(Glibc)
  import Glibc
#endif

// The crate version the Rust binary prints (client/Cargo.toml).
let cairnVersion = "26.10.4"

func stderr(_ text: String) {
  FileHandle.standardError.write(Data(text.utf8))
}

func stdout(_ data: Data) {
  FileHandle.standardOutput.write(data)
}

func usage(_ message: String) -> UsageError {
  UsageError(message)
}

/// The text `eprintln!("cairn: {e:#}")` would carry: anyhow's alternate
/// Display joins the context chain; our errors already carry their text.
func errorText(_ error: any Error) -> String {
  if let error = error as? UsageError {
    return error.message
  }
  return String(describing: error)
}

/// A required positional argument; the parser has checked the minimum, but
/// commands with subcommands (`cluster add <id> <url>`) check their own.
func arg(_ arguments: Cli.Args, _ index: Int, _ what: String) throws -> String {
  guard let value = arguments.get(index) else {
    throw usage("missing \(what)")
  }
  return value
}

/// A sequence number or changeset request number, written `12` or `#12`.
func number(_ text: String, _ what: String) throws -> UInt64 {
  var text = text
  while text.hasPrefix("#") {
    text.removeFirst()
  }
  guard let parsed = UInt64(text) else {
    throw usage("\(what) must be a number, not `\(text)`")
  }
  return parsed
}

func seq(_ arguments: Cli.Args, _ flag: String) throws -> UInt64? {
  guard let value = arguments.value(flag) else { return nil }
  return try number(value, "--\(flag)")
}

func cwd() throws -> String {
  let path = FileManager.default.currentDirectoryPath
  guard !path.isEmpty else {
    throw ClientError("find the current folder")
  }
  return path
}

/// `cwd.join(path)` kept lexical, like Rust's `PathBuf::join` — `..` and
/// `.` stay in the string; the daemon normalizes.
func absolute(_ path: String) throws -> String {
  if path.hasPrefix("/") {
    return path
  }
  return try cwd() + "/" + path
}

func printJson(_ value: JSONValue) throws {
  print(try value.prettyPrinted())
}

/// `M`, `A` or `D` for a change reported by the daemon.
func changeMark(_ change: JSONValue) -> String {
  switch change["kind"]?.string {
  case "modified": return "M"
  case "added": return "A"
  default: return "D"
  }
}

/// `text` padded right to `width` — Rust `{:<width}` (never truncates).
func padRight(_ text: String, _ width: Int) -> String {
  text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

/// `text` padded left to `width` — Rust `{:>width}`.
func padLeft(_ text: String, _ width: Int) -> String {
  text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
}

/// A `?`-less `v["k"]` display — serde prints `null` for a missing field.
func shown(_ value: JSONValue?) -> String {
  value?.display ?? "null"
}

/// The strings of a JSON array member.
func strings(_ value: JSONValue?) -> [String] {
  value?.array?.compactMap(\.string) ?? []
}

// MARK: - dispatch

func run(_ raw: [String], deviceLogin: CairnCommand.DeviceLogin?) async throws {
  guard let first = raw.first else {
    print(Cli.overview(), terminator: "")
    return
  }
  switch first {
  case "--help", "-h":
    print(Cli.overview(), terminator: "")
    return
  case "help":
    guard let name = raw.dropFirst().first else {
      print(Cli.overview(), terminator: "")
      return
    }
    guard let spec = Cli.find(name) else {
      throw usage("unknown command `\(name)`")
    }
    print(Cli.help(spec), terminator: "")
    return
  case "--version", "-V", "version":
    print("cairn \(cairnVersion)")
    return
  default:
    break
  }
  guard let spec = Cli.find(first) else {
    let hint = Cli.commandHint(first).map { "\nhint: \($0)" } ?? ""
    throw usage("unknown command `\(first)`\(hint)\nRun `cairn --help` for the commands.")
  }
  let arguments: Cli.Args
  switch try Cli.parse(spec, Array(raw.dropFirst())) {
  case .help:
    print(Cli.help(spec), terminator: "")
    return
  case .run(let parsed):
    arguments = parsed
  }
  let command = spec.name
  switch command {
  case "offline":
    return try await offline(arguments)
  case "login":
    return try await login(arguments, deviceLogin: deviceLogin)
  case "daemon":
    switch arguments.positionalArguments().first {
    case nil:
      guard try DaemonProcessLock.acquire(home: ClientConfig.home()) else {
        stderr("cairnd: already running\n")
        return
      }
      let daemon = try Daemon()
      await daemon.restore()
      return try await daemon.serve()
    case "restart":
      let ping = try await Control.restartDaemon()
      if arguments.has("json") {
        print(try ping.prettyPrinted())
      } else {
        print(
          "restarted the workspace daemon: pid \(shown(ping["pid"])), server \(ping["server"]?.string ?? "unknown")")
      }
      return
    case let other?:
      throw usage("daemon: unknown subcommand `\(other)` (run it bare, or `restart`)")
    }
  case "hydrate":
    return try await hydrate(arguments)
  case "dedupe":
    return try dedupe(arguments)
  case "cache" where arguments.has("build-output"):
    return try await trimBuildOutput(arguments)
  case "cache":
    return try cache(arguments)
  default:
    break
  }

  // Workspace commands go through the daemon.
  switch command {
  case "checkout" where arguments.has("ours") || arguments.has("theirs"):
    if arguments.has("ours") && arguments.has("theirs") {
      throw usage("checkout: take --ours or --theirs, not both")
    }
    return try await takeSide(arguments)
  case "checkout", "mount":
    if arguments.positionalArguments().count != 2 {
      throw usage(
        "\(command): needs <repo> <folder>"
          + (command == "checkout" ? " (or --ours|--theirs <path>... to resolve conflicts)" : ""))
    }
    let full = arguments.has("dangerous-full-download")
    let keep = arguments.has("keep-downloaded")
    var fields: [String: JSONValue] = [
      "repo": .string(try arg(arguments, 0, "repository")),
      "root": .string(try absolute(arg(arguments, 1, "folder"))),
      "path": .string(arguments.value("path") ?? ""),
      "full": .bool(full),
      "keep_downloaded": .bool(keep),
      "fskit": .bool(arguments.has("fskit")),
    ]
    if let at = try seq(arguments, "at") {
      fields["at"] = .number(Double(at))
    }
    let result = try await Control.call("mount", .object(fields))
    print(
      "mounted \(result["repo"]?.string ?? "") at sequence \(shown(result["base"])) in \(result["root"]?.string ?? "")"
    )
    if let path = result["path"]?.string, !path.isEmpty {
      print("showing \(path) only")
    }
    if arguments.has("fskit") {
      print("every file is there and downloads when something reads it; nothing to fetch")
    } else if full {
      print(
        "every file is downloading in the background; `cairn status` shows how many are left")
    } else if keep {
      print("macOS downloads every file and keeps it downloaded")
    } else {
      print("files download when something opens them; `cairn fetch <path>` downloads what you need")
    }
    return
  case "pin":
    let result = try await Control.call(
      "pin",
      .object([
        "cwd": .string(try cwd()),
        "paths": .array(arguments.positionalArguments().map { .string($0) }),
        "remove": .bool(arguments.has("remove")),
      ]))
    let pinned = strings(result["pinned"])
    print(pinned.isEmpty ? "nothing is pinned" : "pinned: \(pinned.map { $0.isEmpty ? "/" : $0 }.joined(separator: ", "))")
    if let downloaded = result["downloaded"]?.unsignedInteger, downloaded > 0 {
      print("downloaded \(downloaded) files")
    }
    return
  case "convert":
    let toPlain = arguments.has("plain")
    guard toPlain != arguments.has("fskit") else {
      throw usage("convert: say --fskit or --plain")
    }
    let result = try await Control.call(
      "convert", .object(["cwd": .string(try cwd()), "to": .string(toPlain ? "plain" : "fskit")]))
    let root = result["root"]?.string ?? ""
    switch (toPlain, result["converted"]?.boolean == true) {
    case (false, true): print("\(root) is on the Cairn file system; every file reads on demand")
    case (false, false): print("\(root) already is on the Cairn file system")
    case (true, true): print("\(root) is a plain folder again")
    case (true, false): print("\(root) already is a plain folder")
    }
    return
  case "unmount":
    let result = try await Control.call(
      "unmount",
      .object(["root": .string(try absolute(arg(arguments, 0, "folder")))]))
    print("unmounted \(result["root"]?.string ?? ""); the folder can be deleted")
    return
  case "workspaces" where arguments.positionalArguments().first == "prune":
    var request: [String: JSONValue] = ["dry_run": .bool(arguments.has("dry-run"))]
    if let idle = arguments.value("idle") { request["idle"] = .number(try parseDuration(idle)) }
    let results = try await Control.call("prune", .object(request))
    if arguments.has("json") { return try printJson(results) }
    let list = results.array ?? []
    if list.isEmpty { print("no workspace has been idle that long") }
    let verb = arguments.has("dry-run") ? "would prune" : "pruned"
    for result in list {
      let root = result["root"]?.string ?? ""
      if result["pruned"]?.boolean == true {
        let freed = result["freed"]?.unsignedInteger.map { ", freed \(formatByteSize($0))" } ?? ""
        print("\(verb) \(root)\(arguments.has("dry-run") ? "" : freed); `cairn mount \(result["repo"]?.string ?? "") \(root)` brings it back")
      } else {
        print("kept \(root): \(result["reason"]?.string ?? "")")
      }
    }
    return
  case "workspaces" where !arguments.positionalArguments().isEmpty:
    throw usage("workspaces: unknown action `\(arguments.positionalArguments()[0])` (prune)")
  case "workspaces":
    let result = try await Control.call("workspaces", .object([:]))
    if arguments.has("json") {
      return try printJson(result)
    }
    let list = result.array ?? []
    if list.isEmpty {
      print("no workspaces; `cairn mount <repo> <folder>` makes one")
    }
    for workspace in list {
      let path = workspace["path"]?.string ?? ""
      print(
        "\(workspace["root"]?.string ?? "")  \(workspace["repo"]?.string ?? "") at \(shown(workspace["base"]))"
          + (path.isEmpty ? "" : ", showing \(path)")
          + (workspace["changeset"]?.unsignedInteger.map {
            ", changeset request #\($0)"
          } ?? "")
          + (workspace["keep_downloaded"]?.boolean == true ? ", kept downloaded" : ""))
      if let downloading = workspace["downloading"]?.unsignedInteger, downloading > 0 {
        print("    downloading \(downloading) file(s)")
      }
    }
    return
  case "status":
    let request: JSONValue = .object([
      "cwd": .string(try cwd()),
      "paths": .array(arguments.positionalArguments().map { .string($0) }),
    ])
    if arguments.has("json") {
      return try printJson(try await Control.call("status", request))
    }
    print(try await Control.callText("status-text", request), terminator: "")
    return
  case "diff":
    if arguments.has("name-only") || arguments.has("name-status") {
      let result = try await Control.call(
        "status",
        .object([
          "cwd": .string(try cwd()),
          "paths": .array(arguments.positionalArguments().map { .string($0) }),
        ]))
      for change in result["changes"]?.array ?? [] {
        let path = change["path"]?.string ?? ""
        if arguments.has("name-status") {
          print("\(changeMark(change))\t\(path)")
        } else {
          print(path)
        }
      }
      return
    }
    let result = try await Control.call(
      "diff",
      .object([
        "cwd": .string(try cwd()),
        "paths": .array(arguments.positionalArguments().map { .string($0) }),
      ]))
    print(result["diff"]?.string ?? "", terminator: "")
    return
  case "push":
    func flagId(_ name: String) throws -> UInt64? {
      guard let value = arguments.value(name) else { return nil }
      return try number(value, "--\(name)")
    }
    var paths = arguments.list("path")
    paths.append(contentsOf: arguments.positionalArguments())
    let result = try await Control.call(
      "push",
      .object([
        "cwd": .string(try cwd()),
        "title": arguments.value("message").map { .string($0) } ?? .null,
        "description": arguments.value("description").map { .string($0) } ?? .null,
        "new": .bool(arguments.has("new")),
        "to": try flagId("to").map { .number(Double($0)) } ?? .null,
        "on": try flagId("on").map { .number(Double($0)) } ?? .null,
        "paths": .array(paths.map { .string($0) }),
        "empty_ok": .bool(true),
      ]))
    if result["pushed"]?.boolean == false {
      print("nothing to push: no file differs from sequence \(shown(result["base"]))")
      return
    }
    let kept = result["kept"]?.unsignedInteger
      .flatMap { $0 > 0 ? ", \($0) kept from the previous revision" : nil } ?? ""
    print(
      "pushed revision \(shown(result["revision"])) of changeset request #\(shown(result["changeset"]))"
        + (result["parent"]?.unsignedInteger.map { ", on #\($0)" } ?? "")
        + " (\(shown(result["files"])) files on sequence \(shown(result["base"]))\(kept))"
        + (result["resolution"]?.boolean == true ? "; the resolution is in review" : ""))
    return
  case "keep-downloaded":
    let on: Bool
    switch arguments.get(0) {
    case .none, .some("on"):
      on = true
    case .some("off"):
      on = false
    case .some(let other):
      throw usage("keep-downloaded takes on or off, not `\(other)`")
    }
    let result = try await Control.call(
      "keep-downloaded",
      .object(["cwd": .string(try cwd()), "on": .bool(on)]))
    if on {
      print(
        "\(result["root"]?.string ?? ""): every file downloads and stays downloaded")
    } else {
      print(
        "\(result["root"]?.string ?? ""): files download when opened and macOS may evict them")
    }
    return
  case "sync":
    let json = arguments.has("json")
    let start = ContinuousClock.now
    let result = try await Control.call(
      "sync", .object([
        "cwd": .string(try cwd()), "theirs": .bool(arguments.has("theirs")), "operation": .string(UUID().uuidString),
        "abort": .bool(arguments.has("abort")), "status": .bool(arguments.has("status")), "json": .bool(json),
      ])) { phase in
        stderr("cairn: \(phase) (\(start.duration(to: .now).components.seconds)s elapsed)\n")
      }
    if !json {
      let resolved = strings(result["resolved"])
      if !resolved.isEmpty {
        print("accepted main for \(resolved.count) conflict(s)")
        for path in resolved.prefix(20) { print("  \(path)") }
        if resolved.count > 20 { print("  … and \(resolved.count - 20) more") }
      }
      if arguments.has("abort") {
        print("sync aborted: back at sequence \(shown(result["to"])), \(shown(result["restored"])) files restored")
      } else if result["from"] == result["to"] {
        print("already at main (\(shown(result["to"])))")
      } else {
        print(
          "synced from \(shown(result["from"])) to \(shown(result["to"])): \(shown(result["updated"])) files changed on main")
      }
    }
    let hydrateFiles = strings(result["hydrateFiles"])
    if !hydrateFiles.isEmpty {
      let alreadyHydrated = result["hydrated"]?.boolean ?? false
      let failed = alreadyHydrated ? [] : await fetch(hydrateFiles)
      if !json { print("downloaded \(hydrateFiles.count - failed.count) new or changed files in fetched folders") }
      if let first = failed.first {
        stderr("cairn: \(failed.count) files failed to download, first: \(first)\n")
      }
    }
    if json { try printJson(result) }
    else if let status = result["status"]?.string { print(status, terminator: "") }
    for move in result["moved"]?.array ?? [] where !json {
      let destinations = (move["to"]?.array ?? []).compactMap(\.string)
      print(
        "moved: \(move["path"]?.string ?? "") -> \(destinations.joined(separator: ", ")) (your edits carried over)")
    }
    let conflicts = result["conflicts"]?.array ?? []
    for conflict in conflicts where !json {
      print(
        "CONFLICT (\(conflictLabel(conflict))): \(conflict["path"]?.string ?? ""): \(conflict["remains"]?.string ?? "")"
      )
    }
    if !conflicts.isEmpty {
      throw ClientError(
        "sync left \(conflicts.count) conflict(s), written into the files: text has git's diff3 markers (main first, your change last), anything else its two sides as path~ours and path~theirs. Edit them away and `cairn push`; `cairn checkout --ours|--theirs <path>` takes one side; `cairn merge --abort` undoes the sync")
    }
    return
  case "add":
    if arguments.positionalArguments().isEmpty && !arguments.has("all") {
      throw usage(
        "add: name the paths to mark resolved, or use -A (Cairn has no staging area; this only marks conflicts resolved)")
    }
    return try await markResolved(arguments)
  case "resolve" where isTaskClaim(arguments):
    return try await claim(arguments)
  case "resolve":
    return try await markResolved(arguments)
  case "claim":
    return try await claim(arguments)
  case "conflicts":
    let result = try await Control.call(
      "conflicts",
      .object([
        "cwd": .string(try cwd()),
        "paths": .array(arguments.positionalArguments().map { .string($0) }),
      ]))
    if arguments.has("json") {
      return try printJson(result)
    }
    let list = result["conflicts"]?.array ?? []
    if list.isEmpty {
      print("no conflicts")
    }
    for conflict in list {
      print(
        "\(conflict["code"]?.string ?? "UU") \(conflict["path"]?.string ?? "")  (\(conflictLabel(conflict)))"
      )
    }
    return
  case "show" where arguments.positionalArguments().count == 1:
    return try await showStage(arguments)
  case "fetch":
    if arguments.positionalArguments().isEmpty && !arguments.has("all") {
      throw usage(
        "fetch: name the file or folder paths to download (for example `cairn fetch Sources/Package.swift`), or pass --all for the whole workspace")
    }
    if !arguments.positionalArguments().isEmpty && arguments.has("all") {
      throw usage("fetch: pass paths or --all, not both")
    }
    let result = try await Control.call(
      "files",
      .object([
        "cwd": .string(try cwd()),
        "paths": .array(arguments.positionalArguments().map { .string($0) }),
        "all": .bool(arguments.has("all")),
      ]))
    let files = strings(result["files"])
    let hydrated: Bool
    if case .bool(let answer)? = result["hydrated"] {
      hydrated = answer
    } else {
      hydrated = false
    }
    let failed = hydrated ? [] : await fetch(files)
    print("\(files.count - failed.count) files on disk")
    if let first = failed.first {
      throw ClientError("\(failed.count) files failed, first: \(first)")
    }
    return
  default:
    break
  }

  // Follow the machine's config in long-running commands (`agent` above all)
  // and give every command the chance to rotate an expiring CLI credential;
  // a user who never mounts a workspace has no daemon doing it for them.
  let api = try ClientApi(following: FollowedConfig())
  switch command {
  case "transport":
    return try await transport(api: api, arguments)
  case "agent":
    return try await runAgent(api: api, arguments)
  case "cluster":
    return try await cluster(api: api, arguments)
  case "account":
    return try await account(api: api, arguments)
  default:
    break
  }
  let json = arguments.has("json")
  switch command {
  case "stats":
    try await statisticsCommand(api: api, arguments, json: json)
  case "refusals":
    let result = try await RepositoryRefusals(arguments: arguments).execute(using: api)
    if json { return try printJson(result) }
    let patterns = result["items"]?.array ?? []
    if patterns.isEmpty { print("no refusal patterns") }
    for pattern in patterns {
      if let value = pattern.string { print(value) }
    }
  case "repos":
    let result = try await api.get("/repos")
    if json {
      return try printJson(result)
    }
    for repository in result["items"]?.array ?? [] {
      print(
        "\(padRight(repository["name"]?.string ?? "", 24)) main \(shown(repository["main"]))"
      )
    }
  case "create":
    let result = try await api.post(
      "/repos", body: .object(["name": .string(try arg(arguments, 0, "repository"))]))
    print("created \(result["repo"]?["name"]?.string ?? "")")
  case "log":
    let limit: UInt32
    if let text = arguments.value("limit") {
      guard let parsed = UInt32(text) else {
        throw usage("--limit must be a number, not `\(text)`")
      }
      limit = parsed
    } else {
      limit = 20
    }
    let result = try await api.get(
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/history?limit=\(limit)")
    if json {
      return try printJson(result)
    }
    for entry in result["items"]?.array ?? [] {
      print(
        "\(padLeft(shown(entry["sequence"]), 6))  #\(padRight(String(entry["changeset"]?.unsignedInteger ?? 0), 5)) \(padRight(entry["landing"]?.string ?? "", 9)) \(padRight(entry["author"]?.string ?? "", 12)) \(entry["title"]?.string ?? "")"
      )
    }
  case "rebase":
    let repo = try arg(arguments, 0, "repository")
    let id = try number(arg(arguments, 1, "id"), "id")
    let result = try await api.post(
      "/repos/\(percentEncode(repo))/changesets/\(id)/rebase", body: .object([:]))
    if json { return try printJson(result) }
    if let revision = result["revision"], revision != .null {
      print("rebased #\(id) onto \(shown(result["onto"])): revision \(shown(revision["number"])) is in review")
      return
    }
    let conflicts = result["conflicts"]?.array ?? []
    if conflicts.isEmpty {
      print("#\(id) is already built on main (\(shown(result["onto"])))")
      return
    }
    for conflict in conflicts {
      print("CONFLICT (\(conflict["kind"]?.string ?? "")): \(conflict["path"]?.string ?? "")")
      if let marked = conflict["merged"]?.string {
        let text = String(decoding: try await api.blob(marked), as: UTF8.self)
        print(text.split(separator: "\n", omittingEmptySubsequences: false)
          .map { "    \($0)" }.joined(separator: "\n"))
      }
    }
    throw ClientError(
      "#\(id) does not merge onto main \(shown(result["onto"])): sync its workspace (or `cairn claim` its task), edit the markers away and push")
  case "revert", "reapply", "cherry-pick":
    try await revertOrReapply(
      api: api, arguments: arguments, direction: command == "revert" ? "revert" : "reapply",
      json: json)
  case "entry", "show":
    let sequence = try number(arg(arguments, 1, "sequence"), "sequence")
    let result = try await api.get(
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/history/\(sequence)")
    if json {
      return try printJson(result)
    }
    let entry = result["entry"]
    print(
      "sequence \(shown(entry?["sequence"]))  changeset request #\(shown(entry?["changeset"])) revision \(shown(entry?["revision"]))"
    )
    print(
      "landed \(entry?["landing"]?.string ?? "")  (authored on \(shown(entry?["authoredOn"])), base \(shown(entry?["base"])))"
    )
    print(
      "\(entry?["title"]?.string ?? "")  by \(entry?["author"]?.string ?? "")  approved by \(shown(entry?["approvers"]))"
    )
    for change in result["changes"]?.array ?? [] {
      let mark: String
      if change["before"]?.isNull ?? true {
        mark = "A"
      } else if change["after"]?.isNull ?? true {
        mark = "D"
      } else {
        mark = "M"
      }
      print("  \(mark) \(change["path"]?.string ?? "")")
    }
    for relation in result["revertedBy"]?.array ?? [] {
      let kind = relation["kind"]?.string == "reapply" ? "applied again" : "reverted"
      print(
        "\(kind) by #\(shown(relation["changeset"])) (\(relation["state"]?.string ?? "")): \(relation["title"]?.string ?? "")")
    }
  case "ls":
    var query =
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/tree?path=\(percentEncode(arguments.get(1) ?? ""))"
    if let at = try seq(arguments, "at") {
      query += "&at=\(at)"
    }
    let result = try await api.get(query)
    if json {
      return try printJson(result)
    }
    for entry in result["entries"]?.array ?? [] {
      let name = entry["name"]?.string ?? ""
      if entry["kind"]?.string == "dir" {
        print("\(name)/")
      } else {
        print("\(padRight(name, 40)) \(padLeft(String(entry["size"]?.unsignedInteger ?? 0), 10))")
      }
    }
  case "cat":
    var query =
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/file?path=\(percentEncode(try arg(arguments, 1, "path")))"
    if let at = try seq(arguments, "at") {
      query += "&at=\(at)"
    }
    stdout(try await api.bytes(query))
  case "import":
    guard let title = arguments.value("message") else {
      throw usage("import needs -m <title>")
    }
    try await runImport(
      api: api, repo: arg(arguments, 0, "repository"),
      folder: URL(fileURLWithPath: try arg(arguments, 1, "folder")), title: title,
      paths: arguments.list("path"))
  case "releases":
    let result = try await api.get(
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/releases")
    if json {
      return try printJson(result)
    }
    for release in result["items"]?.array ?? [] {
      let files = (release["assets"]?.array ?? []).compactMap { $0["name"]?.string }
      print(
        "\(padRight(release["tag"]?.string ?? "", 24)) sequence \(padRight(shown(release["sequence"]), 6)) \(release["title"]?.string ?? "")  [\(files.joined(separator: ", "))]"
      )
    }
  case "mirrors":
    try await mirrorsCommand(api: api, arguments, json: json)
  case "mirror":
    try await mirrorCommand(api: api, arguments, json: json)
  case "release":
    try await release(api: api, arguments)
  case "download":
    let repo = try arg(arguments, 0, "repository")
    let tag = try arg(arguments, 1, "tag")
    let file = try arg(arguments, 2, "file")
    let bytes = try await api.bytes(
      "/repos/\(percentEncode(repo))/releases/\(percentEncode(tag))/assets/\(percentEncode(file))")
    let out = arguments.value("out") ?? file
    try bytes.write(to: URL(fileURLWithPath: out))
    #if canImport(Darwin) || canImport(Glibc)
      if !file.contains(".") {
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: out)
      }
    #endif
    print("\(out) (\(bytes.count) bytes)")
  case "changesets":
    let state = arguments.value("state") ?? "open"
    guard [
      "open", "review", "queued", "waiting", "blocked", "conflicted", "landed", "abandoned", "all",
    ].contains(state)
    else {
      throw usage(
        "--state must be open, review, queued, waiting, blocked, conflicted, landed, abandoned or all, not `\(state)`")
    }
    // Requests in play come a page at a time from the server's index of
    // active changesets, oldest first: list them all. History states come
    // newest first; one page of those is what a terminal can show.
    let listPath = "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/changesets?state=\(state)&limit=500"
    let inPlay = ["open", "review", "queued", "waiting", "blocked", "conflicted"].contains(state)
    var listed: [JSONValue] = []
    var cursor: UInt64? = nil
    repeat {
      let result = try await api.get(listPath + (cursor.map { "&after=\($0)" } ?? ""))
      listed += result["items"]?.array ?? []
      cursor = inPlay ? result["next"]?.unsignedInteger : nil
    } while cursor != nil
    let items = listed.filter { changeset in
      state != "open"
        || !(changeset["state"]?.string == "landed"
          || changeset["state"]?.string == "abandoned")
    }
    if json {
      return try printJson(.object(["items": .array(items)]))
    }
    for changeset in items {
      let approval = changeset["approval"]?["paths"]?.unsignedInteger
        .map { "\(shown(changeset["approval"]?["covered"]))/\($0)" }
        ?? ""
      // A queued request its base holds back says so: `waiting` or
      // `blocked` in the state column, and what it waits on after the
      // title (`waiting on #12 (in review)`).
      let queue = changeset["queue"]
      let held = queue?["label"]?.string
      let stateColumn = held != nil ? (queue?["standing"]?.string ?? "") : (changeset["stateLabel"]?.string ?? "")
      print(
        "#\(padRight(shown(changeset["id"]), 5)) \(padRight(stateColumn, 11)) r\(padRight(shown(changeset["revisions"]), 3)) \(padRight(approval, 6)) \(padRight(changeset["author"]?.string ?? "", 12)) \(changeset["title"]?.string ?? "")\(held.map { "  [\($0)]" } ?? "")"
      )
    }
  case "review":
    try await review(
      api: api, repo: arg(arguments, 0, "repository"),
      changesetId: number(arg(arguments, 1, "changeset request"), "changeset request"),
      json: json)
  case "comment":
    let line: UInt32? = try arguments.value("line").map { text in
      guard let parsed = UInt32(text) else {
        throw usage("--line takes a number")
      }
      return parsed
    }
    let changesetId = try number(arg(arguments, 1, "changeset request"), "changeset request")
    let result = try await api.post(
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/changesets/\(changesetId)/comments",
      body: .object([
        "body": .string(try arg(arguments, 2, "text")),
        "path": arguments.value("path").map { .string($0) } ?? .null,
        "line": line.map { .number(Double($0)) } ?? .null,
      ]))
    print("comment \(shown(result["comment"]?["id"]))")
  case "approve":
    let repo = try arg(arguments, 0, "repository")
    let changesetId = try number(arg(arguments, 1, "changeset request"), "changeset request")
    let result = try await api.post(
      "/repos/\(percentEncode(repo))/changesets/\(changesetId)/approve",
      body: .object([
        "paths": .array(arguments.list("path").map { .string($0) })
      ]))
    if json { return try printJson(result) }
    print(try Cli.approvalReport(result))
  case "abandon":
    let changesetId = try number(arg(arguments, 1, "changeset request"), "changeset request")
    let result = try await api.post(
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/changesets/\(changesetId)/abandon",
      body: .object([:]))
    print("abandoned #\(shown(result["changeset"]?["id"]))")
  case "tasks":
    let state = arguments.value("state") ?? "open"
    guard ["open", "all"].contains(state) else {
      throw usage("--state must be open or all, not `\(state)`")
    }
    let result = try await api.get(
      "/repos/\(percentEncode(try arg(arguments, 0, "repository")))/tasks?state=\(state)")
    if json {
      return try printJson(result)
    }
    for task in result["items"]?.array ?? [] {
      let files = (task["conflicts"]?.array ?? []).compactMap { $0["path"]?.string }
      print(
        "task \(padRight(shown(task["id"]), 4)) changeset request #\(padRight(shown(task["changeset"]), 5)) \(padRight(task["state"]?.string ?? "", 8)) main \(shown(task["main"])) : \(files.joined(separator: ", "))"
      )
    }
  default:
    throw ClientError("`\(command)` is listed but not implemented")
  }
}

// MARK: - workspace helpers

/// `cairn resolve <repo> <task> <folder>`: the older spelling of `claim`.
func isTaskClaim(_ arguments: Cli.Args) -> Bool {
  arguments.positionalArguments().count == 3
    && arguments.get(1).flatMap { UInt64($0) } != nil
}

/// Mounts main with a conflict task's revision replayed onto it.
func claim(_ arguments: Cli.Args) async throws {
  guard arguments.positionalArguments().count == 3 else {
    throw usage("claim: needs <repo> <task> <folder>")
  }
  let task = try number(arg(arguments, 1, "task"), "task")
  let result = try await Control.call(
    "resolve",
    .object([
      "repo": .string(try arg(arguments, 0, "repository")),
      "task": .number(Double(task)),
      "root": .string(try absolute(arg(arguments, 2, "folder"))),
      "path": .string(arguments.value("path") ?? ""),
    ]))
  print(
    "task \(shown(result["task"])): changeset request #\(shown(result["changeset"])) revision \(shown(result["revision"])) replayed onto main \(shown(result["base"])) in \(result["root"]?.string ?? "")"
  )
  let marked = result["marked"]?.array ?? []
  if marked.isEmpty {
    print("everything merged cleanly; `cairn push` sends the resolution")
  } else {
    print(
      "conflicts (the files keep the request's version; `cairn status` lists them; resolve with `cairn add` or `cairn checkout --ours|--theirs`, then `cairn push`):")
    for entry in marked {
      print("  \(entry.string ?? "")")
    }
  }
}

/// `cairn add` and `cairn resolve <path>`: the files as they are are the
/// resolution.
func markResolved(_ arguments: Cli.Args) async throws {
  let result = try await Control.call(
    "add",
    .object([
      "cwd": .string(try cwd()),
      "paths": .array(arguments.positionalArguments().map { .string($0) }),
    ]))
  for path in result["resolved"]?.array ?? [] {
    print("resolved \(path.string ?? "")")
  }
}

/// `cairn checkout --ours|--theirs <path>...`.
func takeSide(_ arguments: Cli.Args) async throws {
  let theirs = arguments.has("theirs")
  let result = try await Control.call(
    "checkout-side",
    .object([
      "cwd": .string(try cwd()),
      "paths": .array(arguments.positionalArguments().map { .string($0) }),
      "theirs": .bool(theirs),
    ]))
  for path in result["resolved"]?.array ?? [] {
    print("took \(theirs ? "theirs" : "ours") for \(path.string ?? "")")
  }
}

/// `cairn show :N:<path>`: the base (1), ours (2) or theirs (3) of a
/// conflicted file.
func showStage(_ arguments: Cli.Args) async throws {
  let spec = try arg(arguments, 0, "`:N:<path>`")
  let parts = spec.dropFirst(spec.hasPrefix(":") ? 1 : 0).split(
    separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
  let stage: UInt8? =
    spec.hasPrefix(":") && parts.count == 2
    ? UInt8(String(parts[0])).flatMap { (1 ... 3).contains($0) ? $0 : nil }
    : nil
  guard let stage, parts.count == 2 else {
    throw usage(
      "show: `\(spec)` is not :1:<path>, :2:<path> or :3:<path> (or give <repo> <sequence>)")
  }
  let path = String(parts[1])
  let result = try await Control.call(
    "stage",
    .object([
      "cwd": .string(try cwd()),
      "path": .string(path),
      "stage": .number(Double(stage)),
    ]))
  guard let blob = result["blob"]?.string else {
    let reasons = [
      "",
      "it did not exist in the base",
      "this workspace deleted it",
      "main deleted it",
    ]
    throw ClientError("\(path) has no version at stage \(stage) (\(reasons[Int(stage)]))")
  }
  stdout(try await ClientApi(config: ClientConfig.load()).blob(blob))
}

/// Touches every file so the platform downloads it (the daemon serves the
/// data). One byte is enough to start a provider's materialization; reading
/// the whole file back would double the I/O of every large download. Returns
/// what could not be read, one line each. Eight readers, as the Rust
/// version's threads.
func fetch(_ files: [String]) async -> [String] {
  let workerCount = min(8, files.count)
  guard workerCount > 0 else { return [] }
  return await withTaskGroup(of: [String].self) { group in
    for worker in 0 ..< workerCount {
      group.addTask {
        var failed: [String] = []
        var index = worker
        while index < files.count {
          let path = files[index]
          let descriptor = open(path, O_RDONLY)
          if descriptor < 0 {
            failed.append("\(path): \(String(cString: strerror(errno)))")
          } else {
            var byte: UInt8 = 0
            let result = read(descriptor, &byte, 1)
            let failure = errno
            close(descriptor)
            if result < 0 {
              failed.append("\(path): \(String(cString: strerror(failure)))")
            }
          }
          index += workerCount
        }
        return failed
      }
    }
    var all: [String] = []
    for await failed in group {
      all.append(contentsOf: failed)
    }
    return all
  }
}

// MARK: - accounts and servers

func login(_ arguments: Cli.Args, deviceLogin: CairnCommand.DeviceLogin?) async throws {
  let account = arguments.value("account")
  if account != nil && (!arguments.has("alight") || deviceLogin == nil) {
    throw usage("--account requires --alight and a device account provider")
  }
  if arguments.has("browser") || arguments.has("alight") {
    let server = arguments.get(0) ?? ClientConfig.load().server
    if arguments.has("alight"), let deviceLogin {
      try await deviceLogin(server, account)
      print("signed in with Alight Account")
      return
    }
    return try await BrowserLogin.login(server: server, alight: arguments.has("alight"))
  }
  let config = try await TokenLogin.signIn(
    server: try arg(arguments, 0, "server"), token: try arg(arguments, 1, "token"))
  print("signed in to \(config.server)")
}

func account(api: ClientApi, _ arguments: Cli.Args) async throws {
  guard try arg(arguments, 0, "`add`") == "add" else {
    throw usage(
      "account: unknown subcommand; use `cairn account add <name> [--role member|agent]`")
  }
  let role = arguments.value("role") ?? "member"
  let result = try await api.postApi(
    "/accounts",
    body: .object([
      "username": .string(try arg(arguments, 1, "name")),
      "role": .string(role),
    ]))
  print(
    "created \(result["username"]?.string ?? "") (\(result["role"]?.string ?? "")). Its token, shown once:")
  print(result["token"]?.string ?? "")
}

func cluster(api: ClientApi, _ arguments: Cli.Args) async throws {
  func members(_ value: JSONValue) -> String {
    (value["members"]?.array ?? [])
      .compactMap { $0["id"]?.string }
      .joined(separator: ", ")
  }
  switch try arg(arguments, 0, "status, add or remove") {
  case "status":
    let status = try await api.getApi("/cluster/status")
    if arguments.has("json") {
      return try printJson(status)
    }
    print(
      "term \(shown(status["term"]))  leader \(status["leader"]?.string ?? "none")  committed \(shown(status["commit"]))"
    )
    for member in status["members"]?.array ?? [] {
      print(
        "  \(padRight(member["id"]?.string ?? "", 8)) \(padRight(member["address"]?.string ?? "", 32))\(member["live"]?.boolean == true ? "up" : "not heard from")\(member["matched"]?.unsignedInteger.map { ", holds \($0)" } ?? "")"
      )
    }
  case "add":
    let result = try await api.postApi(
      "/cluster/members",
      body: .object([
        "id": .string(try arg(arguments, 1, "id")),
        "address": .string(try arg(arguments, 2, "url")),
      ]))
    print("added; the group is now \(members(result))")
  case "remove":
    let result = try await api.deleteApi(
      "/cluster/members/\(percentEncode(try arg(arguments, 1, "id")))")
    print("removed; the group is now \(members(result))")
  case let other:
    throw usage("cluster: unknown subcommand `\(other)`; use status, add or remove")
  }
}

func runAgent(api: ClientApi, _ arguments: Cli.Args) async throws {
  let interval: UInt64
  if let text = arguments.value("interval") {
    guard let parsed = UInt64(text) else {
      throw usage("--interval takes a number of seconds, not `\(text)`")
    }
    interval = parsed
  } else {
    interval = 30
  }
  let options = Agent.Options(
    repo: try arg(arguments, 0, "repository"),
    command: arguments.value("command"),
    once: arguments.has("once"),
    interval: .seconds(interval),
    prefix: arguments.value("path") ?? "",
    work: arguments.value("work").map { URL(fileURLWithPath: $0) }
      ?? ClientConfig.home().appendingPathComponent("agent-work"))
  try await Agent.run(api: api, options: options)
}

// MARK: - offline exchange

func offline(_ arguments: Cli.Args) async throws {
  switch try arg(arguments, 0, "unpack or patch") {
  case "unpack":
    print(try Offline.unpack(
      archive: URL(fileURLWithPath: try arg(arguments, 1, "archive")),
      to: URL(fileURLWithPath: try arg(arguments, 2, "directory"))))
  case "patch":
    print(try Offline.patch(
      root: URL(fileURLWithPath: try arg(arguments, 1, "directory")),
      to: URL(fileURLWithPath: try arg(arguments, 2, "output archive")),
      title: arguments.value("message") ?? "",
      description: arguments.value("description") ?? ""))
  case let other:
    throw usage("offline: unknown subcommand `\(other)`; use unpack or patch")
  }
}

func transport(api: ClientApi, _ arguments: Cli.Args) async throws {
  switch try arg(arguments, 0, "export or submit") {
  case "export":
    let out = URL(fileURLWithPath: try arg(arguments, 2, "output archive"))
    try await Offline.download(
      api: api, repo: arg(arguments, 1, "repository"),
      from: try seq(arguments, "from"), to: try seq(arguments, "at"),
      out: out)
    print("archive saved to \(out.path(percentEncoded: false))")
  case "submit":
    let response = try await Offline.submit(
      api: api, repo: arg(arguments, 1, "repository"),
      archive: URL(fileURLWithPath: try arg(arguments, 2, "patch archive")))
    print(
      "changeset #\(response["changeset"]?.unsignedInteger.map(String.init) ?? "null") revision \(response["revision"]?.unsignedInteger.map(String.init) ?? "null") is in Relic review")
  case let other:
    throw usage("transport: unknown subcommand `\(other)`; use export or submit")
  }
}

// MARK: - File Provider commands

/// The File Provider workspace containing the current directory (the
/// deepest non-`--dangerous-full-download` mount whose root is a path-component prefix of it).
func fileProviderWorkspace(_ what: String) throws -> WorkspaceState {
  let current = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .pathComponents
  let candidates = LocalStore().loadWorkspaces().filter { state in
    !state.full && current.starts(with: state.rootURL.pathComponents)
  }
  guard let state = candidates.max(by: {
    $0.rootURL.pathComponents.count < $1.rootURL.pathComponents.count
  })
  else {
    throw ClientError("run `cairn \(what)` inside a macOS File Provider workspace")
  }
  return state
}

func hydrate(_ arguments: Cli.Args) async throws {
  let state = try fileProviderWorkspace("hydrate")
  let relative = try arg(arguments, 0, "repository-relative path")
  // Rust `Path::components` drops empty segments; what stays must all be
  // Normal (no `.`, `..`, root or prefix).
  let pieces = relative.split(separator: "/", omittingEmptySubsequences: true)
  let safe =
    !relative.hasPrefix("/")
    && pieces.allSatisfy { $0 != "." && $0 != ".." }
  guard safe else {
    throw ClientError("path must be a safe repository-relative path")
  }
  // File Provider answers `requestDownload` for one item; under the plain
  // backing the daemon's `files` hydrates the same paths before it lists
  // them, which is what the caller wants.
  let result = try await Control.call(
    "files",
    .object([
      "cwd": .string(state.root),
      "paths": .array([.string(relative)]),
    ]))
  let count = result["files"]?.array?.count ?? 0
  print("\(count) file(s) under \(relative) downloaded")
}

func dedupe(_ arguments: Cli.Args) throws {
  #if canImport(Darwin)
    let state = try fileProviderWorkspace("dedupe")
    let paths = arguments.list("path")
    let minAge: UInt64
    if let text = arguments.value("min-age") {
      guard let parsed = UInt64(text) else {
        throw usage("--min-age must be a number of seconds")
      }
      minAge = parsed
    } else {
      minAge = 3600
    }
    let apply = arguments.has("apply")
    let stats = try dedupeWorkspace(
      visible: state.rootURL, shadow: state.filesRootURL, paths: paths,
      minAgeSeconds: minAge, apply: apply)
    print(
      "\(state.root): \(stats.matched) matching files, \(String(format: "%.2f", Double(stats.bytes) / (1024.0 * 1024.0 * 1024.0))) GiB \(apply ? "shared with APFS clones" : "potentially shareable (--apply to reclaim)")"
    )
    print("scanned \(stats.scanned) matching-size candidates; reclaimed \(stats.shared) files")
  #else
    throw ClientError("`cairn dedupe` is for macOS File Provider workspaces")
  #endif
}

// MARK: - the machine cache

/// `cairn cache`: report, `trim`, or `limit` — local, no daemon needed. A
/// trim is safe beside a running daemon: blobs go only under an exclusive
/// lock, and every removal is of a file a download recreates.
func cache(_ arguments: Cli.Args) throws {
  let store = LocalStore()
  var policy = CachePolicy.load(from: store)
  let words = arguments.positionalArguments()
  switch words.first {
  case nil:
    let machine = MachineCache(store: store, policy: policy)
    let survey = machine.survey()
    let plan = machine.plan(survey, workspaces: store.loadWorkspaces())
    printCacheReport(survey, plan, policy: policy)
  case "trim":
    if words.count > 1 { throw usage("cache trim: takes no arguments; --limit SIZE sets the limit") }
    if let limit = arguments.value("limit") {
      policy.blobLimit = try parseByteSize(limit)
    }
    let machine = MachineCache(store: store, policy: policy)
    let plan = machine.plan(machine.survey(), workspaces: store.loadWorkspaces())
    if arguments.has("dry-run") {
      print(
        "would remove \(plan.evictedBlobs.count) blobs (\(formatByteSize(plan.evictedBytes))), \(plan.removedSnapshots.count) snapshot lists (\(formatByteSize(plan.snapshotBytes))), \(plan.removedTreeListings.count) folder listings (\(formatByteSize(plan.treeListingBytes))) and \(plan.removedStrayFiles.count) stray files (\(formatByteSize(plan.strayBytes)))"
      )
      return
    }
    let outcome = machine.trim(plan)
    print(
      "freed \(formatByteSize(outcome.freedBytes)): \(outcome.evictedBlobs) blobs, \(outcome.removedSnapshots) snapshot lists, \(outcome.removedTreeListings) folder listings, \(outcome.removedStrayFiles) stray files"
    )
    if outcome.blobsInUse > 0 {
      print("kept \(outcome.blobsInUse) blobs that are open")
    }
    for failure in outcome.failures {
      FileHandle.standardError.write(Data("cairn: \(failure)\n".utf8))
    }
    if !outcome.failures.isEmpty {
      throw ClientError("\(outcome.failures.count) files could not be removed")
    }
  case "limit":
    guard words.count > 1 else {
      print(formatByteSize(policy.blobLimit))
      return
    }
    if words.count > 2 { throw usage("cache limit: takes one size, like 4G") }
    policy.blobLimit = try parseByteSize(words[1])
    try policy.save(to: store)
    print("the blob store keeps at most \(formatByteSize(policy.blobLimit)); the daemon trims to it every hour")
  case let other?:
    throw usage("cache: unknown action `\(other)` (trim or limit)")
  }
}

/// `cairn cache trim --build-output`: the daemon removes the workspaces'
/// build output, idlest workspace first, sparing any used within --idle.
func trimBuildOutput(_ arguments: Cli.Args) async throws {
  guard arguments.positionalArguments() == ["trim"] else {
    throw usage("--build-output goes with `cairn cache trim`")
  }
  var request: [String: JSONValue] = ["dry_run": .bool(arguments.has("dry-run"))]
  if let idle = arguments.value("idle") { request["idle"] = .number(try parseDuration(idle)) }
  let result = try await Control.call("trim-output", .object(request))
  let folders = result["folders"]?.array ?? []
  for folder in folders {
    print(
      "\(padRight(formatByteSize(folder["bytes"]?.unsignedInteger ?? 0), 10)) \(folder["root"]?.string ?? "")/\(folder["path"]?.string ?? "")")
  }
  for kept in result["kept"]?.array ?? [] {
    print("kept \(kept["root"]?.string ?? "")/\(kept["path"]?.string ?? ""): the base has it now")
  }
  let freed = formatByteSize(result["freed"]?.unsignedInteger ?? 0)
  print(
    arguments.has("dry-run")
      ? "would free \(freed) in \(folders.count) folder(s)"
      : "freed \(freed) in \(folders.count) folder(s)")
}

/// The report `cairn cache` prints.
func printCacheReport(_ survey: MachineCache.Survey, _ plan: MachineCache.Plan, policy: CachePolicy) {
  let weekAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)
  let idle = survey.blobs.filter { $0.lastUse < weekAgo }.reduce(0) { $0 + $1.size }
  let pinned = plan.pinnedBlobs.reduce(0) { $0 + $1.size }
  print("cache:      \(LocalStore().home.path(percentEncoded: false))")
  print(
    "blobs:      \(survey.blobs.count), \(formatByteSize(survey.blobBytes)) of \(formatByteSize(policy.blobLimit)); \(formatByteSize(idle)) unused for a week; \(plan.pinnedBlobs.count) kept (\(formatByteSize(pinned)): conflicts, made here)"
  )
  print(
    "snapshots:  \(survey.snapshots.count) lists, \(formatByteSize(survey.snapshotBytes)); \(plan.removedSnapshots.count) no workspace needs (\(formatByteSize(plan.snapshotBytes)))"
  )
  print(
    "trees:      \(survey.treeListings.count) folder listings, \(formatByteSize(survey.treeListingBytes)); \(plan.removedTreeListings.count) beyond the recent-use bound (\(formatByteSize(plan.treeListingBytes)))"
  )
  print(
    "records:    \(plan.removedStrayFiles.count) stray files of gone workspaces and downloads (\(formatByteSize(plan.strayBytes)))"
  )
  if let available = survey.availableBytes {
    print("volume:     \(formatByteSize(available)) free; trims keep \(formatByteSize(policy.freeSpaceFloor))")
  }
  for folder in survey.unclaimedBackingFolders {
    print("no workspace owns \(folder.path(percentEncoded: false)); it may hold edits, so Cairn leaves it")
  }
  let store = LocalStore()
  let workspaces = store.loadWorkspaces()
  let usage = MachineCache(store: store, policy: policy).workspaceUsage(workspaces)
  let index = CacheIndex(store: store)
  let shared = survey.blobBytes + survey.snapshotBytes + survey.treeListingBytes
  print(
    "budget:     \(formatByteSize(policy.budget(cached: survey.blobBytes + survey.treeListingBytes, available: survey.availableBytes))) (the smaller of \(formatByteSize(policy.blobLimit)) and \(Int(policy.budgetFraction * 100))% of free space plus the cache); index \(index.exists ? "ledger \(formatByteSize(index.bytes()))" : "not built yet")"
  )
  print(
    "shared:     \(formatByteSize(shared)) for \(workspaces.count) workspaces (each blob once, whatever the number of mounts)"
  )
  if !usage.isEmpty {
    print("per workspace, least recently used first (Cairn's records; build output the last full status found, measured now):")
    let activity = WorkspaceActivity(store: store)
    var outputTotal: UInt64 = 0
    let byState = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
    let ordered = usage.sorted { first, second in
      guard let a = byState[first.id], let b = byState[second.id] else { return first.id < second.id }
      return activity.lastUse(of: a) < activity.lastUse(of: b)
    }
    let formatter = ISO8601DateFormatter()
    for entry in ordered {
      guard let state = byState[entry.id] else { continue }
      let outputs = activity.outputs(id: entry.id)
      let sizes = outputs.folders.map { folder in
        (folder, workspaceOutputBytes(root: state.root, folder: folder))
      }
      let output = sizes.reduce(0) { $0 + $1.1 }
      outputTotal += output
      print(
        "  \(entry.root)  \(entry.repo)\(state.pruned != nil ? "  (pruned)" : "")  last used \(formatter.string(from: activity.lastUse(of: state)))"
      )
      print(
        "      records \(formatByteSize(entry.bytes)) (hashes \(formatByteSize(entry.hashBytes))); build output \(formatByteSize(output)) in \(outputs.folders.count) folder(s); ignored local data (never removed, blocks pruning): \(outputs.ignoredFolders.count) folder(s), \(outputs.ignoredFileCount) file(s)"
      )
      for folder in outputs.ignoredFolders.prefix(5) {
        print("        ignored, kept: \(folder)/")
      }
      for (folder, bytes) in sizes.sorted(by: { $0.1 > $1.1 }).prefix(5) {
        print("        \(padRight(formatByteSize(bytes), 10)) \(folder)")
      }
    }
    print(
      "  in all: records \(formatByteSize(usage.reduce(0) { $0 + $1.bytes })); build output \(formatByteSize(outputTotal)), which `cairn cache trim --build-output` frees")
  }
  if plan.freedBytes > 0 {
    print(
      "`cairn cache trim` frees \(formatByteSize(plan.freedBytes)) (\(plan.evictedBlobs.count) blobs, least recently used first)"
    )
  } else {
    print("nothing to trim")
  }
}

// MARK: - review

func review(api: ClientApi, repo: String, changesetId: UInt64, json: Bool) async throws {
  var result = try await api.get("/repos/\(percentEncode(repo))/changesets/\(changesetId)")
  let diff = try await api.get("/repos/\(percentEncode(repo))/changesets/\(changesetId)/diff")
  if json {
    var fields: [String: JSONValue]
    if case .object(let object) = result {
      fields = object
    } else {
      fields = [:]
    }
    fields["diff"] = diff
    result = .object(fields)
    return try printJson(result)
  }
  let changeset = result["changeset"]
  print(
    "#\(shown(changeset?["id"])) \(changeset?["title"]?.string ?? "")  (\(changeset?["stateLabel"]?.string ?? ""), by \(changeset?["author"]?.string ?? ""))"
  )
  if let description = changeset?["description"]?.string, !description.isEmpty {
    print("\n\(description)\n")
  }
  let coverage = result["coverage"]
  print(
    "  approved \(shown(coverage?["covered"])) of \(coverage?["paths"]?.array?.count ?? 0) files"
  )
  for path in coverage?["paths"]?.array ?? [] {
    let by = (path["approvedBy"]?.array ?? []).compactMap { $0.string }
    print(
      "    \(by.isEmpty ? "-" : "+") \(path["path"]?.string ?? "")\(by.isEmpty ? "" : "  (\(by.joined(separator: ", ")))")"
    )
  }
  for revision in result["revisions"]?.array ?? [] {
    print(
      "  revision \(shown(revision["number"])) (\(revision["kind"]?.string ?? "")) on sequence \(shown(revision["base"])) by \(revision["author"]?.string ?? "")"
    )
  }
  if let task = result["task"], !task.isNull {
    print(
      "  conflict task \(shown(task["id"])) (\(task["state"]?.string ?? "")):")
    for file in task["conflicts"]?.array ?? [] {
      print(
        "    \(file["kind"]?.string ?? "") \(file["path"]?.string ?? "")"
      )
    }
  }
  print(
    "\nrevision \(shown(diff["revision"])) against sequence \(shown(diff["base"])):")
  for file in diff["files"]?.array ?? [] {
    if let patch = file["patch"]?.string {
      print("--- \(file["path"]?.string ?? "")\n\(patch)")
    } else {
      print("--- \(file["path"]?.string ?? "") (binary or large)")
    }
  }
}

// MARK: - release

func release(api: ClientApi, _ arguments: Cli.Args) async throws {
  let repo = try arg(arguments, 0, "repository")
  let tag = try arg(arguments, 1, "tag")
  let files = Array(arguments.positionalArguments().dropFirst(2))
  var uploads: [(blobId: String, path: URL)] = []
  var assets: [JSONValue] = []
  for file in files {
    let path = URL(fileURLWithPath: file)
    let name = path.lastPathComponent
    guard !name.isEmpty else {
      throw ClientError("\(file) is not a file")
    }
    let data: Data
    do {
      data = try Data(contentsOf: path)
    } catch {
      throw ClientError("read \(file): \(error.localizedDescription)")
    }
    let blobId = hash(data)
    uploads.append((blobId, path))
    assets.append(.object(["name": .string(name), "blob": .string(blobId)]))
  }
  let uploaded = try await api.uploadMissing(uploads)
  print("uploaded \(uploaded) of \(files.count) files")
  let exists: Bool
  do {
    _ = try await api.get("/repos/\(percentEncode(repo))/releases/\(percentEncode(tag))")
    exists = true
  } catch {
    if errorText(error).contains("(404") {
      exists = false
    } else {
      throw ClientError("look for release \(tag): \(error)")
    }
  }
  if exists {
    let result = try await api.post(
      "/repos/\(percentEncode(repo))/releases/\(percentEncode(tag))/assets",
      body: .object(["assets": .array(assets)]))
    print(
      "added \(files.count) file(s) to \(result["release"]?["tag"]?.string ?? tag)"
    )
    return
  }
  var fields: [String: JSONValue] = [
    "tag": .string(tag),
    "title": .string(arguments.value("message") ?? ""),
    "notes": .string(arguments.value("notes") ?? ""),
    "assets": .array(assets),
    "prerelease": .bool(arguments.has("prerelease")),
  ]
  if let at = try seq(arguments, "at") {
    fields["sequence"] = .number(Double(at))
  }
  let result = try await api.post(
    "/repos/\(percentEncode(repo))/releases", body: .object(fields))
  print(
    "released \(result["release"]?["tag"]?.string ?? tag) at sequence \(shown(result["release"]?["sequence"]))"
  )
}

// MARK: - import

/// Opens a changeset request that makes main match `folder`.
/// Opens a changeset request that makes main match `folder`. With `paths`,
/// only those paths (files, or folders and what is under them) are compared:
/// everything else on main stays as it is, so one change can go out without
/// the workspace daemon.
func runImport(
  api: ClientApi, repo: String, folder: URL, title: String, paths: [String] = []
) async throws {
  let limits = paths.map { $0.split(separator: "/").joined(separator: "/") }.filter { !$0.isEmpty }
  func limited(_ path: String) -> Bool {
    limits.isEmpty || limits.contains { path == $0 || path.hasPrefix($0 + "/") }
  }
  // Relative paths are taken from the folder's own components, so a trailing
  // `/` or a symbolic link in its spelling cannot double the folder.
  let folderComponents = folder.standardizedFileURL.resolvingSymlinksInPath().pathComponents
  func relativePath(_ entry: URL) -> String {
    let components = entry.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    guard components.starts(with: folderComponents) else { return entry.path(percentEncoded: false) }
    return components.dropFirst(folderComponents.count).joined(separator: "/")
  }
  var files: [(path: String, executable: Bool)] = []
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git", "-C", folder.path(percentEncoded: false), "ls-files", "-s", "-z"]
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = FileHandle.nullDevice
  var listed: [(path: String, executable: Bool)]? = nil
  do {
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus == 0 {
      var collected: [(path: String, executable: Bool)] = []
      for record in output.split(separator: 0) where !record.isEmpty {
        guard let tab = record.firstIndex(of: UInt8(ascii: "\t")) else { continue }
        let meta = String(decoding: record[..<tab], as: UTF8.self)
        let path = String(decoding: record[record.index(after: tab)...], as: UTF8.self)
        let mode = meta.split(separator: " ").first ?? ""
        if mode == "160000" {
          continue
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
          atPath: folder.appendingPathComponent(path).path(percentEncoded: false),
          isDirectory: &isDirectory)
        if !exists || isDirectory.boolValue {
          continue
        }
        collected.append((path: path, executable: mode == "100755"))
      }
      listed = collected
    }
  } catch {
    listed = nil
  }
  if let listed, limits.isEmpty {
    files = listed
  } else {
    // Any other folder: all its files, .git excluded.
    var stack: [URL] = []
    if limits.isEmpty {
      stack = [folder]
    } else {
      for limit in limits {
        let entry = folder.appendingPathComponent(limit)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
          atPath: entry.path(percentEncoded: false), isDirectory: &isDirectory)
        else { continue }
        if isDirectory.boolValue {
          stack.append(entry)
        } else {
          files.append((limit, isExecutable(entry)))
        }
      }
    }
    while let directory = stack.popLast() {
      let entries: [URL]
      do {
        entries = try FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: [.isDirectoryKey])
      } catch {
        throw ClientError(
          "list \(directory.path(percentEncoded: false)): \(error.localizedDescription)")
      }
      for entry in entries {
        let isDirectory =
          try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory ?? false
        if isDirectory {
          if ![".git", ".build"].contains(entry.lastPathComponent) {
            stack.append(entry)
          }
        } else if entry.lastPathComponent != ".DS_Store" {
          files.append((relativePath(entry), isExecutable(entry)))
        }
      }
    }
  }
  print("hashing \(files.count) files")
  let main = try await api.main(repo: repo)
  var current: [String: (blob: String, executable: Bool)] = [:]
  // Main's files, a page at a time.
  var after: String? = nil
  repeat {
    var request = "/repos/\(percentEncode(repo))/files?at=\(main)&limit=20000"
    if let after { request += "&after=\(percentEncode(after))" }
    let filesReply = try await api.get(request)
    for item in filesReply["items"]?.array ?? [] {
      current[item["path"]?.string ?? ""] = (
        item["blob"]?.string ?? "",
        item["executable"]?.boolean ?? false
      )
    }
    after = filesReply["next"]?.string
  } while after != nil
  var ops: [JSONValue] = []
  var uploads: [(blobId: String, path: URL)] = []
  var seen = Set<String>()
  for (path, executable) in files {
    let full = folder.appendingPathComponent(path)
    let data: Data
    do {
      data = try Data(contentsOf: full)
    } catch {
      throw ClientError(
        "read \(full.path(percentEncoded: false)): \(error.localizedDescription)")
    }
    let blobId = hash(data)
    seen.insert(path)
    if let existing = current[path], existing.blob == blobId && existing.executable == executable {
      // Already identical at main.
    } else {
      ops.append(.object([
        "op": .string("put"),
        "path": .string(path),
        "blob": .string(blobId),
        "executable": .bool(executable),
      ]))
    }
    uploads.append((blobId, full))
  }
  for path in current.keys where !seen.contains(path) && limited(path) {
    ops.append(.object(["op": .string("delete"), "path": .string(path)]))
  }
  if ops.isEmpty {
    print("main already matches \(folder.path(percentEncoded: false))")
    return
  }
  let uploaded = try await api.uploadMissing(uploads)
  print("uploaded \(uploaded) blobs")
  let result = try await api.post(
    "/repos/\(percentEncode(repo))/changesets",
    body: .object([
      "title": .string(title),
      "base": .number(Double(main)),
      "ops": .array(ops),
    ]))
  print(
    "changeset request #\(shown(result["changeset"]?["id"])) opened with \(ops.count) operations on sequence \(main); approve it to land"
  )
}

/// Whether the file at `entry` has an execute bit, as git's `100755` mode.
func isExecutable(_ entry: URL) -> Bool {
  FileManager.default.isExecutableFile(atPath: entry.path(percentEncoded: false))
}

// MARK: - entry point

/// The shared command line for the public and Alight distributions.
public enum CairnCommand {
  /// Opens a saved account on the given server. A supplied account identifier
  /// is exact. A failure must never fall through to interactive authorization.
  public typealias DeviceLogin = @Sendable (_ server: String, _ account: String?) async throws -> Void

  /// Runs one invocation, using the distribution's device account provider
  /// for Alight sign-in when present.
  public static func main(deviceLogin: DeviceLogin? = nil) async -> Never {
    Cli.restoreSigpipe()
    do {
      try await run(Array(CommandLine.arguments.dropFirst()), deviceLogin: deviceLogin)
      exit(0)
    } catch let error as UsageError {
      stderr("cairn: \(errorText(error))\n")
      exit(2)
    } catch {
      stderr("cairn: \(errorText(error))\n")
      exit(1)
    }
  }
}

/// A conflict's kind, and where its content went when it moved.
func conflictLabel(_ conflict: JSONValue) -> String {
  let label = conflict["label"]?.string ?? ""
  let destinations = (conflict["movedTo"]?.array ?? []).compactMap(\.string)
  return destinations.isEmpty
    ? label : "\(label); moved to \(destinations.joined(separator: ", "))"
}


/// `cairn revert` / `cairn reapply`: undo or redo landed changes on top of
/// main. Clean and pushed: the server opens the request, no workspace
/// needed. Conflicted, `--no-push` or `--into`: the server works it out for
/// this workspace's base and the daemon writes it in (conflicts as markers
/// or side files); `--into` then pushes it to that request.
func revertOrReapply(
  api: ClientApi, arguments: Cli.Args, direction: String, json: Bool
) async throws {
  var sequences: [UInt64] = []
  var changesets: [UInt64] = []
  for target in arguments.positionalArguments() {
    if target.hasPrefix("#") {
      changesets.append(try number(String(target.dropFirst()), "request"))
    } else {
      sequences.append(try number(target, "sequence"))
    }
  }
  let intoId = try arguments.value("into").map { try number($0, "--into") }
  let noPush = arguments.has("no-push")
  if noPush && intoId != nil {
    throw usage("--no-push and --into do not go together")
  }
  // The workspace this runs in, when it runs in one.
  var workspace: JSONValue? = nil
  do {
    workspace = try await Control.call("workspace", .object(["cwd": .string(try cwd())]))
  } catch {
    workspace = nil
  }
  guard let repo = arguments.value("repo") ?? workspace?["repo"]?.string else {
    throw usage("run it in a workspace, or name the repository with --repo")
  }
  func request(open: Bool, onto: UInt64?) async throws -> JSONValue {
    try await api.post(
      "/repos/\(percentEncode(repo))/revert",
      body: .object([
        "direction": .string(direction),
        "sequences": .array(sequences.map { .number(Double($0)) }),
        "changesets": .array(changesets.map { .number(Double($0)) }),
        "paths": .array(arguments.list("path").map { .string($0) }),
        "open": .bool(open),
        "description": .string(arguments.value("description") ?? ""),
        "onto": onto.map { .number(Double($0)) } ?? .null,
      ]))
  }
  let verb = direction == "revert" ? "revert" : "reapply"
  if !noPush && intoId == nil && arguments.value("message") == nil {
    let answer = try await request(open: true, onto: nil)
    if json { return try printJson(answer) }
    if let changeset = answer["changeset"], changeset != .null {
      print(
        "opened changeset request #\(shown(changeset["id"])): \(changeset["title"]?.string ?? "") (\(answer["plan"]?["ops"]?.array?.count ?? 0) files on sequence \(shown(answer["plan"]?["onto"])))")
      return
    }
    guard workspace != nil else {
      let paths = (answer["plan"]?["conflicts"]?.array ?? []).compactMap { $0["path"]?.string }
      throw ClientError(
        "the \(verb) conflicts with main in \(paths.joined(separator: ", ")): run `cairn \(verb)` in a workspace to resolve it there")
    }
    print("the \(verb) conflicts with main; writing it into this workspace to resolve")
  }
  guard let base = workspace?["base"]?.unsignedInteger else {
    throw usage("--no-push, --into and -m need a workspace: run it in one")
  }
  let plan = try await request(open: false, onto: base)["plan"] ?? .null
  let applied = try await Control.call(
    "revert", .object(["cwd": .string(try cwd()), "plan": plan]))
  if json { return try printJson(applied) }
  let conflicts = applied["conflicts"]?.array ?? []
  print("\(applied["title"]?.string ?? verb): \(shown(applied["files"])) file(s) written on sequence \(shown(applied["base"]))")
  for conflict in conflicts {
    print(
      "CONFLICT (\(conflictLabel(conflict))): \(conflict["path"]?.string ?? ""): \(conflict["remains"]?.string ?? "")")
  }
  if !conflicts.isEmpty {
    print(
      "resolve by editing: remove the conflict markers (or the path~ours/path~theirs files), then `cairn push`; `cairn merge --abort` undoes it")
    return
  }
  if noPush {
    print("not pushed: `cairn push` opens it as \"\(applied["title"]?.string ?? "")\"")
    return
  }
  let pushed = try await Control.call(
    "push",
    .object([
      "cwd": .string(try cwd()),
      "title": arguments.value("message").map { .string($0) } ?? applied["title"] ?? .null,
      "description": arguments.value("description").map { .string($0) } ?? .null,
      "new": .bool(intoId == nil),
      "to": intoId.map { .number(Double($0)) } ?? .null,
      "on": .null,
      "paths": .array([]),
      "empty_ok": .bool(false),
    ]))
  print(
    "pushed revision \(shown(pushed["revision"])) of changeset request #\(shown(pushed["changeset"]))")
}
