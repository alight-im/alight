import DiagnosticsGeneratorCore
import Foundation

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    var check = false
    var benchmarkRepetitions: Int?
    var repository = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    var index = 0
    while index < arguments.count {
        switch arguments[index] {
        case "--check":
            check = true
        case "--benchmark":
            index += 1
            guard arguments.indices.contains(index), let count = Int(arguments[index]), count > 0 else {
                throw GeneratorError.invalid("--benchmark needs a positive repetition count")
            }
            benchmarkRepetitions = count
        case "--root":
            index += 1
            guard arguments.indices.contains(index) else { throw GeneratorError.invalid("--root needs a directory") }
            repository = URL(fileURLWithPath: arguments[index], isDirectory: true)
        case "--help", "-h":
            print("Usage: kira-diagnostics [--root repository] [--check] [--benchmark repetitions]")
            exit(0)
        default:
            throw GeneratorError.invalid("unknown argument: \(arguments[index])")
        }
        index += 1
    }
    if let benchmarkRepetitions {
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<benchmarkRepetitions {
            _ = try outputs(repository: repository)
        }
        print("Generated diagnostics \(benchmarkRepetitions) times in \(ProcessInfo.processInfo.systemUptime - start) seconds")
        exit(0)
    }
    let generated = try outputs(repository: repository)
    if check {
        let stale = try staleOutputs(generated)
        if !stale.isEmpty {
            throw GeneratorError.invalid("stale generated diagnostics: \(stale.map(\.path).joined(separator: ", "))")
        }
    } else {
        for (url, content) in generated {
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
} catch {
    FileHandle.standardError.write(Data("kira-diagnostics: \(error)\n".utf8))
    exit(1)
}
