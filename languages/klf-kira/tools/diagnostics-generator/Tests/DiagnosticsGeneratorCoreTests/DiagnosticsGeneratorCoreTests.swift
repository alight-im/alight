import DiagnosticsGeneratorCore
import Foundation
import Testing

private struct Entry: Encodable {
    let name: String
    let code: Int
}

private func fixture(count: Int, duplicate: Bool = false) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let kira = root.appendingPathComponent("languages/klf-kira/languages/kira", isDirectory: true)
    let definitions = kira.appendingPathComponent("definitions", isDirectory: true)
    let vocabulary = kira.appendingPathComponent("std/Foundation/app/diagnostics", isDirectory: true)
    let guides = root.appendingPathComponent("docs/languages/Sources/LanguagesDocumentation", isDirectory: true)
    for directory in [definitions, vocabulary, guides] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    var entries = (1...count).map { Entry(name: "Example\($0)", code: $0) }
    if duplicate { entries.append(entries[0]) }
    try JSONEncoder().encode(entries).write(to: definitions.appendingPathComponent("diagnostic-registry.json"))
    let specifications = (1...count).map {
        "DiagnosticSpec { code = \($0), severity = .Error, title = \"message \($0)\", explanation = \"explanation \($0)\" }"
    }.joined(separator: "\n")
    try specifications.write(to: definitions.appendingPathComponent("language.kcore"), atomically: true, encoding: .utf8)
    try "enum KiraError {\n    KTEST1\n}\n".write(to: vocabulary.appendingPathComponent("Diagnostics.kira"), atomically: true, encoding: .utf8)
    let guide = """
    import DocKit
    enum KiraDiagnosticsGuide: DocArticle {
        static let content = DocContentBuilder.build {
            // BEGIN GENERATED DIAGNOSTICS
            // END GENERATED DIAGNOSTICS
            DocText("Standards remain authored here.")
        }
    }
    """ + "\n"
    try guide.write(to: guides.appendingPathComponent("KiraDiagnosticsGuide.swift"), atomically: true, encoding: .utf8)
    return root
}

private func removeFixture(_ root: URL) {
    do {
        try FileManager.default.removeItem(at: root)
    } catch {
        Issue.record("Could not remove diagnostics fixture: \(error)")
    }
}

@Suite("Kira diagnostic generation")
struct DiagnosticsGeneratorTests {
    @Test("The registry and specifications produce matching source and guide rows")
    func outputParity() throws {
        let root = try fixture(count: 2)
        defer { removeFixture(root) }
        let generated = try outputs(repository: root)
        let byName = Dictionary(uniqueKeysWithValues: generated.map { ($0.0.lastPathComponent, $0.1) })
        let guide = try #require(byName["KiraDiagnosticsGuide.swift"])
        #expect(guide.contains("Code: 1; Severity: error; Message: message 1; Explanation: explanation 1"))
        #expect(guide.contains("Code: 2; Severity: error; Message: message 2; Explanation: explanation 2"))
        #expect(guide.contains("Standards remain authored here."))
        #expect(try #require(byName["diagnostic-codes.kcore"]).contains("Example2 -> return 2"))
        #expect(try #require(byName["DiagnosticCodes.kira"]).contains("\"KTEST1\" -> .KTEST1"))
        for (url, content) in generated {
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        #expect(try staleOutputs(generated).isEmpty)
        let changed = try #require(generated.first?.0)
        try "drift".write(to: changed, atomically: true, encoding: .utf8)
        #expect(try staleOutputs(generated) == [changed])
    }

    @Test("A duplicate registry name is rejected")
    func duplicateRegistry() throws {
        let root = try fixture(count: 2, duplicate: true)
        defer { removeFixture(root) }
        #expect(throws: GeneratorError.self) { try outputs(repository: root) }
    }

    @Test("Generation at ten thousand diagnostics")
    func benchmarkLargeReference() throws {
        let root = try fixture(count: 10_000)
        defer { removeFixture(root) }
        let start = ProcessInfo.processInfo.systemUptime
        let generated = try outputs(repository: root)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let guide = try #require(generated.first { $0.0.lastPathComponent == "KiraDiagnosticsGuide.swift" }?.1)
        #expect(guide.components(separatedBy: "DocListItem(").count - 1 == 10_000)
        print("Generated 10,000 diagnostic rows in \(elapsed) seconds")
    }
}
