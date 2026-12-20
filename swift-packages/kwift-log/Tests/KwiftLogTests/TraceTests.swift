import Foundation
import KwiftLog
import Testing

extension LogRuntimeSuites {
  @Suite("traces")
  struct TraceTests {
    @Test func aTraceparentRoundTripsAndContinuesAsAChild() throws {
      let caller = LogTraceContext.newTrace()

      let continued = try #require(LogTraceContext(traceparent: caller.traceparent))

      #expect(continued.traceID == caller.traceID)
      #expect(continued.parent == caller.span)
      #expect(continued.span != caller.span)
    }

    @Test func aMalformedTraceparentIsRefused() {
      #expect(LogTraceContext(traceparent: "00-xyz-01") == nil)
      #expect(LogTraceContext(traceparent: "00-00000000000000000000000000000000-0000000000000001-01") == nil)
    }

    @Test func eventsInANestedSpanCarryTheTraceAndTheirParent() async {
      let recorder = LogEventRecorder()
      LogRuntime.configure { configuration in
        configuration.defaultMinimumLevel = .trace
        configuration.backends = [RecordingLogBackend(recorder: recorder)]
      }
      defer { LogRuntime.resetToDefaults() }

      await LogTrace.span {
        #log(.info, "outer", in: "test.trace")
        await LogTrace.span {
          #log(.info, "inner", in: "test.trace")
        }
      }
      #log(.info, "outside", in: "test.trace")

      let events = recorder.events
      let outer = events.first { $0.message == "outer" }?.trace
      let inner = events.first { $0.message == "inner" }?.trace
      #expect(outer != nil)
      #expect(inner?.traceID == outer?.traceID)
      #expect(inner?.parent == outer?.span)
      #expect(events.first { $0.message == "outside" }?.trace == nil)
    }

    @Test func debugSamplingKeepsOneInTheRate() {
      let recorder = LogEventRecorder()
      LogRuntime.configure { configuration in
        configuration.defaultMinimumLevel = .trace
        configuration.debugSampleRate = 10
        configuration.backends = [RecordingLogBackend(recorder: recorder)]
      }
      defer { LogRuntime.resetToDefaults() }

      for index in 0..<100 {
        #log(.debug, "a routine success", in: "test.sampling") { "index" => index }
        #log(.warning, "a degradation", in: "test.sampling") { "index" => index }
      }

      #expect(recorder.events.filter { $0.level == .debug }.count == 10)
      #expect(recorder.events.filter { $0.level == .warning }.count == 100)
    }
  }
}

@Suite("error kinds")
struct ErrorKindTests {
  enum Failure: Error {
    case notFound
    case refused(status: Int)
  }

  struct Plain: Error {}

  @Test func anEnumerationErrorNamesItsCase() {
    #expect(LogErrorKind.of(Failure.notFound).hasSuffix("Failure.notFound"))
    #expect(LogErrorKind.of(Failure.refused(status: 503)).hasSuffix("Failure.refused"))
  }

  @Test func aStructErrorIsItsType() {
    #expect(LogErrorKind.of(Plain()).hasSuffix("ErrorKindTests.Plain"))
  }

  @Test func foundationCodedErrorsCarryTheirCode() {
    #expect(LogErrorKind.of(URLError(.timedOut)) != LogErrorKind.of(URLError(.cancelled)))
  }

  @Test func theErrorFieldCarriesKindAndDescription() {
    let field = LogField("error", error: Failure.refused(status: 503))

    #expect(LogErrorKind.kind(in: field.value) == LogErrorKind.of(Failure.refused(status: 503)))
    guard case .object(let parts) = field.value, case .string(let description)? = parts["description"] else {
      Issue.record("the error field has no description: \(field.value)")
      return
    }
    #expect(description.contains("503"))
  }
}
