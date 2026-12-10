import Foundation
import Testing
@testable import KCodeCore

@Suite("KiOS portable image bootstrap")
struct PortableImageBootstrapTests {
  @Test func symbolDiscoveryNormalizesOnlyTheAppleSymbolPrefixAndSortsRegistrations() {
    let lines = [
      "KAlpha.o:",
      "0000000000000000 T __kiosPortableImageLoadKZed",
      "0000000000000010 T __kiosPortableImageLoadKAmbient",
      "0000000000000020 T _kiosPortableImageLoad",
      "0000000000000030 T _kiosPortableImageLoadInvalid-name",
      "0000000000000040 T _unrelatedEntryPoint",
    ]

    #expect(KiosPortableImageBootstrap.registrationSymbols(
      inNMOutput: lines, appleObjectFormat: true) == [
        "_kiosPortableImageLoadKAmbient",
        "_kiosPortableImageLoadKZed",
      ])

    let portableLines = [
      "0000000000000000 T _kiosPortableImageLoadKZed",
      "0000000000000010 T _kiosPortableImageLoadKAmbient",
    ]
    #expect(KiosPortableImageBootstrap.registrationSymbols(
      inNMOutput: portableLines, appleObjectFormat: false) == [
        "_kiosPortableImageLoadKAmbient",
        "_kiosPortableImageLoadKZed",
      ])
  }

  @Test func dependencyOrderingRegistersReferencedImagesBeforeTheirDependents() {
    func symbol(_ module: String) -> String { "_kiosPortableImageLoad\(module)" }
    let ordered = KiosPortableImageBootstrap.dependencyOrderedRegistrationSymbols(
      [
        symbol("KAmbient"),
        symbol("KBaseBoard"),
        symbol("KQuartzCore"),
        symbol("KUIKit"),
        symbol("KUIKitCore"),
      ],
      packageDependencies: [
        "KAmbient": ["KBaseBoard", "KFoundation", "KQuartzCore", "KUIKit"],
        "KUIKit": ["KUIKitCore"],
      ])

    #expect(ordered == [
      symbol("KBaseBoard"),
      symbol("KQuartzCore"),
      symbol("KUIKitCore"),
      symbol("KUIKit"),
      symbol("KAmbient"),
    ])

    let cyclic = KiosPortableImageBootstrap.dependencyOrderedRegistrationSymbols(
      [symbol("KAmbient"), symbol("KZed")],
      packageDependencies: ["KAmbient": ["KZed"], "KZed": ["KAmbient"]])
    #expect(Set(cyclic) == Set([symbol("KAmbient"), symbol("KZed")]))
    #expect(cyclic.count == 2)
  }

  @Test func constructorSourceDispatchesLinkedRegistrationsBeforeProgramEntry() {
    let first = "_kiosPortableImageLoadKAmbient"
    let second = "_kiosPortableImageLoadKZed"
    let source = KiosPortableImageBootstrap.constructorCSource(registrationSymbols: [first, second, second])

    guard let declarationFirst = source.range(of: "extern void \(first)(void);"),
          let entries = source.range(of: "static void (*volatile kiosPortableImageEntry0)(void) = \(first);"),
          let constructor = source.range(of: "kiosPortableImageBootstrap(void)"),
          let beginCall = source.range(of: "  if (kiosPortableImageRegistrationBeginEntry != 0) { kiosPortableImageRegistrationBeginEntry(); }"),
          let callFirst = source.range(of: "  if (kiosPortableImageEntry0 != 0) { kiosPortableImageEntry0(); }"),
          let callSecond = source.range(of: "  if (kiosPortableImageEntry1 != 0) { kiosPortableImageEntry1(); }"),
          let commitCall = source.range(of: "  if (kiosPortableImageRegistrationCommitEntry != 0) { kiosPortableImageRegistrationCommitEntry(); }") else {
      Issue.record("generated constructor does not bracket and dispatch both registrations")
      return
    }
    #expect(declarationFirst.lowerBound < entries.lowerBound)
    #expect(entries.lowerBound < constructor.lowerBound)
    #expect(constructor.lowerBound < beginCall.lowerBound)
    #expect(beginCall.lowerBound < callFirst.lowerBound)
    #expect(callFirst.lowerBound < callSecond.lowerBound)
    #expect(callSecond.lowerBound < commitCall.lowerBound)
    #expect(source.contains("static void (*volatile kiosPortableImageEntry1)(void) = \(second);"))
    #expect(source.contains("/alternatename:\(first)=kiosPortableImageFallback\(first)"))
    #expect(source.contains("/alternatename:\(KiosPortableImageBootstrap.registrationBeginSymbol)=kiosPortableImageFallback\(KiosPortableImageBootstrap.registrationBeginSymbol)"))
    #expect(source.contains("__attribute__((constructor))"))
    #expect(source.contains(".CRT$XCU"))
    #expect(source.contains("__attribute__((section(\".CRT$XCU\"), used))"))
  }

  @Test func fallbackSourceDefinesWeakEntryPointsThatAStrongImageObjectCanOverride() {
    let first = "_kiosPortableImageLoadKAmbient"
    let second = "_kiosPortableImageLoadKZed"
    let source = KiosPortableImageBootstrap.fallbackCSource(registrationSymbols: [first, second, second])

    guard let firstDefinition = source.range(of: "void \(first)(void) {}"),
          let secondDefinition = source.range(of: "void \(second)(void) {}") else {
      Issue.record("generated fallback object does not define both registrations")
      return
    }
    #expect(firstDefinition.lowerBound < secondDefinition.lowerBound)
    #expect(source.contains("__attribute__((weak))"))
    #expect(source.contains("void kiosPortableImageFallback\(first)(void) {}"))
    #expect(source.contains("void \(KiosPortableImageBootstrap.registrationBeginSymbol)(void) {}"))
    #expect(source.contains("void \(KiosPortableImageBootstrap.registrationCommitSymbol)(void) {}"))
  }

  @Test func bootstrapReuseStampChangesWithDestinationRegistrationsAndGeneratedSource() {
    let first = KiosPortableImageBootstrap.stampText(
      destination: nil,
      symbols: ["_kiosPortableImageLoadKAmbient"],
      constructorSourceText: "source",
      fallbackSourceText: "fallback")
    var destination = Destination(platform: .iOSSimulator)
    destination.arch = "arm64"

    #expect(first == KiosPortableImageBootstrap.stampText(
      destination: nil,
      symbols: ["_kiosPortableImageLoadKAmbient"],
      constructorSourceText: "source",
      fallbackSourceText: "fallback"))
    #expect(first == KiosPortableImageBootstrap.stampText(
      destination: nil,
      symbols: ["_kiosPortableImageLoadKAmbient", "_kiosPortableImageLoadKAmbient"],
      constructorSourceText: "source",
      fallbackSourceText: "fallback"))
    #expect(first != KiosPortableImageBootstrap.stampText(
      destination: destination,
      symbols: ["_kiosPortableImageLoadKAmbient"],
      constructorSourceText: "source",
      fallbackSourceText: "fallback"))
    #expect(first != KiosPortableImageBootstrap.stampText(
      destination: nil,
      symbols: ["_kiosPortableImageLoadKZed"],
      constructorSourceText: "source",
      fallbackSourceText: "fallback"))
    #expect(first != KiosPortableImageBootstrap.stampText(
      destination: nil,
      symbols: ["_kiosPortableImageLoadKAmbient"],
      constructorSourceText: "changed source",
      fallbackSourceText: "fallback"))
    #expect(first != KiosPortableImageBootstrap.stampText(
      destination: nil,
      symbols: ["_kiosPortableImageLoadKAmbient"],
      constructorSourceText: "source",
      fallbackSourceText: "changed fallback"))
  }

  @Test func msvcCompatibilityFollowsTheObjectFormatRatherThanTheHostAlone() {
    #expect(KiosPortableImageBootstrap.needsMSVCCompatibility(
      targetTriple: "x86_64-pc-windows-msvc", hostIsWindows: false))
    #expect(!KiosPortableImageBootstrap.needsMSVCCompatibility(
      targetTriple: "x86_64-pc-windows-gnu", hostIsWindows: true))
    #expect(KiosPortableImageBootstrap.needsMSVCCompatibility(
      targetTriple: nil, hostIsWindows: true))
    #expect(!KiosPortableImageBootstrap.needsMSVCCompatibility(
      targetTriple: nil, hostIsWindows: false))
  }

  @Test func compileCommandUsesTheRequestedCompilerAndTargetWithoutAnSDKDependency() {
    let scratch = FileManager.default.temporaryDirectory
    let source = scratch.appending(path: "bootstrap.c")
    let object = scratch.appending(path: "bootstrap.o")
    var destination = Destination(platform: .iOSSimulator)
    destination.arch = "arm64"

    let command = KiosPortableImageBootstrap.compileCommand(
      source: source,
      object: object,
      targetTriple: destination.targetTriple,
      swiftExecutable: nil,
      environment: ["KCODE_CC": "compiler"])

    #expect(command.executable == "compiler")
    #expect(command.arguments.contains("--target=\(destination.targetTriple ?? "")"))
    #expect(command.arguments.contains("-ffreestanding"))
    #expect(Array(command.arguments.suffix(4)) == ["-c", source.path, "-o", object.path])
  }

  @Test func msvcCompileCommandUsesPortableClangWithMicrosoftObjectSupport() {
    let scratch = FileManager.default.temporaryDirectory
    let source = scratch.appending(path: "bootstrap.c")
    let object = scratch.appending(path: "bootstrap.o")

    let command = KiosPortableImageBootstrap.compileCommand(
      source: source,
      object: object,
      targetTriple: "x86_64-pc-windows-msvc",
      swiftExecutable: nil,
      environment: [:])

    #expect(command.executable == "clang")
    #expect(command.arguments.contains("--target=x86_64-pc-windows-msvc"))
    #expect(command.arguments.contains("-fms-extensions"))
    #expect(command.arguments.contains("-fms-compatibility"))
    #expect(Array(command.arguments.suffix(4)) == ["-c", source.path, "-o", object.path])
  }

  @Test func linkerInputsSatisfyTheBootstrapBeforeTheArchives() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "kcode-image-bootstrap-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var inputs: [URL] = []
    for name in [
      KiosPortableImageBootstrap.objectName,
      KiosPortableImageBootstrap.fallbackObjectName,
      "libKiosFrameworkSet.a",
      "libKiosOpenSourceFoundation.a",
    ] {
      let url = root.appending(path: name)
      _ = FileManager.default.createFile(atPath: url.path, contents: Data())
      inputs.append(url)
    }

    #expect(SwiftPMDriver(console: .quiet).linkerArchives(in: [root, root]) == inputs)
  }
}
