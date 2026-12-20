import Testing

@testable import CairnExternalFramework

/// The `cli.rs` parse tests, ported one to one.
@Suite("cli")
struct CliTests {
  @Test func syncRequiresAnUnambiguousPreference() throws {
    let sync = try spec("sync")
    #expect(try run(sync, ["--theirs"]).has("theirs"))
    #expect(try run(sync, ["--theirs", "--json"]).has("json"))
    #expect(try run(sync, ["--theirs", "--status", "--json"]).has("status"))
    #expect(throws: UsageError.self) { try Cli.parse(sync, ["--abort", "--theirs"]) }
  }

  private func diffSpec() throws -> Cli.Spec {
    try #require(Cli.find("diff"))
  }

  private func spec(_ name: String) throws -> Cli.Spec {
    try #require(Cli.find(name))
  }

  private func run(_ spec: Cli.Spec, _ text: [String]) throws -> Cli.Args {
    switch try Cli.parse(spec, text) {
    case .run(let args):
      return args
    case .help:
      Issue.record("asked for help")
      return Cli.Args()
    }
  }

  @Test func testDoubleDashSeparatesPaths() throws {
    var args = try run(diffSpec(), ["--", "a/b.txt", "-odd"])
    #expect(args.positional == ["a/b.txt", "-odd"])
    args = try run(diffSpec(), ["--name-only", "--", "a/b.txt"])
    #expect(args.has("name-only"))
    #expect(args.positional == ["a/b.txt"])
  }

  @Test func testUnknownFlagsAreErrorsWithAHint() throws {
    do {
      _ = try Cli.parse(diffSpec(), ["--cached"])
      Issue.record("expected UsageError")
    } catch let error as UsageError {
      #expect(error.message.contains("unknown flag `--cached`"), "\(error)")
      #expect(error.message.contains("no staging area"), "\(error)")
    }
    #expect(throws: (any Error).self) { try Cli.parse(diffSpec(), ["-z"]) }
  }

  @Test func testValuesComeInEverySpelling() throws {
    let push = try spec("push")
    #expect(try run(push, ["-m", "title"]).value("message") == "title")
    #expect(try run(push, ["-mtitle"]).value("message") == "title")
    #expect(try run(push, ["--message=title"]).value("message") == "title")
    #expect(
      try run(push, ["--path", "a,b", "--path=c"]).list("path") == ["a", "b", "c"])
    #expect(throws: (any Error).self) { try Cli.parse(push, ["-m"]) }
    #expect(throws: (any Error).self) { try Cli.parse(push, ["--new=1"]) }
  }

  @Test func testPushHelpNeverPushes() throws {
    let push = try spec("push")
    for text in [
      ["--help"], ["-h"], ["--new", "--help"],
      ["--to", "420", "--path", "a", "--help"], ["-m", "--help"],
      ["--path", "-h"],
    ] {
      guard case .help = try Cli.parse(push, text) else {
        Issue.record("\(text) did not ask for help")
        continue
      }
    }
    // After `--` it is a path like any other.
    #expect(try run(push, ["--", "--help"]).positional == ["--help"])
  }

  @Test func testRepeatedAndCommaSeparatedPathsAddUp() throws {
    let push = try spec("push")
    let args = try run(
      push, ["--new", "--path", "a", "--path", "b/c", "--path=d,e", "-m", "t"])
    #expect(args.list("path") == ["a", "b/c", "d", "e"])
    #expect(try run(push, ["--path", "a,b,c"]).list("path") == ["a", "b", "c"])
    let approve = try spec("approve")
    #expect(
      try run(approve, ["tessera", "1", "--path", "x", "--path", "y"]).list("path")
        == ["x", "y"])
  }

  @Test func testArgumentCountsAreChecked() throws {
    let cat = try spec("cat")
    #expect(throws: (any Error).self) { try Cli.parse(cat, ["repo"]) }
    #expect(throws: (any Error).self) { try Cli.parse(cat, ["repo", "a", "b"]) }
    #expect(try run(cat, ["repo", "a"]).get(1) == "a")
  }

  @Test func testHelpIsASuccessForEveryCommand() throws {
    for spec in Cli.commands {
      guard case .help = try Cli.parse(spec, ["--help"]) else {
        Issue.record("\(spec.name): --help did not ask for help")
        continue
      }
      let text = Cli.help(spec)
      for flag in spec.flags {
        #expect(
          text.contains("--\(flag.long)"),
          "\(spec.name) help lacks --\(flag.long)")
      }
    }
  }

  @Test func testFetchRequiresAnExplicitScopeShape() throws {
    let fetch = try spec("fetch")
    #expect(try run(fetch, ["--all"]).has("all"))
    #expect(try run(fetch, ["Sources/main.swift"]).positional == ["Sources/main.swift"])
    #expect(Cli.find("materialize")?.name == "fetch")
    let help = Cli.help(fetch)
    #expect(help.contains("--all"))
  }

  @Test func testNamesAndAliasesAreUnique() throws {
    var seen = Set<String>()
    for spec in Cli.commands {
      for name in [spec.name] + spec.aliases {
        #expect(seen.insert(name).inserted, "\(name) is listed twice")
      }
    }
  }

  @Test func testShortFlagsAreUniqueWithinACommand() throws {
    for spec in Cli.commands {
      let shorts = spec.flags.compactMap { $0.short }
      #expect(
        shorts.count == Set(shorts).count, "\(spec.name)")
    }
  }

  @Test func testMirrorRegenerateTakesTheRepositoryTheMirrorAndItsSafeguards() throws {
    let mirror = try spec("mirror")
    let args = try run(
      mirror, ["regenerate", "tessera", "1", "--reason", "rules changed", "--history", "backported", "--dry-run"])
    #expect(args.positional == ["regenerate", "tessera", "1"])
    #expect(args.value("reason") == "rules changed")
    #expect(args.value("history") == "backported")
    #expect(args.has("dry-run"))
    #expect(!args.has("confirm"))
    #expect(try run(mirror, ["regenerate", "tessera", "1", "--reason=x", "--confirm"]).has("confirm"))
    #expect(throws: UsageError.self) { try Cli.parse(mirror, ["regenerate", "tessera"]) }
    // `--force` is not how a history is replaced.
    #expect(throws: UsageError.self) { try Cli.parse(mirror, ["regenerate", "tessera", "1", "--force"]) }
  }
}
