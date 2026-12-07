import TarwinDevice
import TarwinFirmware
import XCTest

private struct FakeScmiTransport: ScmiFirmwareTransport {
  struct Call: Equatable {
    var protocolID: UInt8
    var messageID: UInt8
    var input: [UInt32]
    var outputCapacity: Int
  }

  var calls: [Call] = []
  var outcome: ScmiFirmwareTransportOutcome = .completed(status: 0, words: 0)
  var output: [UInt32] = []
  var absentMessages: Set<UInt16> = []
  var uncertainMessages: Set<UInt16> = []

  mutating func exchange(
    protocolID: UInt8, messageID: UInt8,
    input: UnsafeBufferPointer<UInt32>, output: UnsafeMutableBufferPointer<UInt32>
  ) -> ScmiFirmwareTransportOutcome {
    calls.append(Call(
      protocolID: protocolID, messageID: messageID, input: Array(input),
      outputCapacity: output.count))
    if messageID == 0x2, let target = input.first {
      let key = UInt16(protocolID) << 8 | UInt16(target)
      if uncertainMessages.contains(key) { return .uncertain }
      if absentMessages.contains(key) { return .completed(status: -1, words: 0) }
      if !output.isEmpty { output[0] = 0 }
      return .completed(status: 0, words: output.count)
    }
    guard case .completed(let status, let words) = outcome else { return outcome }
    for index in 0..<min(words, output.count) {
      output[index] = index < self.output.count ? self.output[index] : 0
    }
    return .completed(status: status, words: words)
  }
}

/// Behavioral tests of machine-owned scalar SCMI service-table assembly and
/// exact 32/64-bit payload marshalling.
final class ScmiFirmwareServiceBindingTests: XCTestCase {
  private func definition(
    _ protocolID: UInt8, _ messageID: UInt8,
    input: [ScmiFirmwareScalarWidth] = [], output: [ScmiFirmwareScalarWidth] = [],
    required: Bool = true, file: StaticString = #filePath, line: UInt = #line
  ) throws -> ScmiFirmwareServiceDefinition {
    try XCTUnwrap(
      ScmiFirmwareServiceDefinition(
        protocolID: protocolID, messageID: messageID,
        inputWidths: input, outputWidths: output, required: required),
      file: file, line: line)
  }

  private func bind(
    _ definitions: [ScmiFirmwareServiceDefinition],
    absent: Set<UInt16> = [], unknown: Set<UInt16> = []
  ) -> Result<ScmiFirmwareServiceBinding, ScmiFirmwareBindingError> {
    ScmiFirmwareServiceBinding.bind(definitions: definitions) { protocolID, messageID in
      let key = UInt16(protocolID) << 8 | UInt16(messageID)
      if unknown.contains(key) { return .unknown }
      return absent.contains(key) ? .absent : .present
    }
  }

  private func call(
    _ binding: ScmiFirmwareServiceBinding, _ transport: inout FakeScmiTransport,
    _ service: UInt32, _ input: [UInt64]
  ) -> FirmwareInvocation {
    input.withUnsafeBufferPointer { binding.invoke(service, input: $0, transport: &transport) }
  }

  /// Table positions are machine truth: an absent optional message remains a
  /// fixed unsupported position while neighboring entries dispatch their own
  /// protocol/message identities without a lookup or scan.
  func testFixedIndexesAndIndexedDispatch() throws {
    let first = try definition(0x14, 0x6, input: [.word32], output: [.word64])
    let optional = try definition(0x14, 0x8, input: [], output: [.word32], required: false)
    let last = try definition(0x15, 0x3, input: [.word32], output: [.word32])
    let binding = try bind([first, optional, last], absent: [0x1408]).get()
    XCTAssertEqual(binding.services.map(\.inputs), [1, 0, 1])
    XCTAssertEqual(binding.services.map(\.outputs), [1, 1, 1])

    var transport = FakeScmiTransport()
    transport.output = [0x89ab_cdef]
    transport.outcome = .completed(status: 0, words: 1)
    XCTAssertEqual(call(binding, &transport, 1, []), .unsupported)
    XCTAssertEqual(call(binding, &transport, 2, [7]), .completed([0x89ab_cdef]))
    XCTAssertEqual(transport.calls.map(\.messageID), [3])
    XCTAssertEqual(transport.calls.map(\.protocolID), [0x15])
  }

  /// Presence probing uses SCMI's common message-attributes command once
  /// during assembly. Success is present, NOT_SUPPORTED is definite absence
  /// for an optional entry, and uncertain evidence refuses publication.
  func testTransportPresenceProbeAssemblesTableAndRefusesUncertainty() throws {
    let required = try definition(0x14, 0x6, input: [.word32], output: [.word64])
    let optional = try definition(0x14, 0x8, required: false)
    var transport = FakeScmiTransport()
    transport.absentMessages = [0x1408]
    let binding = try ScmiFirmwareServiceBinding.bind(
      definitions: [required, optional], transport: &transport).get()
    XCTAssertEqual(transport.calls.map(\.messageID), [0x2, 0x2])
    XCTAssertEqual(transport.calls.map(\.input), [[6], [8]])
    transport.outcome = .completed(status: 0, words: 0)
    XCTAssertEqual(call(binding, &transport, 1, []), .unsupported)

    transport = FakeScmiTransport()
    transport.uncertainMessages = [0x1406]
    XCTAssertEqual(
      ScmiFirmwareServiceBinding.bind(definitions: [required], transport: &transport),
      .failure(.supportUnknown(0, protocolID: 0x14, messageID: 0x6)))
  }

  /// The SCMI wire carries 32-bit cells. A 64-bit scalar crosses low cell
  /// then high cell, and the answer unmarshals the same order exactly. This
  /// is the clock rate shape of the SCMI specification: a 32-bit clock ID
  /// followed by a 64-bit rate.
  func testExactThirtyTwoAndSixtyFourBitWireMarshalling() throws {
    let rateSet = try definition(0x14, 0x5, input: [.word32, .word64])
    let binding = try bind([rateSet]).get()
    var transport = FakeScmiTransport()
    transport.outcome = .completed(status: 0, words: 0)
    XCTAssertEqual(call(binding, &transport, 0, [9, 0x1234_5678_9abc_def0]), .completed([]))
    XCTAssertEqual(transport.calls.count, 1)
    XCTAssertEqual(transport.calls[0].input, [9, 0x9abc_def0, 0x1234_5678])

    let rateGet = try definition(0x14, 0x6, input: [.word32], output: [.word64])
    let reader = try bind([rateGet]).get()
    transport = FakeScmiTransport()
    transport.output = [0x9abc_def0, 0x1234_5678]
    transport.outcome = .completed(status: 0, words: 2)
    XCTAssertEqual(call(reader, &transport, 0, [9]), .completed([0x1234_5678_9abc_def0]))
  }

  /// Binding refuses ambiguous or unsafe machine evidence before any service
  /// can become driver visible: duplicate message identities, kernel-owned
  /// power/reset operations, unknown support evidence and missing required
  /// messages. Optional absence alone is representable.
  func testBindingRefusesAmbiguousMalformedAndKernelOwnedMessages() throws {
    let clock = try definition(0x14, 0x6, input: [.word32], output: [.word64])
    XCTAssertEqual(bind([]), .failure(.emptyServiceTable))
    XCTAssertEqual(bind([clock, clock]), .failure(.duplicateMessage(protocolID: 0x14, messageID: 0x6)))
    let powerSet = try definition(0x11, 0x4, input: [.word32, .word32])
    XCTAssertEqual(
      bind([powerSet]), .failure(.powerOrResetMessage(protocolID: 0x11, messageID: 0x4)))
    let reset = try definition(0x16, 0x4, input: [.word32, .word32])
    XCTAssertEqual(
      bind([reset]), .failure(.powerOrResetMessage(protocolID: 0x16, messageID: 0x4)))
    XCTAssertEqual(
      bind([clock], unknown: [0x1406]),
      .failure(.supportUnknown(0, protocolID: 0x14, messageID: 0x6)))
    XCTAssertEqual(
      bind([clock], absent: [0x1406]),
      .failure(.missingRequiredMessage(0, protocolID: 0x14, messageID: 0x6)))
  }

  /// Invocation validates shapes on both sides of the transport: wrong table
  /// index, wrong logical scalar count, a 32-bit scalar with upper bits,
  /// malformed payload count and platform failure status are all fail-closed;
  /// transport uncertainty is preserved rather than retried.
  func testInvocationRejectsWrongShapesAndPreservesTransportOutcomes() throws {
    let get = try definition(0x14, 0x6, input: [.word32], output: [.word64])
    let binding = try bind([get]).get()
    var transport = FakeScmiTransport()
    transport.output = [1, 0]
    transport.outcome = .completed(status: 0, words: 2)
    XCTAssertEqual(call(binding, &transport, 1, [1]), .fault)
    XCTAssertEqual(call(binding, &transport, 0, []), .fault)
    XCTAssertEqual(call(binding, &transport, 0, [0x1_0000_0000]), .fault)
    XCTAssertTrue(transport.calls.isEmpty)

    transport.outcome = .completed(status: -1, words: 0)
    XCTAssertEqual(call(binding, &transport, 0, [1]), .unsupported)
    transport.outcome = .completed(status: -2, words: 0)
    XCTAssertEqual(call(binding, &transport, 0, [1]), .fault)
    transport.outcome = .completed(status: 0, words: 1)
    XCTAssertEqual(call(binding, &transport, 0, [1]), .fault)
    transport.outcome = .uncertain
    XCTAssertEqual(call(binding, &transport, 0, [1]), .uncertain)
  }

  /// Dispatch is indexed, not a scan: service position does not make later
  /// entries cost more beside a full machine-owned table.
  func testInvocationDispatchBenchmarkIsFlatAcrossServiceIndex() throws {
    var definitions: [ScmiFirmwareServiceDefinition] = []
    for index in 0..<128 {
      definitions.append(try definition(0x20, UInt8(index), output: [.word32]))
    }
    let binding = try bind(definitions).get()

    func measure(_ service: UInt32) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<5 {
        var transport = FakeScmiTransport()
        transport.output = [1]
        transport.outcome = .completed(status: 0, words: 1)
        let start = Self.nanoseconds()
        for _ in 0..<100 {
          guard case .completed = call(binding, &transport, service, []) else {
            XCTFail("benchmark service did not complete")
            return UInt64.max
          }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return best / 100
    }
    let first = measure(0)
    let last = measure(127)
    print("SCMI service indexed dispatch: \(first) ns at index 0, \(last) ns at index 127")
    XCTAssertLessThan(last, first * 5)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }
}
