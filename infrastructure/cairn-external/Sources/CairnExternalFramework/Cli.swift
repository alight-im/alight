//! The grammar of the `cairn` command line — port of `client/src/cli.rs`.
//!
//! Every command is a `Spec`: its flags, how many positional arguments it
//! takes, and the text `cairn <command> --help` prints. One parser serves all
//! of them, so the behavior an agent expects from git holds everywhere:
//!
//! - an unknown command or flag is an error (exit status 2, message on stderr);
//! - `--` ends the flags, so what follows is positional (paths, text);
//! - `--flag value`, `--flag=value`, `-m value` and `-mvalue` all work;
//! - `--help` and `-h` print the command's help on stdout and succeed;
//! - nothing here reads stdin or starts a pager.

import CairnAPIExternalFramework
import Foundation

/// A mistake in how the command line was written. It exits with status 2,
/// where a command that ran and failed exits with 1.
public struct UsageError: Error, Sendable, CustomStringConvertible {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var description: String { message }
}

/// The `cairn` command-line grammar.
public enum Cli {

  /// One flag of a command.
  public struct Flag: Sendable {
    public let long: String
    public let short: Character?
    /// The placeholder for the flag's value; nil for a switch.
    public let value: String?
    public let help: String

    public init(long: String, short: Character? = nil, value: String? = nil, help: String) {
      self.long = long
      self.short = short
      self.value = value
      self.help = help
    }
  }

  /// One command.
  public struct Spec: Sendable {
    public let name: String
    public let aliases: [String]
    /// The group its summary is listed under in `cairn --help`.
    public let group: String
    /// The arguments, as shown after `cairn <name>`.
    public let usage: String
    public let summary: String
    /// More explanation for `cairn <name> --help`; may be empty.
    public let details: String
    public let min: Int
    public let max: Int?
    public let flags: [Flag]

    public init(
      name: String, aliases: [String] = [], group: String, usage: String,
      summary: String, details: String = "", min: Int, max: Int?, flags: [Flag]
    ) {
      self.name = name
      self.aliases = aliases
      self.group = group
      self.usage = usage
      self.summary = summary
      self.details = details
      self.min = min
      self.max = max
      self.flags = flags
    }

    func flag(long: String) -> Flag? {
      flags.first { $0.long == long }
    }

    func flag(short: Character) -> Flag? {
      flags.first { $0.short == short }
    }

    var usageLine: String {
      usage.isEmpty ? "cairn \(name)" : "cairn \(name) \(usage)"
    }
  }

  /// The arguments of one command after parsing.
  public struct Args: Sendable {
    public private(set) var positional: [String] = []
    private var flags: [String: [String]] = [:]

    public init() {}

    public func positionalArguments() -> [String] {
      positional
    }

    public func get(_ index: Int) -> String? {
      index < positional.count ? positional[index] : nil
    }

    /// Whether a flag (switch or option) was given.
    public func has(_ flag: String) -> Bool {
      flags[flag] != nil
    }

    /// The last value given for an option.
    public func value(_ flag: String) -> String? {
      flags[flag]?.last
    }

    /// Every value given for an option, each split at commas.
    public func list(_ flag: String) -> [String] {
      (flags[flag] ?? []).flatMap { $0.split(separator: ",") }
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    }

    fileprivate mutating func addFlag(_ name: String, value: String?) {
      if let value {
        flags[name, default: []].append(value)
      } else {
        flags[name, default: []] = flags[name] ?? []
      }
    }

    fileprivate mutating func addPositional(_ argument: String) {
      positional.append(argument)
    }
  }

  /// What the command line asked for.
  public enum Parsed: Sendable {
    case help
    case run(Args)
  }

  /// Whether `flag` is one of the options that the user might expect from git
  /// but that Cairn has no use for, with what to say instead.
  static func flagHint(_ flag: String) -> String? {
    switch flag {
    case "--cached", "--staged":
      return "Cairn has no staging area; `cairn diff` shows every change against the base"
    case "--all", "-a":
      return "Cairn has no staging area; every change is pushed unless you give paths"
    case "--force", "-f":
      return "Cairn never rewrites its own history, so there is nothing to force; "
        + "a mirror's published history is replaced only by `cairn mirror regenerate … --confirm`"
    default:
      return nil
    }
  }

  static func usageError(_ spec: Spec, _ problem: String) -> UsageError {
    var hint = ""
    if problem.hasPrefix("unknown flag") {
      let parts = problem.split(separator: "`", omittingEmptySubsequences: false)
      if parts.count > 1, let text = flagHint(String(parts[1])) {
        hint = "\nhint: \(text)"
      }
    }
    return UsageError(
      "\(spec.name): \(problem)\(hint)\nusage: \(spec.usageLine)\nTry `cairn \(spec.name) --help`.")
  }

  /// Parses the arguments after the command name.
  public static func parse(_ spec: Spec, _ raw: [String]) throws -> Parsed {
    // `--help` anywhere before `--` asks for help, even where it would read
    // as a flag's value (`push -m --help`): a command that changes things
    // must never run when its help was asked for.
    if raw.prefix(while: { $0 != "--" }).contains(where: { $0 == "--help" || $0 == "-h" }) {
      return .help
    }
    var args = Args()
    var afterDashes = false
    var index = 0
    while index < raw.count {
      let argument = raw[index]
      index += 1
      if afterDashes || argument == "-" || !argument.hasPrefix("-") {
        args.addPositional(argument)
        continue
      }
      if argument == "--" {
        afterDashes = true
        continue
      }
      if argument == "-h" || argument == "--help" {
        return .help
      }
      let flag: Flag?
      var inline: String? = nil
      if argument.hasPrefix("--") {
        let long = String(argument.dropFirst(2))
        if let equals = long.firstIndex(of: "=") {
          flag = spec.flag(long: String(long[..<equals]))
          inline = String(long[long.index(after: equals)...])
        } else {
          flag = spec.flag(long: long)
        }
      } else {
        let tail = argument.dropFirst()
        let short = tail.first ?? "-"
        let rest = String(tail.dropFirst())
        flag = spec.flag(short: short)
        inline = rest.isEmpty ? nil : rest
      }
      guard let flag else {
        let shown = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
        throw usageError(spec, "unknown flag `\(shown)`")
      }
      let name = argument.hasPrefix("--") ? "--\(flag.long)" : "-\(flag.short ?? "?")"
      switch (flag.value, inline) {
      case (nil, nil):
        args.addFlag(flag.long, value: nil)
      case (nil, .some):
        throw usageError(spec, "unknown flag `\(argument)` (\(name) takes no value)")
      case (.some, .some(let value)):
        args.addFlag(flag.long, value: value)
      case (.some(let placeholder), nil):
        guard index < raw.count else {
          throw usageError(spec, "`\(name)` needs a value (\(placeholder))")
        }
        args.addFlag(flag.long, value: raw[index])
        index += 1
      }
    }
    if args.positional.count < spec.min {
      throw usageError(spec, "missing arguments")
    }
    if let max = spec.max, args.positional.count > max {
      throw usageError(spec, "unexpected argument `\(args.positional[max])`")
    }
    if spec.name == "sync", args.has("abort"), args.has("theirs") {
      throw UsageError("sync --abort and --theirs select incompatible operations")
    }
    return .run(args)
  }

  /// The text of `cairn <command> --help`.
  public static func help(_ spec: Spec) -> String {
    var out = "usage: \(spec.usageLine)\n\n\(spec.summary)\n"
    if !spec.details.isEmpty {
      out += "\n\(spec.details)"
      if !spec.details.hasSuffix("\n") {
        out += "\n"
      }
    }
    out += "\nOptions:\n"
    for flag in spec.flags {
      let short = flag.short.map { "-\($0), " } ?? ""
      let value = flag.value.map { " <\($0)>" } ?? ""
      out += "  \(short)--\(flag.long)\(value)\n      \(flag.help)\n"
    }
    out += "  -h, --help\n      show this help\n"
    if !spec.aliases.isEmpty {
      out += "\nAlso: \(spec.aliases.map { "cairn \($0)" }.joined(separator: ", "))\n"
    }
    return out
  }

  /// The text of `cairn --help`: every command, by group.
  public static func overview() -> String {
    var out = """
      cairn: Cairn version control

      usage: cairn <command> [options] [--] [arguments]

      Cairn has one history on a server and no staging area: a workspace is a folder of
      the repository at a sequence, `cairn push` sends what differs as a changeset request,
      and approving a request lands it on main. Paths are relative to where you run the
      command. Commands never prompt, never page, print results on stdout and errors on
      stderr, and exit 0 only on success (2 for a mistake in the command line).
      `cairn <command> --help` lists a command's options.

      """
    var group = ""
    for spec in commands {
      if spec.group != group {
        group = spec.group
        out += "\n\(group):\n"
      }
      out += "  \(Cli.padded(spec.name, to: 14)) \(spec.summary)\n"
    }
    return out
  }

  /// `text` padded on the right with spaces to `width` characters; never
  /// truncated, as Rust's `{:<width}` alignment.
  static func padded(_ text: String, to width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
  }

  /// The command called `name`, or one of its aliases.
  public static func find(_ name: String) -> Spec? {
    commands.first { $0.name == name || $0.aliases.contains(name) }
  }

  /// A pointer for the git and gh commands an agent may reach for.
  public static func commandHint(_ name: String) -> String? {
    switch name {
    case "commit", "stage":
      return "Cairn has no commits or staging area; `cairn push -m <title>` sends your changes as a changeset request"
    case "clone":
      return "`cairn mount <repo> <folder>` makes a workspace"
    case "pr", "mr":
      return "changeset requests are `cairn changesets`, `cairn review`, `cairn approve`"
    case "branch", "switch", "tag":
      return "Cairn has one line of history and no branches; releases are `cairn release`"
    case "restore", "reset", "stash":
      return "edit the files back, or `cairn unmount` and mount again; the server never loses history; `cairn merge --abort` undoes a sync; `cairn revert <sequence>` undoes a landed change"
    case "blame", "grep":
      return "not available; `cairn cat <repo> <path>` reads a file at main or `--at N`"
    case "ls-files":
      return "`cairn ls <repo> [path]` lists a folder at main, `cairn fetch <path>` downloads files into a workspace"
    default:
      return nil
    }
  }

  /// Makes SIGPIPE end the process quietly, as in any Unix tool, so
  /// `cairn log | head` does not print a panic.
  public static func restoreSigpipe() {
    #if canImport(Darwin) || canImport(Glibc)
      signal(SIGPIPE, SIG_DFL)
    #endif
  }

  // MARK: - Shared flags

  static let jsonFlag = Flag(long: "json", help: "print JSON (the server's or daemon's own answer) instead of text")
  static let atFlag = Flag(long: "at", value: "N", help: "the sequence to read (default: main)")
  static let messageFlag = Flag(long: "message", short: "m", value: "TITLE", help: "the title")
  static let pathListFlag = Flag(long: "path", value: "P,Q", help: "limit to these paths and what is under them (repeatable)")

  // MARK: - The command table

  public static let commands: [Spec] = [
    // -- reading the repository ----------------------------------------------------------
    Spec(
      name: "repos", group: "Repositories", usage: "", summary: "list repositories and their main sequence",
      min: 0, max: 0, flags: [jsonFlag]),
    Spec(
      name: "stats", group: "Repositories", usage: "<repo> [<path>] [options]",
      summary: "show indexed language and line statistics",
      details: """
        Counts come from the server's indexed snapshot. Vendored and generated files are shown
        separately. Use --request to show signed changes for a changeset request instead.
        Examples: `cairn stats tessera swift-packages --lang swift --no-blank`
        and `cairn stats tessera --request 42 --revision 2`.
        """,
      min: 1, max: 2, flags: [
        atFlag, jsonFlag,
        Flag(long: "lang", value: "ID", help: "show one language identifier, such as swift"),
        Flag(long: "no-blank", help: "exclude blank lines from displayed totals"),
        Flag(long: "no-comments", help: "exclude comment lines from displayed totals"),
        Flag(long: "request", value: "ID", help: "show signed changes for a changeset request"),
        Flag(long: "revision", value: "N", help: "the request revision (requires --request)"),
      ]),
    Spec(
      name: "refusals", group: "Repositories", usage: "<repo> [add <pattern> | remove <pattern>]",
      summary: "list or change repository path refusal patterns",
      details: """
        Patterns match repository path components and their descendants. Quote shell wildcards:
        `cairn refusals tessera add '*.docc'` refuses .docc folders at any depth.
        `cairn refusals tessera remove '*.docc'` removes that individual rule.
        """,
      min: 1, max: 3, flags: [jsonFlag]),
    Spec(
      name: "create", group: "Repositories", usage: "<repo>", summary: "create an empty repository",
      min: 1, max: 1, flags: []),
    Spec(
      name: "log", group: "Repositories", usage: "<repo> [--limit N]", summary: "list landed changes, newest first",
      min: 1, max: 1,
      flags: [Flag(long: "limit", short: "n", value: "N", help: "how many entries (default 20)"), jsonFlag]),
    Spec(
      name: "entry", group: "Repositories", usage: "<repo> <sequence>",
      summary: "show one landed change and the files it touched",
      details: "Lines are `A`, `M` or `D` and a path.", min: 2, max: 2, flags: [jsonFlag]),
    Spec(
      name: "show", group: "Repositories", usage: ":<1|2|3>:<path> | <repo> <sequence>",
      summary: "print one side of a conflicted file, or show a landed change",
      details: """
        Like git's index stages: `:1:<path>` is the base, `:2:` ours (this workspace) and `:3:` theirs (main).
        `show <repo> <sequence>` is `cairn entry`. A path is relative to where you run it.
        """,
      min: 1, max: 2, flags: [jsonFlag]),
    Spec(
      name: "ls", group: "Repositories", usage: "<repo> [<path>] [--at N]", summary: "list a folder of the repository",
      min: 1, max: 2, flags: [atFlag, jsonFlag]),
    Spec(
      name: "cat", group: "Repositories", usage: "<repo> <path> [--at N]",
      summary: "print a file as it is on main (or at a sequence)",
      details: "This is `git show main:<path>`: it reads from the server, not from your workspace.",
      min: 2, max: 2, flags: [atFlag]),
    Spec(
      name: "import", group: "Repositories", usage: "<repo> <folder> -m <title> [--path P,Q]",
      summary: "open a changeset request that makes main match a folder",
      details: "A git working tree contributes its tracked files; any other folder, all its files. With --path, only those paths are compared and everything else on main stays: one change goes straight to the server, without the workspace daemon.",
      min: 2, max: 2,
      flags: [
        messageFlag,
        Flag(long: "path", value: "P,Q", help: "compare only these paths and what is under them (repeatable)"),
      ]),
    // -- workspaces ----------------------------------------------------------------------
    Spec(
      name: "mount", group: "Workspaces", usage: "<repo> <folder> [options]",
      summary: "make a workspace: the repository as a folder",
      details: "Files appear at once and download when opened; history stays on the server. The folder must be empty or new.",
      min: 2, max: 2,
      flags: [
        Flag(long: "path", value: "P", help: "show only this folder of the repository"),
        Flag(long: "at", value: "N", help: "start at this sequence instead of main"),
        Flag(long: "dangerous-full-download", help: "a plain folder with every file downloaded in the background"),
        Flag(long: "keep-downloaded", help: "macOS: download every file and keep it, still synced"),
        Flag(long: "fskit", help: "macOS 27: show it through the Cairn file system; every file reads, nothing to fetch"),
      ]),
    Spec(
      name: "checkout", group: "Workspaces",
      usage: "--ours|--theirs [--] <path>... | <repo> <folder> [mount options]",
      summary: "take one side of a conflicted file, or (with a repository and folder) make a workspace",
      details: """
        After a `cairn sync` that left conflicts, `--ours` makes the file this workspace's version and `--theirs` main's
        (removing it if that side deleted it), and marks it resolved. Without those it is `cairn mount`.
        """,
      min: 1, max: nil,
      flags: [
        Flag(long: "ours", help: "take this workspace's side of the conflicted paths"),
        Flag(long: "theirs", help: "take main's side of the conflicted paths"),
        Flag(long: "path", value: "P", help: "mount: show only this folder of the repository"),
        Flag(long: "at", value: "N", help: "mount: start at this sequence instead of main"),
        Flag(long: "dangerous-full-download", help: "mount: a plain folder with every file downloaded"),
        Flag(long: "keep-downloaded", help: "mount, macOS: download every file and keep it"),
      ]),
    Spec(
      name: "add", group: "Workspaces", usage: "[-A] [--] <path>...",
      summary: "mark conflicted files resolved, as they are now",
      details: """
        There is no staging area, so this does only that: after you edit a conflicted file, `cairn add <path>` says it is the
        resolution. A path with no conflict is left alone and succeeds, so `cairn add .` is always safe.
        """,
      min: 0, max: nil,
      flags: [Flag(long: "all", short: "A", help: "every conflicted path (same as `.`)")]),
    Spec(
      name: "conflicts", group: "Workspaces", usage: "[--json] [--] [<path>...]",
      summary: "list the paths a sync left in conflict",
      details: """
        Like the unmerged paths of `cairn status`. Codes: UU both modified, AA both added, DU deleted by us, UD deleted by them.
        `--json` includes the blob ids of the base, ours and theirs; `cairn show :1:<path>` prints them.
        """,
      min: 0, max: nil, flags: [jsonFlag]),
    Spec(
      name: "unmount", group: "Workspaces", usage: "<folder>",
      summary: "remove a workspace (unpushed edits are lost with the folder)",
      min: 1, max: 1, flags: []),
    Spec(
      name: "workspaces", group: "Workspaces", usage: "[prune [--idle 7d] [--dry-run]]",
      summary: "list the workspaces on this machine, or prune idle ones",
      details: """
        `prune` removes the folder of every workspace unused for --idle (default: the policy's
        seven days) that holds nothing unpushed (no change, no conflicted sync, no ignored local
        file or folder), keeping its record: `cairn mount <repo> <folder>` with the same folder brings it
        back at once. A workspace with unpushed work stays and is reported. The daemon prunes
        once a day by itself.
        """,
      min: 0, max: 1,
      flags: [
        jsonFlag,
        Flag(long: "idle", value: "AGE", help: "prune: unused at least this long (3d, 12h, 90m)"),
        Flag(long: "dry-run", help: "prune: report what would go, remove nothing"),
      ]),
    Spec(
      name: "status", group: "Workspaces", usage: "[--json] [--] [<path>...]",
      summary: "show the workspace's base and its local changes",
      details: """
        There is no staging area: the changes are every file that differs from the base sequence.
        Lines are `M` (modified), `A` (added) or `D` (deleted) with the path from the repository root.
        Paths limit the listing to those paths and what is under them, relative to where you run it.
        """,
      min: 0, max: nil, flags: [jsonFlag]),
    Spec(
      name: "diff", group: "Workspaces", usage: "[--name-only | --name-status] [--] [<path>...]",
      summary: "show local changes against the base as a unified diff",
      details: """
        Like `git diff HEAD`: there is no staging area, so this is every change in the workspace.
        The output is git's format; `git apply` and `patch -p1` read it. Paths limit it to those
        paths and what is under them, relative to where you run it; use `--` before a path that
        starts with `-`. Use `cairn review <repo> <id>` for a pushed request's diff.
        """,
      min: 0, max: nil,
      flags: [
        Flag(long: "name-only", help: "list only the paths of changed files"),
        Flag(long: "name-status", help: "list changed files with M, A or D"),
      ]),
    Spec(
      name: "sync", aliases: ["merge", "pull"], group: "Workspaces", usage: "[--abort | --theirs] [--status] [--json]",
      summary: "move the workspace to current main, keeping local edits",
      details: """
        Like `git pull`. A path that changed here and on main in a way that does not merge is a conflict, written into the
        file as git does: text gets diff3 markers (`<<<<<<< main (seq N)`, `||||||| base`, `=======`, `>>>>>>> your change`),
        anything else keeps your version with both sides beside it as `path~ours` and `path~theirs`. The command lists each
        one and exits 1; `cairn status` shows it as unmerged until no marker or side file is left. Resolve by editing, then
        `cairn push`; `cairn checkout --ours|--theirs` takes one side whole. `--abort` undoes the sync.
        """,
      min: 0, max: 0,
      flags: [
        Flag(long: "abort", help: "return to how the workspace was before the sync that left conflicts"),
        Flag(long: "theirs", help: "take main's entire file or deletion for existing and new conflicts, keeping clean merges"),
        Flag(long: "status", help: "include the resulting workspace status, local changes and mount state"),
        jsonFlag,
      ]),
    Spec(
      name: "fetch", aliases: ["materialize"], group: "Workspaces", usage: "--all | [--] <path>...",
      summary: "download exact files or folders into the workspace",
      details: """
        Unlike `git fetch`, this downloads file contents, never history. A file path downloads exactly that file;
        a folder path downloads it recursively and remembers the promise, so later syncs keep files added or changed
        there readable. Name the paths you need. `--all` downloads the whole workspace and can be very large, so a
        bare `cairn fetch` is refused instead of looking hung while a whole monorepo comes down.
        """,
      min: 0, max: nil,
      flags: [Flag(long: "all", help: "download the whole workspace (explicit because it can be very large)")]),
    Spec(
      name: "pin", group: "Workspaces", usage: "[--remove] [--] [<folder>...]",
      summary: "keep folders local for offline use (the Cairn file system downloads on read anyway)",
      details: """
        Pinning downloads what the folders lack and keeps it: no cache trim removes it. It is a hint for
        working offline, never needed to read a file. Without folders, the whole workspace.
        """,
      min: 0, max: nil,
      flags: [Flag(long: "remove", help: "unpin the folders; their contents become ordinary cache")]),
    Spec(
      name: "convert", group: "Workspaces", usage: "--fskit | --plain",
      summary: "macOS 27: move this workspace onto the Cairn file system, or back to a plain folder",
      details: """
        --fskit: the folder moves (one rename) into the workspace's backing folder and the Cairn file system is
        mounted where it was: edits and downloaded files carry over, and every other file reads on demand.
        --plain: the volume is unmounted and the backing folder moves back; files never read stay placeholders.
        """,
      min: 0, max: 0,
      flags: [
        Flag(long: "fskit", help: "convert to the Cairn file system"),
        Flag(long: "plain", help: "convert back to a plain folder"),
      ]),
    Spec(
      name: "push", group: "Workspaces",
      usage: "[-m <title>] [--new | --to <id> | --on <id>] [--] [<path>...]",
      summary: "send local changes as a changeset request",
      details: """
        With no target it pushes to this workspace's request, or opens one. Paths (or --path, repeated
        or comma-separated) limit the push to those paths and what is under them, relative to where
        you run it, so one workspace's work can go out as several requests. A limited push to an
        existing request (--to, or this workspace's) revises only those paths: the request's other
        files stay as they are. Without paths the revision is every change here. Nothing to push
        is not an error.
        """,
      min: 0, max: nil,
      flags: [
        messageFlag,
        Flag(long: "description", value: "TEXT", help: "the request's description"),
        Flag(long: "new", help: "a new request beside the open ones"),
        Flag(long: "to", value: "ID", help: "another revision of request ID"),
        Flag(long: "on", value: "ID", help: "a new request stacked on request ID; it lands after it"),
        pathListFlag,
      ]),
    Spec(
      name: "revert", group: "Workspaces",
      usage: "<sequence | #request>... [--path P] [--no-push | --into <id>] [-m <title>]",
      summary: "undo landed changes on top of current main, as a new changeset request",
      details: """
        Builds the inverse of each landed sequence (or of the sequence a landed request #N landed as)
        on top of current main and opens it as a changeset request titled "Revert: <original title>",
        linked to what it reverts. Each touched file is merged three ways (base: the file as the change
        left it; ours: main now; theirs: the file before the change), so later edits to the same files
        survive. Several sequences revert as one request, newest first. Without a workspace it runs on
        the server; when it conflicts, it is written into the workspace you run it in: conflict markers
        in text files, `path~ours`/`path~theirs` beside anything else. Edit them away and `cairn push`.
        --no-push writes the result into this workspace as local edits (a later `cairn push` opens the
        request, titled and linked); --into adds it to an existing request of this workspace.
        """,
      min: 1, max: nil,
      flags: [
        Flag(long: "repo", value: "REPO", help: "the repository (default: this workspace's)"),
        pathListFlag,
        Flag(long: "no-push", help: "only write it into this workspace, as local edits"),
        Flag(long: "into", value: "ID", help: "push it as another revision of request ID"),
        messageFlag,
        Flag(long: "description", value: "TEXT", help: "the request's description"),
      ]),
    Spec(
      name: "reapply", aliases: ["cherry-pick"], group: "Workspaces",
      usage: "<sequence | #request>... [--path P] [--no-push | --into <id>] [-m <title>]",
      summary: "apply landed changes again on top of current main (a revert's original, for a revert)",
      details: """
        The same as `cairn revert`, the other way: each file goes from how it was before the change
        towards how the change left it, merged three ways onto current main. Reapplying a revert
        reapplies what it undid; reverting a revert gives the same files. The request is titled
        "Reapply: <original title>".
        """,
      min: 1, max: nil,
      flags: [
        Flag(long: "repo", value: "REPO", help: "the repository (default: this workspace's)"),
        pathListFlag,
        Flag(long: "no-push", help: "only write it into this workspace, as local edits"),
        Flag(long: "into", value: "ID", help: "push it as another revision of request ID"),
        messageFlag,
        Flag(long: "description", value: "TEXT", help: "the request's description"),
      ]),
    Spec(
      name: "keep-downloaded", group: "Workspaces", usage: "[on|off]",
      summary: "macOS: keep every file of this workspace downloaded",
      min: 0, max: 1, flags: []),
    Spec(
      name: "hydrate", group: "Workspaces", usage: "<path>",
      summary: "macOS: ask File Provider to download one item",
      details: "The path is relative to the repository root.",
      min: 1, max: 1, flags: []),
    Spec(
      name: "dedupe", group: "Workspaces", usage: "[--path P,Q] [--apply]",
      summary: "macOS: share APFS blocks between File Provider and backing copies",
      details: "A dry run unless --apply is given; files changed in the previous hour are skipped.",
      min: 0, max: 0,
      flags: [
        pathListFlag,
        Flag(long: "apply", help: "reclaim the space (the default only reports it)"),
        Flag(long: "min-age", value: "SECONDS", help: "skip files modified more recently than this (default 3600)"),
      ]),
    Spec(
      name: "cache", group: "Workspaces", usage: "[trim | limit [SIZE]] [--dry-run] [--limit SIZE]",
      summary: "report or trim this machine's blob store and snapshot lists",
      details: """
        Alone, reports what the cache holds and what a trim would free.
        `trim` removes snapshot lists no workspace needs, stray records, and the
        least recently used blobs while the store is over its limit or the volume
        is short of space; blobs open or named by a conflict stay.
        `limit` shows or sets the blob store's limit (like 4G or 512M).
        Workspace files are never touched.
        """,
      min: 0, max: 2,
      flags: [
        Flag(long: "dry-run", help: "trim: show what would go, remove nothing"),
        Flag(long: "limit", value: "SIZE", help: "trim: use this limit instead of the saved one"),
        Flag(
          long: "build-output",
          help: "trim: remove the workspaces' build output (untracked .build, DerivedData, node_modules, folders tagged CACHEDIR.TAG), idlest first; ignored folders stay"),
        Flag(long: "idle", value: "AGE", help: "trim --build-output: spare workspaces used within this (default 1h)"),
      ]),
    Spec(
      name: "daemon", group: "Workspaces", usage: "[restart]",
      summary: "run the workspace daemon in this terminal, or restart the background one",
      details: """
        Bare, runs the daemon in this terminal (it starts by itself otherwise).
        `restart` lets the running daemon finish its operations, stops it and starts the
        cairnd beside this command. Commands already restart a daemon that is older than
        them or signed in with another token; the daemon follows config.json's server by itself.
        """,
      min: 0, max: 1, flags: [jsonFlag]),
    // -- review --------------------------------------------------------------------------
    Spec(
      name: "changesets", aliases: ["prs"], group: "Review", usage: "<repo> [--state STATE]",
      summary: "list changeset requests",
      details: """
        STATE is open (review, queued and conflicted; the default), review, queued, conflicted, landed, abandoned or all.
        Text columns: id, state, revisions, approved/total files, author, title.
        """,
      min: 1, max: 1,
      flags: [Flag(long: "state", value: "STATE", help: "which requests to list (default open)"), jsonFlag]),
    Spec(
      name: "review", group: "Review", usage: "<repo> <id>",
      summary: "show a changeset request: its state, approvals and diff",
      details: "This only displays; `cairn approve` approves. The id may be written 12 or #12.",
      min: 2, max: 2, flags: [jsonFlag]),
    Spec(
      name: "comment", group: "Review", usage: "<repo> <id> <text> [--path P --line N]",
      summary: "comment on a changeset request, optionally on a line",
      min: 3, max: 3,
      flags: [
        Flag(long: "path", value: "P", help: "the file the comment is about"),
        Flag(long: "line", value: "N", help: "the line of that file"),
      ]),
    Spec(
      name: "approve", group: "Review", usage: "<repo> <id> [--path P,Q]",
      summary: "approve a changeset request (all its files, or the given paths)",
      details: "Report the request’s current review or landing state and any conflict task. A queued request may still be waiting on its base.",
      min: 2, max: 2, flags: [pathListFlag, jsonFlag]),
    Spec(
      name: "rebase", group: "Review", usage: "<repo> <id>",
      summary: "re-merge a changeset request onto current main, on the server",
      details: """
        Merges the request's latest revision onto main as it is now, path by path, with the lander's
        three-way rules, without a workspace. A clean merge is pushed as a new revision built on main
        (it goes back to review); a conflicted one changes nothing and lists each conflicted file with
        its conflict markers (main first, the request's lines last). To resolve those, `cairn sync`
        the request's workspace (or `cairn claim` its task) and edit the markers away.
        """,
      min: 2, max: 2, flags: [jsonFlag]),
    Spec(
      name: "abandon", group: "Review", usage: "<repo> <id>", summary: "abandon a changeset request",
      min: 2, max: 2, flags: []),
    Spec(
      name: "tasks", group: "Review", usage: "<repo> [--state open|all]",
      summary: "list conflict tasks for agents",
      min: 1, max: 1,
      flags: [Flag(long: "state", value: "STATE", help: "open (the default) or all"), jsonFlag]),
    Spec(
      name: "claim", group: "Review", usage: "<repo> <task> <folder> [--path P]",
      summary: "mount main with a conflicted request replayed onto it",
      details: """
        The request's version is the file and main's is `theirs`; resolve with `cairn add` or `cairn checkout --ours|--theirs`,
        then `cairn push` sends the resolution.
        """,
      min: 3, max: 3,
      flags: [Flag(long: "path", value: "P", help: "show only this folder")]),
    Spec(
      name: "resolve", group: "Workspaces", usage: "<path>... | <repo> <task> <folder>",
      summary: "mark conflicted files resolved (same as `add`)",
      details: "With a repository, a task number and a folder it is the older spelling of `cairn claim`.",
      min: 1, max: nil,
      flags: [Flag(long: "path", value: "P", help: "claim: show only this folder")]),
    // -- releases ------------------------------------------------------------------------
    Spec(
      name: "releases", group: "Releases", usage: "<repo>", summary: "list releases",
      min: 1, max: 1, flags: [jsonFlag]),
    Spec(
      name: "release", group: "Releases", usage: "<repo> <tag> <file>... [-m <title>]",
      summary: "make a release, or add files to an existing tag",
      details: "An existing tag gets the files added, replacing any of the same name.",
      min: 3, max: nil,
      flags: [
        messageFlag,
        Flag(long: "notes", value: "TEXT", help: "release notes"),
        Flag(long: "at", value: "N", help: "the sequence to cut at (default: main)"),
        Flag(long: "prerelease", help: "mark it a prerelease"),
      ]),
    Spec(
      name: "download", group: "Releases", usage: "<repo> <tag|latest> <file> [--out <path>]",
      summary: "download a release file",
      min: 3, max: 3,
      flags: [Flag(long: "out", value: "PATH", help: "where to write it (default: the file's name)")]),
    // -- mirrors -------------------------------------------------------------------------
    Spec(
      name: "mirrors", group: "Mirrors",
      usage: "<repo> [add <remote> | set <id> | sync <id> | remove <id>]",
      summary: "list, add, change or sync a repository's git mirrors",
      details: """
        Without a subcommand, lists the mirrors and the public key each repository must take \
        as a deploy key with write access. `add` mirrors the whole repository (or --path) to \
        <remote> (`owner/name` on GitHub, or any git URL); --allow-list publishes only what \
        that file lists. `set` changes one (--enable, --disable, --allow-list, --whole). A changed \
        rule file or history applies to commits made from then on; `cairn mirror regenerate` \
        makes the commits already on the remote again.
        """,
      min: 1, max: 3,
      flags: [
        jsonFlag,
        Flag(long: "path", value: "P", help: "add: the folder to mirror (default: the whole repository)"),
        Flag(long: "branch", value: "B", help: "add: the remote branch (default: main)"),
        Flag(long: "allow-list", value: "FILE", help: "add/set: publish only what this repository file lists"),
        Flag(long: "whole", help: "set: drop the allow list and publish the whole folder"),
        Flag(long: "from", value: "start|now", help: "add: replay the whole history (start, default) or begin at main"),
        Flag(long: "history", value: "windowed|backported", help: "add/set: one commit per occupied clock-aligned window, or per published landing"),
        Flag(long: "window-minutes", value: "N", help: "add/set: a windowed mirror's window, minutes dividing the hour (default 5)"),
        Flag(long: "push-as", value: "ACCOUNT", help: "add: push with this account's GitHub token (me: yours)"),
        Flag(long: "enable", help: "set: turn the mirror on"),
        Flag(long: "disable", help: "set: turn the mirror off"),
      ]),
    Spec(
      name: "mirror", group: "Mirrors",
      usage: "regenerate <repo> <id> --reason <text> [--history windowed|backported] [--dry-run | --confirm]",
      summary: "(admin) regenerate a mirror's whole history under its rule file and replace its branch",
      details: """
        Makes the mirror's history again from its first sequence under its rule file as it is now, \
        so a new exclude, publish, route or from-start rule reaches every past commit. --dry-run \
        builds it and reports how many commits change, which paths lose versions and the new head, \
        pushing nothing. Otherwise --confirm is required: the remote branch is force-replaced, \
        leased on the head the server finds, and every clone of it must reset to the new history. \
        Only repository admins may run it. Waits for the mirror's server to finish and prints its \
        report; interrupting the command stops the waiting, not the regeneration.
        """,
      min: 3, max: 3,
      flags: [
        jsonFlag,
        Flag(long: "reason", value: "TEXT", help: "why: recorded with the forced push (required)"),
        Flag(long: "history", value: "windowed|backported", help: "switch the mirror's history as part of the run"),
        Flag(long: "dry-run", help: "report what would change and push nothing"),
        Flag(long: "confirm", help: "replace the remote branch's history"),
      ]),
    // -- accounts, servers, agents -------------------------------------------------------
    Spec(
      name: "login", group: "Accounts and servers",
      usage: "--browser [<server>] | --alight [--account ID] [<server>] | <server>[,<server>...] <token>",
      summary: "sign in to a server",
      details: """
        Never prompts. With a token it checks it and saves it; an Alight API key (alk_…) with Cairn scopes
        works as a token. --browser opens the website and waits up to ten minutes for a person to approve;
        --alight uses the device account in the Alight distribution. The standalone client opens
        the website. The CAIRN_SERVER and CAIRN_TOKEN environment variables override what is saved.
        """,
      min: 0, max: 2,
      flags: [
        Flag(long: "browser", help: "authorize from the Cairn website"),
        Flag(long: "alight", help: "sign in with Alight Account"),
        Flag(long: "account", value: "ID", help: "use this exact Alight device account"),
      ]),
    Spec(
      name: "account", group: "Accounts and servers", usage: "add <name> [--role member|agent]",
      summary: "create an account; its token is printed once",
      details: """
        Any account adds an agent account it owns with --role agent; admins also add member
        accounts. Re-adding an agent name you own rotates its key.
        """,
      min: 2, max: 2,
      flags: [Flag(long: "role", value: "ROLE", help: "member (the default) or agent")]),
    Spec(
      name: "cluster", group: "Accounts and servers", usage: "status | add <id> <url> | remove <id>",
      summary: "(admin) show or change the group of servers",
      details: "Start a new server first, with CAIRN_MEMBERS naming the group.",
      min: 1, max: 3, flags: [jsonFlag]),
    Spec(
      name: "agent", group: "Accounts and servers",
      usage: "<repo> [--command CMD] [--once] [--interval SECS] [--path P] [--work DIR]",
      summary: "take conflict tasks and push resolutions",
      details: "Runs Claude Code by default, or --command; run it under an agent account with its own CAIRN_HOME.",
      min: 1, max: 1,
      flags: [
        Flag(long: "command", value: "CMD", help: "the shell command to run in the workspace"),
        Flag(long: "once", help: "take what is open and stop"),
        Flag(long: "interval", value: "SECS", help: "polling interval (default 30)"),
        Flag(long: "path", value: "P", help: "limit workspaces to one folder"),
        Flag(long: "work", value: "DIR", help: "where task workspaces are mounted"),
      ]),
    // -- offline -------------------------------------------------------------------------
    Spec(
      name: "transport", group: "Offline exchange",
      usage: "export <repo> <archive.tar.zst> [--from N] [--at N] | submit <repo> <patch.tar.zst>",
      summary: "export a repository to an archive, or submit a patch archive",
      min: 1, max: 3,
      flags: [
        Flag(long: "from", value: "N", help: "export only what changed since this sequence"),
        atFlag,
      ]),
    Spec(
      name: "offline", group: "Offline exchange",
      usage: "unpack <archive.tar.zst> <folder> | patch <folder> <patch.tar.zst> -m <title>",
      summary: "unpack an archive, or write a patch from a folder (no network)",
      min: 1, max: 3,
      flags: [
        messageFlag,
        Flag(long: "description", value: "TEXT", help: "the patch's description"),
      ]),
  ]
}
