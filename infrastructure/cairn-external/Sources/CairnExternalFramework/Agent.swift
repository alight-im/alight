//! The agent runner: takes conflict tasks and resolves them — port of
//! `client/src/agent.rs`.
//!
//! For each open task this agent may resolve (write on every conflicting
//! path), it claims the task, mounts main with the conflicted revision
//! replayed (clean merges written, conflicts recorded without markers), runs
//! an agent command in that folder, checks that no conflict is left
//! unresolved, and pushes the result as a resolution. The resolution then
//! goes through review like any other revision. A task it cannot finish is
//! released for someone else.
//!
//! The default command is Claude Code in print mode. Any command works:
//! it runs in the workspace folder with these variables set:
//!
//! | Variable          | Holds                                          |
//! | ----------------- | ---------------------------------------------- |
//! | `CAIRN_REPO`      | the repository                                 |
//! | `CAIRN_TASK`      | the task number                                |
//! | `CAIRN_CHANGESET` | the changeset request number                   |
//! | `CAIRN_CONFLICTS` | conflicting files, one per line                |
//! | `CAIRN_PROMPT`    | instructions for an agent                      |
//!
//! Run each agent under its own account and its own `CAIRN_HOME`, so its
//! daemon pushes as the agent.

import CairnAPIExternalFramework
import Foundation

/// The `cairn agent` runner.
public enum Agent {

  /// What `cairn agent <repo>` runs with (Rust `Options`).
  public struct Options: Sendable {
    public var repo: String
    /// A shell command; nil runs Claude Code.
    public var command: String?
    public var once: Bool
    public var interval: Duration
    /// Limit workspaces to one path of the repository.
    public var prefix: String
    /// Where task workspaces are mounted.
    public var work: URL

    public init(
      repo: String, command: String? = nil, once: Bool = false,
      interval: Duration = .seconds(30), prefix: String = "", work: URL
    ) {
      self.repo = repo
      self.command = command
      self.once = once
      self.interval = interval
      self.prefix = prefix
      self.work = work
    }
  }

  /// The path of a marked entry ("a/b.rs" or "a/b.rs (deleted on main, kept)").
  static func markedPath(_ entry: String) -> String {
    entry.range(of: " (").map { String(entry[..<$0.lowerBound]) } ?? entry
  }

  static func prompt(title: String, description: String, files: [String]) -> String {
    let list = files.map { "- \($0)" }.joined(separator: "\n")
    return """
      You are resolving a merge conflict in a Cairn workspace (this folder).
      The changeset request "\(title)" was written on an older main; main has moved, and these files conflict:

      \(list)

      Each text file holds the hunks that did not merge between git's diff3 conflict markers: `<<<<<<< main (seq N)` starts main's lines, `||||||| base` the lines both started from, `=======` the changeset request's lines, and `>>>>>>> request #<id>` ends the hunk. A binary file, a link or a file one side deleted keeps the request's version, with the two sides beside it as `<path>~ours` (the request's) and `<path>~theirs` (main's). `cairn show :1:<path>`, `:2:` and `:3:` print the base, the request's and main's version whole.

      Edit each file so it keeps the intent of both sides and change nothing else: remove every marker line, or make the file right and delete its `~ours`/`~theirs` files. `cairn status` lists what is left. Or take one side whole with `cairn checkout --ours <path>` (the changeset request's) or `--theirs <path>` (main's). A note in parentheses after a file name says how it conflicts: for "deleted by us" or "deleted by them" decide whether the file should exist. Push refuses while any marker or side file remains.

      What the changeset request is for:
      \(description)

      """
  }

  static func runCommand(
    _ options: Options, folder: URL, environment: [(String, String)], prompt: String
  ) throws {
    let process = Process()
    if let command = options.command {
      #if os(Windows)
        process.executableURL = URL(fileURLWithPath: "cmd")
        process.arguments = ["/C", command]
      #else
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
      #endif
    } else {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["claude", "-p", prompt, "--permission-mode", "acceptEdits"]
    }
    process.currentDirectoryURL = folder
    var inherited = ProcessInfo.processInfo.environment
    for (name, value) in environment {
      inherited[name] = value
    }
    process.environment = inherited
    do {
      try process.run()
    } catch {
      if options.command != nil {
        throw ClientError("run `\(options.command ?? "")`: \(error)")
      }
      throw ClientError("run `claude` (install Claude Code, or pass --command): \(error)")
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let status: String
      switch process.terminationReason {
      case .uncaughtSignal:
        status = "signal: \(process.terminationStatus)"
      default:
        status = "exit status: \(process.terminationStatus)"
      }
      throw ClientError("the agent command exited with \(status)")
    }
  }

  /// Resolves one task. Returns the pushed revision's reply.
  static func resolveOne(api: ClientApi, options: Options, task: JSONValue) async throws -> JSONValue {
    guard let taskId = task["id"]?.unsignedInteger else {
      throw ClientError("task without an id")
    }
    let changeset = task["changeset"]?.unsignedInteger ?? 0
    var folder = options.work.appendingPathComponent("\(options.repo)-task-\(taskId)")
    if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
      do {
        try FileManager.default.removeItem(at: folder)
      } catch {
        // Left over or not ours to delete; fall through to the pid-suffixed folder.
      }
    }
    if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) {
      folder = options.work.appendingPathComponent(
        "\(options.repo)-task-\(taskId)-\(ProcessInfo.processInfo.processIdentifier)")
    }
    let mounted = try await Control.call(
      "resolve",
      .object([
        "repo": .string(options.repo),
        "task": .number(Double(taskId)),
        "root": .string(folder.path(percentEncoded: false)),
        "path": .string(options.prefix),
      ]))
    let root = URL(fileURLWithPath: mounted["root"]?.string ?? "")
    let marked = mounted["marked"]?.array?.compactMap(\.string) ?? []

    var outcome: Result<JSONValue, Error>
    do {
      if !marked.isEmpty {
        let changesetInfo = try await api.get(
          "/repos/\(percentEncode(options.repo))/changesets/\(changeset)")
        let title = changesetInfo["changeset"]?["title"]?.string ?? ""
        let description = changesetInfo["changeset"]?["description"]?.string ?? ""
        let text = prompt(title: title, description: description, files: marked)
        let files = marked.map { markedPath($0) }
        let environment: [(String, String)] = [
          ("CAIRN_REPO", options.repo),
          ("CAIRN_TASK", String(taskId)),
          ("CAIRN_CHANGESET", String(changeset)),
          ("CAIRN_CONFLICTS", files.joined(separator: "\n")),
          ("CAIRN_PROMPT", text),
        ]
        print("  running the agent on \(files.count) file(s)")
        try runCommand(options, folder: root, environment: environment, prompt: text)
        let left = try await Control.call(
          "conflicts", .object(["cwd": .string(root.path(percentEncoded: false))]))
        let unresolved = (left["conflicts"]?.array ?? [])
          .compactMap { $0["path"]?.string }
        if !unresolved.isEmpty {
          throw ClientError("conflicts are still unresolved in \(unresolved.joined(separator: ", "))")
        }
      }
      outcome = .success(
        try await Control.call(
          "push", .object(["cwd": .string(root.path(percentEncoded: false))])))
    } catch {
      outcome = .failure(error)
    }

    do {
      _ = try await Control.call(
        "unmount", .object(["root": .string(root.path(percentEncoded: false))]))
    } catch {
      // A workspace the daemon already forgot does not need unmounting.
    }
    do {
      try FileManager.default.removeItem(at: root)
    } catch {
      // A File Provider root is removed by the unmount itself.
    }
    switch outcome {
    case .success(let value):
      return value
    case .failure(let error):
      do {
        _ = try await api.post(
          "/repos/\(percentEncode(options.repo))/tasks/\(taskId)/release",
          body: .object([:]))
      } catch {
        // The task expires and frees itself; losing the release is not fatal.
      }
      throw error
    }
  }

  /// Takes and resolves tasks until stopped (or once, with `once`).
  public static func run(api: ClientApi, options: Options) async throws {
    try FileManager.default.createDirectory(at: options.work, withIntermediateDirectories: true)
    while true {
      let tasks = try await api.get("/repos/\(percentEncode(options.repo))/tasks")
      let open = (tasks["items"]?.array ?? []).filter { task in
        task["state"]?.string == "open"
          && task["canResolve"]?.boolean == true
      }
      if open.isEmpty && options.once {
        print("no conflict tasks this agent can resolve in \(options.repo)")
        return
      }
      for task in open {
        let taskId = task["id"]?.unsignedInteger ?? 0
        let files = (task["conflicts"]?.array ?? [])
          .compactMap { $0["path"]?.string }
        print(
          "task \(taskId): changeset request #\(task["changeset"]?.display ?? "null") conflicts in \(files.joined(separator: ", "))"
        )
        do {
          let pushed = try await resolveOne(api: api, options: options, task: task)
          print(
            "  pushed revision \(pushed["revision"]?.display ?? "null") of changeset request #\(pushed["changeset"]?.display ?? "null"); the resolution is in review"
          )
        } catch {
          FileHandle.standardError.write(Data("  task \(taskId) released: \(error)\n".utf8))
        }
      }
      if options.once {
        return
      }
      try await Task.sleep(for: options.interval)
    }
  }
}
