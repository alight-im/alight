import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS aggregate archives")
struct KiosArchiveTests {
  /// A throwaway products/module directory pair.
  struct Fixture {
    let root: URL
    let products: URL
    let modules: URL

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "kcode-archives-\(UUID().uuidString)", directoryHint: .isDirectory)
      products = root.appending(path: "products", directoryHint: .isDirectory)
      modules = root.appending(path: "modules", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
    }

    /// Adds a native-build object under `<module>.build`.
    @discardableResult
    func addNativeObject(_ module: String, _ name: String, nested: String? = nil) throws -> URL {
      var directory = products.appending(path: "\(module).build", directoryHint: .isDirectory)
      if let nested {
        directory.append(path: nested, directoryHint: .isDirectory)
      }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let object = directory.appending(path: name)
      try Data("object \(module)/\(name)\n".utf8).write(to: object)
      return object
    }

    /// Adds a Swift Build merged object.
    @discardableResult
    func addMergedObject(_ module: String) throws -> URL {
      let object = products.appending(path: "\(module).o")
      try Data("merged \(module)\n".utf8).write(to: object)
      return object
    }
  }

  @Test func foundationObjectsUseCoreFoundationFirstThenModuleOrder() throws {
    let fixture = try Fixture()
    let coreZ = try fixture.addNativeObject("CoreFoundationOpenSource", "z.o")
    let coreA = try fixture.addNativeObject("CoreFoundationOpenSource", "a.o")
    let coreSwift = try fixture.addNativeObject("CoreFoundation", "CoreFoundation.o")
    let objectiveC = try fixture.addNativeObject("KObjectiveC", "KObjectiveC.o")
    let foundation = try fixture.addNativeObject("Foundation", "Foundation.o")
    let networking = try fixture.addNativeObject("FoundationNetworking", "FoundationNetworking.o")
    let graphics = try fixture.addNativeObject("KCoreGraphics", "KCoreGraphics.o")

    let objects = try KiosArchives.openSourceFoundationObjects(
      in: fixture.products,
      appleObjectFormat: false,
      aliasList: fixture.root.appending(path: "missing-aliases.txt"))

    #expect(objects == [coreA, coreZ, coreSwift, objectiveC, foundation, networking, graphics])
  }

  @Test func foundationArchiveOmitsApplicationCollections() throws {
    let fixture = try Fixture()
    let privateObject = try fixture.addNativeObject("_FoundationDequeModule", "Deque.o")
    let applicationObject = try fixture.addNativeObject("DequeModule", "Deque.o")
    let objects = try KiosArchives.openSourceFoundationObjects(
      in: fixture.products, appleObjectFormat: false, aliasList: fixture.root)
    #expect(objects.contains(privateObject))
    #expect(!objects.contains(applicationObject))
  }

  @Test func appleFoundationObjectsUseTheRelocatedCoreFoundationObject() throws {
    let fixture = try Fixture()
    _ = try fixture.addNativeObject("CoreFoundationOpenSource", "a.o")
    let foundation = try fixture.addNativeObject("Foundation", "Foundation.o")
    let aliases = fixture.root.appending(path: "CFLocaleKeyAliases.txt")
    try Data("alias list\n".utf8).write(to: aliases)

    let objects = try KiosArchives.openSourceFoundationObjects(
      in: fixture.products,
      appleObjectFormat: true,
      aliasList: aliases)

    #expect(objects.first == fixture.products.appending(path: "CoreFoundationOpenSourceWithKeyAliases.o"))
    #expect(Array(objects.dropFirst()) == [foundation])
  }

  @Test func appleFoundationObjectsRequireTheAliasListWhenCoreFoundationBuilt() throws {
    let fixture = try Fixture()
    _ = try fixture.addNativeObject("CoreFoundationOpenSource", "a.o")

    #expect(throws: KCodeError.self) {
      try KiosArchives.openSourceFoundationObjects(
        in: fixture.products,
        appleObjectFormat: true,
        aliasList: fixture.root.appending(path: "missing-aliases.txt"))
    }
  }

  @Test func frameworkObjectsExcludeFoundationDuplicatesAndNonFrameworkProducts() throws {
    let fixture = try Fixture()
    let alpha = try fixture.addNativeObject("KAlpha", "a.o")
    let clang = try fixture.addNativeObject("CKAlpha", "c.o")
    let ui = try fixture.addNativeObject("KwiftUI", "u.o")
    _ = try fixture.addNativeObject("KCoreGraphics", "cg.o")
    _ = try fixture.addNativeObject("KObjectiveC", "object-model.o")
    _ = try fixture.addNativeObject("KIOSurface", "surface.o")
    _ = try fixture.addNativeObject("KiosFrameworkSet", "umbrella.o")
    _ = try fixture.addNativeObject("KiOSSDK", "kcode-umbrella.o")
    _ = try fixture.addNativeObject("KExample-tool", "tool.o")
    _ = try fixture.addNativeObject("KExampleApp", "app.o")
    _ = try fixture.addNativeObject("KExampleTests", "tests.o")
    _ = try fixture.addNativeObject("KExampleScenarios", "scenarios.o")
    _ = try fixture.addNativeObject("KExampleAppleReference", "reference.o")

    let objects = try KiosArchives.frameworkSetObjects(in: fixture.products)
    let expected = [alpha, ui, clang]
    #expect(objects.count == expected.count)
    #expect(Set(objects) == Set(expected))
  }

  @Test func swiftBuildMergedObjectsAreTheFallbackAndNativeFoldersWin() throws {
    let nativeOnly = try Fixture()
    let nativeObject = try nativeOnly.addNativeObject("KAlpha", "a.o")
    _ = try nativeOnly.addMergedObject("KAlpha")
    #expect(try KiosArchives.frameworkSetObjects(in: nativeOnly.products) == [nativeObject])

    let mergedOnly = try Fixture()
    let merged = try mergedOnly.addMergedObject("KAlpha")
    _ = try mergedOnly.addMergedObject("KCoreGraphics")
    #expect(try KiosArchives.frameworkSetObjects(in: mergedOnly.products) == [merged])
  }

  @Test func mergedModuleObjectsArePreferredForOneFoundationModule() throws {
    let fixture = try Fixture()
    _ = try fixture.addNativeObject("Foundation", "ignored.o")
    let merged = try fixture.addMergedObject("Foundation")

    #expect(try KiosArchives.moduleObjects(named: "Foundation", in: fixture.products) == [merged])
  }

  @Test func installRemovesStaleArchivesWhenTheirObjectSetsAreAbsent() async throws {
    let fixture = try Fixture()
    for name in [
      KiosArchives.frameworkArchiveName,
      KiosArchives.foundationArchiveName,
      KiosPortableImageBootstrap.objectName,
      KiosPortableImageBootstrap.fallbackObjectName,
      KiosPortableImageBootstrap.stampName,
    ] {
      try Data("stale\n".utf8).write(to: fixture.modules.appending(path: name))
    }

    try await KiosArchives.install(
      productsDirectory: fixture.products,
      moduleDirectory: fixture.modules,
      destination: nil,
      coreFoundationAliasList: fixture.root.appending(path: "missing-aliases.txt"),
      includesOpenSourceFoundation: true,
      swiftExecutable: nil,
      environment: [:])

    #expect(!FileManager.default.fileExists(
      atPath: fixture.modules.appending(path: KiosArchives.frameworkArchiveName).path))
    #expect(!FileManager.default.fileExists(
      atPath: fixture.modules.appending(path: KiosArchives.foundationArchiveName).path))
    #expect(!FileManager.default.fileExists(
      atPath: fixture.modules.appending(path: KiosPortableImageBootstrap.objectName).path))
    #expect(!FileManager.default.fileExists(
      atPath: fixture.modules.appending(path: KiosPortableImageBootstrap.fallbackObjectName).path))
    #expect(!FileManager.default.fileExists(
      atPath: fixture.modules.appending(path: KiosPortableImageBootstrap.stampName).path))
  }

  @Test func installDoesNotReuseFoundationObjectsWhenTheGraphExcludesFoundation() async throws {
    let fixture = try Fixture()
    _ = try fixture.addNativeObject("CoreFoundationOpenSource", "stale-core.o")
    _ = try fixture.addNativeObject("Foundation", "stale-foundation.o")
    let archive = fixture.modules.appending(path: KiosArchives.foundationArchiveName)
    try Data("stale\n".utf8).write(to: archive)

    try await KiosArchives.install(
      productsDirectory: fixture.products,
      moduleDirectory: fixture.modules,
      destination: nil,
      coreFoundationAliasList: fixture.root.appending(path: "missing-aliases.txt"),
      includesOpenSourceFoundation: false,
      swiftExecutable: nil,
      environment: [:])

    #expect(!FileManager.default.fileExists(atPath: archive.path))
  }

  @Test func archiveCommandsMatchTheirObjectFormat() throws {
    let fixture = try Fixture()
    let object = fixture.products.appending(path: "a.o")
    let archive = fixture.modules.appending(path: "libTest.a")

    let portable = KiosArchives.archiveCommand(
      objects: [object], to: archive, appleObjectFormat: false,
      swiftExecutable: nil, environment: ["KCODE_AR": "archiver"])
    #expect(portable.executable == "archiver")
    #expect(portable.arguments == ["rcs", archive.path, object.path])

    let apple = KiosArchives.archiveCommand(
      objects: [object], to: archive, appleObjectFormat: true,
      swiftExecutable: nil, environment: ["KCODE_LIBTOOL": "apple-archiver"])
    #expect(apple.executable == "apple-archiver")
    #expect(apple.arguments == [
      "-static", "-no_warning_for_no_symbols", "-o", archive.path, object.path,
    ])
  }
}
