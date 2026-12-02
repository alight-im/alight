import Foundation
import KwiftLog
import Testing

extension LogRuntimeSuites {
  @Suite("backends")
  struct BackendTests {
    private func event() -> LogEvent {
      LogEvent(
        timestamp: Date(timeIntervalSince1970: 1_764_000_000),
        level: .info,
        subsystem: "test.backend",
        message: "message",
        fields: [LogField("count", 7)],
        context: LogContext(fileID: "KwiftLogTests/BackendTests.swift", filePath: "/tmp/BackendTests.swift", line: 12, function: "event()")
      )
    }

    @Test func textBackendWritesATesseraEntry() {
      let recorder = LogLineRecorder()
      let backend = TextLogBackend { line in
        recorder.append(line)
      }

      backend.write(event())

      let lines = recorder.lines
      #expect(lines.count == 1)
      #expect(lines[0] == "2025-11-24T16:00:00.000Z test.backend info[KwiftLogTests.BackendTests]: message\n   = count: 7")
    }

    @Test func textBackendKeepsAFieldOnItsOwnLine() {
      let recorder = LogLineRecorder()
      let backend = TextLogBackend { line in
        recorder.append(line)
      }
      var event = event()
      event.level = .error
      event.fields = [LogField("reason", "two\nlines \"quoted\""), LogField("cause", error: CocoaError(.fileNoSuchFile))]

      backend.write(event)

      let entry = recorder.lines[0].split(separator: "\n").map(String.init)
      #expect(entry.count == 3)
      #expect(entry[0].hasSuffix(" fault[KwiftLogTests.BackendTests]: message"))
      #expect(entry[1] == #"   = reason: "two\nlines \"quoted\"""#)
      #expect(entry[2].hasPrefix("   = cause: \""))
    }

    @Test func jsonBackendWritesStructuredNewlineDelimitedObjects() throws {
      let recorder = LogLineRecorder()
      let backend = JSONLogBackend { line in
        recorder.append(line)
      }

      backend.write(event())

      let lines = recorder.lines
      #expect(lines.count == 1)
      let data = try #require(lines[0].data(using: .utf8))
      let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      #expect(object["level"] as? String == "info")
      #expect(object["message"] as? String == "message")
      #expect((object["subsystem"] as? [String: Any])?["identifier"] as? String == "test.backend")
      #expect((object["fields"] as? [[String: Any]])?.count == 1)
    }
  }
}
