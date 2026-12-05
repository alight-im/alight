import Foundation
import KwiftLog
import KwiftLogSwiftLog
import Logging
import Testing

extension LogRuntimeSuites {
  @Suite("swift-log handler")
  struct SwiftLogHandlerTests {
    private func event(
      level: Logger.Level = .info,
      message: Logger.Message = "message",
      error: (any Error)? = nil,
      metadata: Logger.Metadata? = nil
    ) -> Logging.LogEvent {
      Logging.LogEvent(
        level: level, message: message, error: error, metadata: metadata,
        source: "test", file: "SwiftLogHandlerTests.swift", function: "test()", line: 42)
    }

    @Test func theLabelBecomesTheSubsystem() {
      withRecordingLog { recorder in
        let handler = KwiftLogHandler(label: "test.swiftlog")

        handler.log(event: event())

        #expect(recorder.events.count == 1)
        #expect(recorder.events.first?.subsystem == LogSubsystem("test.swiftlog"))
        #expect(recorder.events.first?.message == "message")
      }
    }

    @Test func metadataMergesInSwiftLogsCanonicalOrder() {
      withRecordingLog { recorder in
        var handler = KwiftLogHandler(label: "test.swiftlog")
        handler.metadata = ["handler": "base", "shared": "handler", "triple": "handler"]
        handler.metadataProvider = Logger.MetadataProvider {
          ["provider": "runtime", "shared": "provider", "triple": "provider"]
        }

        handler.log(event: event(metadata: ["call": "site", "triple": "call"]))

        let fields = recorder.events.first?.fields ?? []
        let values = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value) })
        #expect(values == [
          "handler": .string("base"),
          "provider": .string("runtime"),
          "call": .string("site"),
          "shared": .string("provider"),
          "triple": .string("call"),
        ])
      }
    }

    struct SampleError: Error {}

    @Test func anErrorContributesMessageAndTypeFields() {
      withRecordingLog { recorder in
        let handler = KwiftLogHandler(label: "test.swiftlog")

        handler.log(event: event(error: SampleError()))

        let fields = recorder.events.first?.fields ?? []
        let values = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value) })
        guard case .string(let typeName)? = values["error.type"] else {
          Issue.record("error.type missing or not a string: \(String(describing: values["error.type"]))")
          return
        }
        #expect(typeName.contains("SampleError"))
        #expect(values["error.message"] != nil)
      }
    }

    @Test func runtimeFilteringStillApplies() {
      withRecordingLog { recorder in
        LogRuntime.setMinimumLevel(.warning, for: LogSubsystem("test.swiftlog"))
        let handler = KwiftLogHandler(label: "test.swiftlog")

        handler.log(event: event(level: .debug))
        handler.log(event: event(level: .error))

        #expect(recorder.events.count == 1)
        #expect(recorder.events.first?.level == .error)
      }
    }

    @Test func metadataValuesSurviveArraysAndInterpolation() {
      withRecordingLog { recorder in
        let handler = KwiftLogHandler(label: "test.swiftlog")

        handler.log(event: event(metadata: ["list": .array(["one", "two"])]))

        let fields = recorder.events.first?.fields ?? []
        #expect(fields.count == 1)
        #expect(fields.first?.name == "list")
      }
    }
  }
}
