import Foundation
import KwiftLog
import Testing

@Suite("crash capture")
struct CrashCaptureTests {
  /// The crash writer, built beside this test bundle.
  private static func writer() throws -> URL {
    var starts = [URL(fileURLWithPath: CommandLine.arguments[0]), Bundle.main.bundleURL]
    starts += Bundle.allBundles.map(\.bundleURL)
    var info = Dl_info()
    if dladdr(#dsohandle, &info) != 0, let path = info.dli_fname {
      starts.insert(URL(fileURLWithPath: String(cString: path)), at: 0)
    }
    for start in starts {
      var directory = start.deletingLastPathComponent()
      for _ in 0..<5 {
        let candidate = directory.appending(path: "kwift-log-crash-writer")
        if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        directory = directory.deletingLastPathComponent()
      }
    }
    throw LogSpoolError.system(operation: "find kwift-log-crash-writer", path: "", code: ENOENT)
  }

  @Test func aFatalErrorLeavesACrashRecordAfterTheProcessesEvents() async throws {
    let folder = TemporaryFolder()
    let process = Process()
    process.executableURL = try Self.writer()
    process.arguments = [folder.url.path, "3"]
    process.environment = ["SWIFT_BACKTRACE": "enable=no"]
    process.standardError = FileHandle.nullDevice
    let (exits, exited) = AsyncStream.makeStream(of: Process.TerminationReason.self)
    process.terminationHandler = { child in
      exited.yield(child.terminationReason)
      exited.finish()
    }
    try process.run()
    var reason: Process.TerminationReason?
    for await ended in exits { reason = ended }

    let records = try readAll(folder.url)
    let crash = try #require(records.last)
    let fields = Dictionary(uniqueKeysWithValues: crash.event.fields.map { ($0.name, $0.value) })

    #expect(reason == .uncaughtSignal)
    #expect(records.filter { $0.kind == .event }.map(\.sequence) == [1, 2, 3])
    #expect(crash.kind == .crash)
    #expect(crash.sequence == 4)
    #expect(crash.event.level == .critical)
    #expect([LogValue.string("SIGTRAP"), .string("SIGILL")].contains(fields["signal_name"] ?? .null))
    #if os(Linux)
      // Linux's Swift runtime keeps the fatal message where the handler reads it.
      guard case .string(let fatal)? = fields["fatal"] else {
        Issue.record("the crash record has no fatal message: \(crash.event.fields)")
        return
      }
      #expect(fatal.contains("the crash writer was told to crash"))
    #endif
  }
}
