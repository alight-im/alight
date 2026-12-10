import Foundation

private struct LexicographicMinHeap {
  private var elements: [String] = []

  var isEmpty: Bool { elements.isEmpty }

  mutating func insert(_ element: String) {
    elements.append(element)
    var child = elements.count - 1
    while child > 0 {
      let parent = (child - 1) / 2
      guard elements[child] < elements[parent] else { return }
      elements.swapAt(child, parent)
      child = parent
    }
  }

  mutating func removeMin() -> String? {
    guard let first = elements.first else { return nil }
    if elements.count == 1 {
      elements.removeAll(keepingCapacity: true)
      return first
    }
    let last = elements.removeLast()
    elements[0] = last
    var parent = 0
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var smallest = parent
      if left < elements.count, elements[left] < elements[smallest] { smallest = left }
      if right < elements.count, elements[right] < elements[smallest] { smallest = right }
      guard smallest != parent else { break }
      elements.swapAt(parent, smallest)
      parent = smallest
    }
    return first
  }
}

/// Builds the objects that execute portable framework-image registration entry points.
///
/// KiOS framework objects are ordinarily linked from static archives. A category-only object can
/// therefore have no symbol reference from client code even though loading its image must attach
/// the category before program code runs. Frameworks expose their image metadata through a C entry
/// point named `_kiosPortableImageLoad<Module>`, where the suffix is the KiOS module name. After
/// the framework archive is written KCode scans its defined symbols, orders them so local package
/// dependencies register before their dependent framework images, emits one small constructor
/// object calling those entry points and one companion object carrying weak no-op fallback
/// definitions, then stages both beside the archives. The objects are direct linker inputs, so
/// their constructors and definitions are not themselves subject to archive-member extraction.
/// Because a weak fallback definition is already present before the framework archive is scanned,
/// the entry-point reference does not extract an archive member by itself. When client code causes
/// a framework image object to be linked, its strong registration entry point overrides the weak
/// fallback and the constructor runs that image's registration. Object formats without weak
/// definitions use the platform's alternate-name fallback for the same non-extracting binding.
enum KiosPortableImageBootstrap {
  /// The constructor object staged in each KiOS module directory.
  static let objectName = "KiosPortableImageBootstrap.o"
  /// The weak fallback-definition object staged beside the constructor object.
  static let fallbackObjectName = "KiosPortableImageBootstrapFallbacks.o"
  /// The stamp recording the destination, registration entry points, and exact generated sources.
  static let stampName = "KiosPortableImageBootstrap.stamp"
  /// The prefix of the framework entry-point contract.
  static let registrationPrefix = "_kiosPortableImageLoad"
  /// The runtime entry point that begins the registration phase shared by all linked images.
  static let registrationBeginSymbol = "_kiosPortableImageRegistrationBegin"
  /// The runtime entry point that ends registration and invokes the batch's load callbacks.
  static let registrationCommitSymbol = "_kiosPortableImageRegistrationCommit"

  /// Parses one symbol-table line into a registration entry-point symbol. Apple object symbols
  /// carry one additional leading underscore at the machine-symbol layer; the source-level entry
  /// point already begins with an underscore, so exactly one prefix character is removed there.
  static func registrationSymbol(inNMLine line: String, appleObjectFormat: Bool) -> String? {
    let fields = line.split { $0.isWhitespace }
    guard var symbol = fields.last.map(String.init) else { return nil }
    if appleObjectFormat, symbol.hasPrefix("_") {
      symbol.removeFirst()
    }
    guard symbol.hasPrefix(registrationPrefix), symbol.count > registrationPrefix.count else {
      return nil
    }
    guard symbol.allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber }) else { return nil }
    return symbol
  }

  /// The sorted unique registration symbols in a complete symbol-table rendering.
  static func registrationSymbols(inNMOutput lines: [String], appleObjectFormat: Bool) -> [String] {
    var symbols = Set<String>()
    for line in lines {
      if let symbol = registrationSymbol(inNMLine: line, appleObjectFormat: appleObjectFormat) {
        symbols.insert(symbol)
      }
    }
    return symbols.sorted()
  }

  /// The symbols with duplicates removed while preserving their first-seen order.
  static func uniqueRegistrationSymbolsPreservingOrder(_ symbols: [String]) -> [String] {
    var seen = Set<String>()
    var ordered: [String] = []
    for symbol in symbols where seen.insert(symbol).inserted {
      ordered.append(symbol)
    }
    return ordered
  }

  /// Orders registration symbols so a module's dependency registration executes before the dependent module.
  ///
  /// `packageDependencies` maps a KiOS package or module name to its direct local package dependencies. Only
  /// edges whose endpoints both have registration entry points participate; system-library dependencies and
  /// modules without object-model metadata therefore do not affect the order. Alphabetical order breaks ties,
  /// preserving the deterministic fallback used when no dependency edge constrains two images. A cyclic or
  /// otherwise incomplete graph appends the remaining registrations alphabetically rather than dropping them.
  static func dependencyOrderedRegistrationSymbols(
    _ symbols: [String],
    packageDependencies: [String: [String]]
  ) -> [String] {
    let inputSymbols = uniqueRegistrationSymbolsPreservingOrder(symbols)
    var moduleBySymbol: [String: String] = [:]
    var symbolByModule: [String: String] = [:]
    for symbol in inputSymbols {
      let module = String(symbol.dropFirst(registrationPrefix.count))
      moduleBySymbol[symbol] = module
      symbolByModule[module] = symbol
    }
    let modules = inputSymbols.compactMap { moduleBySymbol[$0] }
    let presentModules = Set(modules)
    var dependents: [String: Set<String>] = [:]
    var indegree = Dictionary(uniqueKeysWithValues: modules.map { ($0, 0) })
    for module in modules {
      for dependency in packageDependencies[module] ?? [] where dependency != module && presentModules.contains(dependency) {
        if dependents[dependency, default: []].insert(module).inserted {
          indegree[module, default: 0] += 1
        }
      }
    }

    var available = LexicographicMinHeap()
    for module in modules where (indegree[module] ?? 0) == 0 {
      available.insert(module)
    }
    var orderedModules: [String] = []
    while let module = available.removeMin() {
      orderedModules.append(module)
      for dependent in dependents[module] ?? [] {
        indegree[dependent, default: 0] -= 1
        if (indegree[dependent] ?? 0) == 0 {
          available.insert(dependent)
        }
      }
    }
    if orderedModules.count < modules.count {
      let emitted = Set(orderedModules)
      orderedModules.append(contentsOf: modules.filter { !emitted.contains($0) }.sorted())
    }
    return orderedModules.compactMap { symbolByModule[$0] }
  }

  /// The constructor source for `symbols`. Calls preserve the input order after duplicate removal. KCode supplies
  /// dependency order when the package graph is known, so dependent framework images register after the images
  /// they reference even though a static link has no dynamic-image load order of its own. The runtime's begin and
  /// commit entry points bracket the whole sequence: registration in every linked image finishes before any class
  /// or category load callback in that batch executes.
  static func constructorCSource(registrationSymbols symbols: [String]) -> String {
    let orderedSymbols = uniqueRegistrationSymbolsPreservingOrder(symbols)
    let boundarySymbols = [registrationBeginSymbol, registrationCommitSymbol]
    var declarations: [String] = []
    var entries: [String] = []
    for symbol in boundarySymbols {
      declarations.append("extern void \(symbol)(void);")
      declarations.append("#if defined(_WIN32) && defined(_MSC_VER)")
      declarations.append(
        "#pragma comment(linker, \"/alternatename:\(symbol)=kiosPortableImageFallback\(symbol)\")")
      declarations.append("#endif")
    }
    entries.append(
      "static void (*volatile kiosPortableImageRegistrationBeginEntry)(void) = \(registrationBeginSymbol);")
    entries.append(
      "static void (*volatile kiosPortableImageRegistrationCommitEntry)(void) = \(registrationCommitSymbol);")
    for (index, symbol) in orderedSymbols.enumerated() {
      declarations.append("extern void \(symbol)(void);")
      declarations.append("#if defined(_WIN32) && defined(_MSC_VER)")
      declarations.append(
        "#pragma comment(linker, \"/alternatename:\(symbol)=kiosPortableImageFallback\(symbol)\")")
      declarations.append("#endif")
      entries.append("static void (*volatile kiosPortableImageEntry\(index))(void) = \(symbol);")
    }

    var calls: [String] = [
      "  if (kiosPortableImageRegistrationBeginEntry != 0) { kiosPortableImageRegistrationBeginEntry(); }",
    ]
    for index in orderedSymbols.indices {
      calls.append(
        "  if (kiosPortableImageEntry\(index) != 0) { kiosPortableImageEntry\(index)(); }")
    }
    calls.append(
      "  if (kiosPortableImageRegistrationCommitEntry != 0) { kiosPortableImageRegistrationCommitEntry(); }")
    let body = calls.joined(separator: "\n")

    return """
    /* Generated by KCode: execute portable framework-image registration before program entry. */
    \(declarations.joined(separator: "\n"))

    \(entries.joined(separator: "\n"))

    #if defined(_WIN32) && defined(_MSC_VER)
    static void kiosPortableImageBootstrap(void) {
    \(body)
    }
    static void (*volatile kiosPortableImageBootstrapPointer)(void)
      __attribute__((section(".CRT$XCU"), used)) = kiosPortableImageBootstrap;
    #else
    __attribute__((constructor))
    static void kiosPortableImageBootstrap(void) {
    \(body)
    }
    #endif

    """
  }

  /// The companion fallback definitions for `symbols`. They are weak on object formats that
  /// support weak definitions, so a strong registration entry point in an extracted framework
  /// object replaces them. Windows object files instead use a distinct fallback definition named by
  /// the constructor object's alternate-name linker directive.
  static func fallbackCSource(registrationSymbols symbols: [String]) -> String {
    let orderedSymbols = uniqueRegistrationSymbolsPreservingOrder(
      [registrationBeginSymbol, registrationCommitSymbol] + symbols)
    var definitions: [String] = []
    for symbol in orderedSymbols {
      definitions.append("#if defined(_WIN32) && defined(_MSC_VER)")
      definitions.append("void kiosPortableImageFallback\(symbol)(void) {}")
      definitions.append("#else")
      definitions.append("__attribute__((weak))")
      definitions.append("void \(symbol)(void) {}")
      definitions.append("#endif")
    }

    return """
    /* Generated by KCode: satisfy unused portable-image entry points without extracting archives. */
    \(definitions.joined(separator: "\n"))

    """
  }

  /// The symbol-table command used for discovery. `llvm-nm` is required because its archive and
  /// object-format behavior is the same across the hosts KCode runs on. `KCODE_NM` is the explicit
  /// override for unusual toolchain layouts.
  static func symbolTableCommand(
    archive: URL,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Command {
    let nm = environment["KCODE_NM"].flatMap { $0.isEmpty ? nil : $0 }
      ?? KiosArchives.toolBesideSwift(["llvm-nm", "llvm-nm.exe"], swiftExecutable: swiftExecutable)
      ?? environment["PATH"].flatMap { ExecutableLocator.find("llvm-nm", path: $0) }
      ?? "llvm-nm"
    return Command(
      executable: nm,
      arguments: ["--defined-only", "--extern-only", archive.path])
  }

  /// Discovers registration entry points defined by `archive`, streaming the symbol table rather
  /// than materializing it. Only matching symbols are retained.
  static func discoverRegistrationSymbols(
    in archive: URL,
    appleObjectFormat: Bool,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws -> [String] {
    let command = symbolTableCommand(
      archive: archive,
      swiftExecutable: swiftExecutable,
      environment: environment)
    var symbols = Set<String>()
    let status = try await ProcessRunner.run(command) { line in
      if let symbol = registrationSymbol(inNMLine: line, appleObjectFormat: appleObjectFormat) {
        symbols.insert(symbol)
      }
    }
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
    return symbols.sorted()
  }

  /// Whether KCode itself is running on Windows. Host compilation follows the host object format.
  static var hostIsWindows: Bool {
    #if os(Windows)
    return true
    #else
    return false
    #endif
  }

  /// Whether a bootstrap compile needs Microsoft's language extensions for its constructor section
  /// and alternate-name linker directive. An explicit triple decides cross compilation; otherwise a
  /// Windows host compiler is compiling for its native MSVC-compatible object format.
  static func needsMSVCCompatibility(targetTriple: String?, hostIsWindows: Bool) -> Bool {
    if let targetTriple {
      return targetTriple.contains("windows") && targetTriple.contains("msvc")
    }
    return hostIsWindows
  }

  /// The compile command for one bootstrap object. The source has no library dependencies, so a
  /// target triple is enough for cross compilation and no platform SDK is needed. MSVC object format
  /// enables Microsoft's language extensions so the linker directive is emitted while staying in
  /// Clang's path-portable driver mode. `KCODE_CC` is the explicit compiler override for unusual
  /// toolchain layouts.
  static func compileCommand(
    source: URL,
    object: URL,
    targetTriple: String?,
    swiftExecutable: String?,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Command {
    let needsMSVC = needsMSVCCompatibility(
      targetTriple: targetTriple,
      hostIsWindows: hostIsWindows)
    let compilerNames = ["clang", "clang.exe"]
    let compiler = environment["KCODE_CC"].flatMap { $0.isEmpty ? nil : $0 }
      ?? KiosArchives.toolBesideSwift(compilerNames, swiftExecutable: swiftExecutable)
      ?? environment["PATH"].flatMap { ExecutableLocator.find(compilerNames[0], path: $0) }
      ?? compilerNames[0]
    var arguments: [String] = []
    if let targetTriple {
      arguments.append("--target=\(targetTriple)")
    }
    if needsMSVC {
      arguments += ["-fms-extensions", "-fms-compatibility"]
    }
    arguments += ["-ffreestanding", "-c", source.path, "-o", object.path]
    return Command(executable: compiler, arguments: arguments)
  }

  /// The reuse stamp for one destination, registration set, and exact generated sources.
  static func stampText(
    destination: Destination?,
    symbols: [String],
    constructorSourceText: String,
    fallbackSourceText: String
  ) -> String {
    let orderedSymbols = uniqueRegistrationSymbolsPreservingOrder(symbols)
    var fields = [destination?.targetTriple ?? "host"] + orderedSymbols
    fields += ["", constructorSourceText, "", fallbackSourceText]
    return fields.joined(separator: "\n") + "\n"
  }

  /// Installs or removes the bootstrap objects for one framework archive. `packageDependencies` is the
  /// framework-set graph used to order registration calls. When the ordered registration set and destination
  /// are unchanged the existing objects are retained: they have no copy of framework code, so implementation
  /// changes inside the archive do not invalidate them.
  static func install(
    frameworkArchive: URL,
    productsDirectory: URL,
    moduleDirectory: URL,
    destination: Destination?,
    appleObjectFormat: Bool,
    swiftExecutable: String?,
    packageDependencies: [String: [String]] = [:],
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) async throws {
    let object = moduleDirectory.appending(path: objectName)
    let fallbackObject = moduleDirectory.appending(path: fallbackObjectName)
    let stamp = moduleDirectory.appending(path: stampName)

    func removeArtifacts() throws {
      for artifact in [object, fallbackObject, stamp] where FileManager.default.fileExists(atPath: artifact.path) {
        try FileManager.default.removeItem(at: artifact)
      }
    }

    guard FileManager.default.fileExists(atPath: frameworkArchive.path) else {
      try removeArtifacts()
      return
    }

    let discoveredSymbols = try await discoverRegistrationSymbols(
      in: frameworkArchive,
      appleObjectFormat: appleObjectFormat,
      swiftExecutable: swiftExecutable,
      environment: environment)
    let symbols = dependencyOrderedRegistrationSymbols(
      discoveredSymbols,
      packageDependencies: packageDependencies)
    guard !symbols.isEmpty else {
      try removeArtifacts()
      return
    }

    let constructorSourceText = constructorCSource(registrationSymbols: symbols)
    let fallbackSourceText = fallbackCSource(registrationSymbols: symbols)
    let stampText = Self.stampText(
      destination: destination,
      symbols: symbols,
      constructorSourceText: constructorSourceText,
      fallbackSourceText: fallbackSourceText)
    if FileManager.default.fileExists(atPath: object.path),
       FileManager.default.fileExists(atPath: fallbackObject.path),
       (try? String(contentsOf: stamp, encoding: .utf8)) == stampText {
      return
    }

    try FileManager.default.createDirectory(at: productsDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: moduleDirectory, withIntermediateDirectories: true)
    let constructorSource = productsDirectory.appending(path: "KiosPortableImageBootstrap.c")
    let fallbackSource = productsDirectory.appending(path: "KiosPortableImageBootstrapFallbacks.c")
    try Data(constructorSourceText.utf8).write(to: constructorSource)
    try Data(fallbackSourceText.utf8).write(to: fallbackSource)
    for artifact in [object, fallbackObject] where FileManager.default.fileExists(atPath: artifact.path) {
      try FileManager.default.removeItem(at: artifact)
    }

    let compilations = [
      (constructorSource, object),
      (fallbackSource, fallbackObject),
    ]
    for (source, output) in compilations {
      let command = compileCommand(
        source: source,
        object: output,
        targetTriple: destination?.targetTriple,
        swiftExecutable: swiftExecutable,
        environment: environment)
      _ = try await ProcessRunner.output(of: command)
    }
    for output in [object, fallbackObject] {
      guard FileManager.default.fileExists(atPath: output.path) else {
        throw KCodeError.artifactMissing(output.path)
      }
    }
    try Data(stampText.utf8).write(to: stamp)
  }
}
