import ArgumentParser
import Foundation
import KCodeCore

/// `kcode kios`: the KiOS framework tree — where it is, what it holds,
/// and building it into a real `.sdk` whose `usr/lib/kios` every build
/// can alias against.
struct Kios: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "kios",
    abstract: "Locate and build the KiOS framework tree.",
    subcommands: [KiosPath.self, KiosList.self, KiosBuild.self],
    defaultSubcommand: KiosPath.self
  )

  /// The tree for a `--tree`/`KCODE_KIOS`/`kcode.klist`/ancestor lookup,
  /// or a thrown error when none is found.
  static func tree(_ option: String?) throws -> KiosTree {
    if let option { return try locate(at: option) }
    let package = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let config = try ProjectConfig.load(for: package)
    if let tree = KiosTree.locate(from: package, config: config) { return tree }
    throw KCodeError.invalidArgument(
      "no KiOS tree found; pass --tree, set KCODE_KIOS, or run inside a workspace that has one"
    )
  }

  /// A tree at an explicit path, or a thrown error.
  static func locate(at path: String) throws -> KiosTree {
    guard let tree = KiosTree(at: URL(fileURLWithPath: path)) else {
      throw KCodeError.invalidArgument(
        "\(path) is not a KiOS tree: it holds no K* packages"
      )
    }
    return tree
  }
}

/// `kcode kios path`: where the located KiOS tree is.
struct KiosPath: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "path",
    abstract: "Print the KiOS tree's location."
  )

  @Option(help: "An explicit tree location.")
  var tree: String?

  func run() throws {
    print(try Kios.tree(tree).url.path)
  }
}

/// `kcode kios list`: the framework packages in the tree.
struct KiosList: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "list",
    abstract: "List the framework packages in the KiOS tree."
  )

  @Option(help: "An explicit tree location.")
  var tree: String?

  @Flag(help: "Print the list as JSON.")
  var json = false

  func run() throws {
    let packages = try Kios.tree(tree).packages.map(\.lastPathComponent)
    if json {
      try JSON.write(packages, to: Console { print($0) })
      return
    }
    for package in packages {
      print("  \(package)")
    }
    print("\(packages.count) packages")
  }
}

/// `kcode kios build`: builds every framework package and collects its
/// modules into an SDK — `~/.kcode/SDKs/KiOS.sdk` by default, which
/// `kcode sdk list` and `--sdk kios` pick up immediately.
struct KiosBuild: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "build",
    abstract: "Build the KiOS tree into a .sdk."
  )

  @Option(help: "An explicit tree location.")
  var tree: String?

  @Option(name: [.long, .customLong("sdk")], help: "Where the SDK goes (default: ~/.kcode/SDKs/KiOS.sdk).")
  var out: String?

  @Option(help: "Toolchain to build with.")
  var toolchain: String?

  @Option(name: .shortAndLong, help: "Debug or Release (default: Debug).")
  var configuration: String?

  @Option(help: "SwiftPM build system: native, swiftbuild or xcode (default: SwiftPM's default).")
  var buildSystem: String?

  @Option(help: "Maximum number of concurrent build jobs (SwiftPM's --jobs).")
  var jobs: String?

  @Option(
    name: .customLong("Xswiftc"), parsing: .unconditionalSingleValue,
    help: "A flag for the Swift compiler, for every package (repeat for more).")
  var swiftFlags: [String] = []

  @Option(
    name: .customLong("Xcc"), parsing: .unconditionalSingleValue,
    help: "A flag for the C compiler, for every package (repeat for more).")
  var cFlags: [String] = []

  @Option(
    name: .customLong("exclude"),
    help: "A framework package to leave out of the graph, such as KwiftData (repeat for more).")
  var excluded: [String] = []

  @Option(
    name: .customLong("only"),
    help: "Build only this framework package and the KiOS packages it depends on (repeat for more).")
  var included: [String] = []

  @Option(
    help: "Where the build is headed, as an xcodebuild -destination specifier (default: the host). A cross build's modules land in usr/lib/kios/<triple>.")
  var destination: String?

  @Flag(help: "Typecheck Swift targets and stage only their module interfaces, omitting object archives.")
  var emitModuleOnly = false

  func run() async throws {
    let tree = try Kios.tree(tree)
    let sdk = out.map(URL.init(fileURLWithPath:))
      ?? SDKStore().directory.appending(path: "KiOS.sdk", directoryHint: .isDirectory)
    let driver = SwiftPMDriver()
    let configuration = try BuildConfiguration(argument: configuration ?? "Debug")
    let parsedBuildSystem = try buildSystem.map(BuildSystem.init(argument:))
    let buildDestination = try destination.map(Destination.init(specifier:))
    var jobCount: Int?
    if let jobs {
      guard let parsed = Int(jobs), parsed > 0 else {
        throw KCodeError.invalidArgument("--jobs must be a positive integer, not `\(jobs)`")
      }
      jobCount = parsed
    }
    let flags = swiftFlags.flatMap { ["-Xswiftc", $0] } + cFlags.flatMap { ["-Xcc", $0] }
    let target = buildDestination?.targetTriple ?? "the host"
    let excludedNames = Set(excluded)
    let includedNames = included.isEmpty ? nil : Set(included)
    let incompleteNames = try tree.incompletePackageDirectories(including: includedNames).map(\.lastPathComponent)
    let knownNames = Set(tree.packages.map(\.lastPathComponent) + incompleteNames)
    let unknown = (excluded + included).filter { name in !knownNames.contains(name) }
    guard unknown.isEmpty else {
      throw ValidationError("not packages of the tree: \(unknown.joined(separator: ", "))")
    }
    let contradictory = excludedNames.intersection(Set(included))
    guard contradictory.isEmpty else {
      throw ValidationError("packages cannot be both included and excluded: \(contradictory.sorted().joined(separator: ", "))")
    }
    try tree.requireCompletePackagesForBuild(excluding: excludedNames, including: includedNames)
    let selection = included.isEmpty ? "\(tree.packages.count) packages" : "\(Set(included).count) requested packages"
    print("Building \(selection) (\(configuration.rawValue), \(target)) from \(tree.url.path) into \(sdk.path)")
    let built = try await tree.build(
      into: sdk, using: driver, configuration: configuration, buildSystem: parsedBuildSystem,
      toolchain: toolchain, extraSwiftFlags: flags, excluding: excludedNames,
      including: includedNames, jobs: jobCount, destination: buildDestination,
      emitModuleOnly: emitModuleOnly)
    print("Built \(built.count) packages; SDK at \(sdk.path)")
  }
}
