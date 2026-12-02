import KwiftLog
import Testing

extension LogRuntimeSuites {
  @Suite("lazy evaluation")
  struct LazyEvaluationTests {
    @Test func messageAndMetadataAreNotEvaluatedWhenRuntimeFilteringRejectsTheEvent() {
      withRecordingLog { recorder in
        LogRuntime.setMinimumLevel(.warning)
        var messageEvaluations = 0
        var metadataEvaluations = 0

        func expensiveMessage() -> String {
          messageEvaluations += 1
          return "expensive"
        }

        func expensiveMetadata() -> Int {
          metadataEvaluations += 1
          return 42
        }

        #log(.info, "computed \(expensiveMessage())", in: "test.lazy") {
          "value" => expensiveMetadata()
        }

        #expect(messageEvaluations == 0)
        #expect(metadataEvaluations == 0)
        #expect(recorder.events.isEmpty)
      }
    }

    @Test func messageAndMetadataEvaluateOnceWhenTheEventIsEnabled() {
      withRecordingLog { recorder in
        var messageEvaluations = 0
        var metadataEvaluations = 0

        func expensiveMessage() -> String {
          messageEvaluations += 1
          return "expensive"
        }

        func expensiveMetadata() -> Int {
          metadataEvaluations += 1
          return 42
        }

        #log(.info, "computed \(expensiveMessage())", in: "test.lazy") {
          "value" => expensiveMetadata()
        }

        #expect(messageEvaluations == 1)
        #expect(metadataEvaluations == 1)
        #expect(recorder.events.count == 1)
        #expect(recorder.events.first?.message == "computed expensive")
      }
    }

    @Test func lowLevelEventsFollowTheirCompileTimeGate() {
      withRecordingLog { recorder in
        #log(.trace, "trace event", in: "test.stripping")

        #if DEBUG
          #expect(recorder.events.count == 1)
        #else
          #expect(recorder.events.isEmpty)
        #endif
      }
    }
  }
}
