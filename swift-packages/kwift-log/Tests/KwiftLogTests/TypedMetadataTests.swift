import KwiftLog
import Testing

extension LogRuntimeSuites {
  @Suite("typed metadata")
  struct TypedMetadataTests {
    private struct UserID: LogValueConvertible {
      var rawValue: Int

      var logValue: LogValue {
        .object(["rawValue": .int(Int64(rawValue))])
      }
    }

    @Test func primitiveAndNestedValuesKeepMachineReadableTypes() {
      withRecordingLog { recorder in
        let missing: String? = nil

        #log(.info, "typed", in: "test.metadata") {
          "int" => 42
          "unsigned" => UInt8(3)
          "bool" => true
          "double" => 2.5
          "string" => "hello"
          "missing" => missing
          "array" => [1, 2, 3]
          "object" => ["nested": "value"]
          "custom" => UserID(rawValue: 9)
        }

        let fields = recorder.events.first?.fields ?? []
        #expect(fields.map(\.name) == ["int", "unsigned", "bool", "double", "string", "missing", "array", "object", "custom"])
        #expect(fields[0].value == .int(42))
        #expect(fields[1].value == .unsigned(3))
        #expect(fields[2].value == .bool(true))
        #expect(fields[3].value == .double(2.5))
        #expect(fields[4].value == .string("hello"))
        #expect(fields[5].value == .null)
        #expect(fields[6].value == .array([.int(1), .int(2), .int(3)]))
        #expect(fields[7].value == .object(["nested": .string("value")]))
        #expect(fields[8].value == .object(["rawValue": .int(9)]))
      }
    }

    @Test func aCaptureTakesTheWholeExpression() {
      withRecordingLog { recorder in
        let count = 6
        let certificate: String? = nil

        #log(.info, "expressions", in: "test.metadata") {
          "sum" => count + 1
          "difference" => count - 2
          "unset" => certificate == nil
          "chosen" => count > 3 ? "many" : "few"
          "fallback" => certificate ?? "none"
        }

        let fields = recorder.events.first?.fields ?? []
        #expect(fields.map(\.value) == [.int(7), .int(4), .bool(true), .string("many"), .string("none")])
      }
    }

    @Test func conditionalAndRepeatedCaptureContentIsFlattenedInOrder() {
      withRecordingLog { recorder in
        let includeOptional = true

        #log(.info, "builder", in: "test.metadata") {
          "first" => 1
          if includeOptional {
            "conditional" => 2
          }
          for value in [3, 4] {
            "item\(value)" => value
          }
        }

        let fields = recorder.events.first?.fields ?? []
        #expect(fields.map(\.name) == ["first", "conditional", "item3", "item4"])
        #expect(fields.map(\.value) == [.int(1), .int(2), .int(3), .int(4)])
      }
    }

    @Test func contextIsCapturedAutomatically() {
      withRecordingLog { recorder in
        #log(.info, "context", in: "test.context")

        let context = recorder.events.first?.context
        #expect(context?.module == "KwiftLogTests")
        #expect(context?.fileID.hasSuffix("TypedMetadataTests.swift") == true)
        #expect(context?.line ?? 0 > 0)
        #expect(context?.function.contains("contextIsCapturedAutomatically") == true)
      }
    }
  }
}
