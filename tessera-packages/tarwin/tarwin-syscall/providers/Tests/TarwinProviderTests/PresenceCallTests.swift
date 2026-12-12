import TarwinABI
import TarwinObject
import TarwinSyscall
import XCTest

@testable import TarwinKernelCalls

/// A caller with one Presence (handle 7, Grant | Inspect), one Node (9), one
/// managed child process (5), a process outside its job tree (6) and a port
/// (22). User memory is 0x1000..<0x10000.
private struct Caller: PresenceContext {
  var presenceRights = TarwinRights.grant | TarwinRights.inspect
  var forwardOutcome: PresenceOutcome = .submitted
  var forwards: [(UInt64, [UInt64])] = []
  var order: [String] = []

  mutating func preflight(handle: UInt64, kind: UInt32, need: UInt64, port: UInt64)
    -> PresenceOutcome?
  {
    order.append("handle")
    if !(handle == 0 && kind == 0) {
      let actual: (kind: UInt32, rights: UInt64)
      switch handle {
      case 7: actual = (TarwinKind.presence, presenceRights)
      case 9: actual = (TarwinKind.node, TarwinRights.read)
      case 5, 6: actual = (TarwinKind.process, TarwinRights.manage)
      case 22: actual = (TarwinKind.port, TarwinRights.write)
      default: return .invalidHandle
      }
      guard actual.kind == kind else { return .wrongType }
      guard actual.rights & need == need else { return .accessDenied }
    }
    return port == 22 ? nil : .invalidHandle
  }

  mutating func brokered(process: UInt64) -> PresenceOutcome? {
    order.append("process")
    switch process {
    case 5: return nil
    case 6: return .accessDenied
    case 7, 9, 22: return .wrongType
    default: return .invalidHandle
    }
  }

  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> PresenceOutcome {
    forwards.append((number, Array(words)))
    return forwardOutcome
  }

  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    order.append("span")
    return count == 0 || (address >= 0x1000 && address < 0x10000 && count <= 0x10000 - address)
  }
}

final class PresenceCallTests: XCTestCase {
  private var calls = PresenceCalls(context: Caller())

  override func setUp() { calls = PresenceCalls(context: Caller()) }

  private func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }

  /// One well-formed request per call, in the registers LibTessera sends.
  private var valid: [(number: UInt64, words: [UInt64])] {
    let rw = TarwinRights.read | TarwinRights.write
    return [
      (TarwinCall.grantRequest, [7, 9, rw, 1, 0, 0x2000, 22, 33]),
      (TarwinCall.pickerPresent, [7, 2, 0x2000, 0x2060, 22, 33]),
      (TarwinCall.grantRestore, [7, 0xAAAA, 0xBBBB, 22, 33]),
      (TarwinCall.grantRelease, [0xAAAA, 0xBBBB, 22, 33]),
      (TarwinCall.grantList, [7, 0x3000, 4096, 22, 33]),
      (TarwinCall.grantInfo, [0xAAAA, 0xBBBB, 0x3000, 4096, 22, 33]),
      (TarwinCall.authorizationRequest, [7, 0x2000, 14, 0x2100, 64, 0, 0x2200, 22, 33]),
      (TarwinCall.settingsRedirect, [7, 0x2000, 12, 0x2100, 22, 33]),
    ]
  }

  func testEveryCallReachesThePresenceServiceWithItsRegistersIntact() {
    for request in valid {
      XCTAssertEqual(invoke(request.number, request.words).status, 0)
      XCTAssertEqual(calls.context.forwards.last?.0, request.number)
      XCTAssertEqual(calls.context.forwards.last?.1, request.words)
    }
    XCTAssertEqual(calls.context.forwards.count, valid.count)
  }

  func testWrongArityAndForeignNumbersNeverReachTheService() {
    for request in valid {
      XCTAssertEqual(invoke(request.number, Array(request.words.dropLast())).code, 1)
      XCTAssertEqual(invoke(request.number, request.words + [0]).code, 1)
    }
    XCTAssertEqual(invoke(TarwinCall.nodeLookup, [7, 0x2000, 5, 0, 22, 33]).code, 10)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.nodeLookup))
    XCTAssertTrue(calls.context.forwards.isEmpty)
    XCTAssertTrue(calls.context.order.isEmpty)
  }

  /// Only the holder of the Presence can raise authority through the user
  /// (LibTessera.md §14.1): a missing handle, another object or a Presence
  /// without the right stops the call.
  func testCallsThatNameAPresenceRequireTheCallersOwn() {
    for request in valid where request.words[0] == 7 {
      var words = request.words
      words[0] = 0
      XCTAssertEqual(invoke(request.number, words).code, 2)
      words[0] = 9
      XCTAssertEqual(invoke(request.number, words).code, 3)
    }
    calls.context.presenceRights = 0
    for request in valid where request.words[0] == 7 {
      XCTAssertEqual(invoke(request.number, request.words).code, 4)
    }
    XCTAssertTrue(calls.context.forwards.isEmpty)
  }

  func testListingNeedsInspectAndAskingNeedsGrant() {
    calls.context.presenceRights = TarwinRights.inspect
    XCTAssertEqual(invoke(TarwinCall.grantList, [7, 0x3000, 4096, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.grantRestore, [7, 1, 2, 22, 33]).code, 4)
    calls.context.presenceRights = TarwinRights.grant
    XCTAssertEqual(invoke(TarwinCall.grantList, [7, 0x3000, 4096, 22, 33]).code, 4)
    XCTAssertEqual(invoke(TarwinCall.grantRestore, [7, 1, 2, 22, 33]).status, 0)
  }

  func testEveryCallNeedsAUsableCompletionPort() {
    for request in valid {
      var words = request.words
      words[words.count - 2] = 23
      XCTAssertEqual(invoke(request.number, words).code, 2)
    }
    XCTAssertTrue(calls.context.forwards.isEmpty)
  }

  func testFixedWireShapePrecedesEveryHandleLookup() {
    let rw = TarwinRights.read | TarwinRights.write
    // The target handle is invalid, but the malformed rights word must be
    // answered first: mutable capability state cannot hide fixed wire input.
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 0, 0, 1, 0, 0x2000, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.grantList, [0, 0x800, 16, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.pickerPresent, [0, 6, 0x2000, 0x2060, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.authorizationRequest, [0, 0x2000, 0, 0x2100, 64, 0, 0x2200, 22, 33]).code,
      1)
    XCTAssertFalse(calls.context.order.contains("handle"))
    XCTAssertFalse(calls.context.order.contains("process"))
    XCTAssertTrue(calls.context.forwards.isEmpty)

    calls.context.order.removeAll()
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 0, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(calls.context.order.first, "span")
  }

  func testGrantRequestChecksTheTargetNodeRightsAndLifetime() {
    let rw = TarwinRights.read | TarwinRights.write
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 0, rw, 1, 0, 0x2000, 22, 33]).code, 2)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 5, rw, 1, 0, 0x2000, 22, 33]).code, 3)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, 0, 1, 0, 0x2000, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.grantRequest, [7, 9, TarwinRights.same, 1, 0, 0x2000, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 3, 0, 0x2000, 22, 33]).code, 1)
    XCTAssertTrue(calls.context.forwards.isEmpty)
    for lifetime in 0...2 {
      XCTAssertEqual(
        invoke(TarwinCall.grantRequest, [7, 9, rw, UInt64(lifetime), 0, 0x2000, 22, 33]).status, 0)
    }
  }

  /// Brokering names a process the caller manages inside its own job tree;
  /// zero means the caller itself and is not looked up.
  func testBrokeringIsLimitedToManagedProcessesInTheCallersTree() {
    let rw = TarwinRights.read | TarwinRights.write
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 5, 0x2000, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 6, 0x2000, 22, 33]).code, 4)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 9, 0x2000, 22, 33]).code, 3)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 99, 0x2000, 22, 33]).code, 2)
    XCTAssertEqual(
      invoke(TarwinCall.authorizationRequest, [7, 0x2000, 14, 0x2100, 64, 5, 0x2200, 22, 33])
        .status, 0)
    XCTAssertEqual(
      invoke(TarwinCall.authorizationRequest, [7, 0x2000, 14, 0x2100, 64, 6, 0x2200, 22, 33]).code,
      4)
    XCTAssertEqual(calls.context.forwards.count, 2)
    calls.context.order.removeAll()
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 0, 0x2000, 22, 33]).status, 0)
    XCTAssertFalse(calls.context.order.contains("process"))
  }

  func testTokensAndRecordsMustLieInsideTheCallersMemory() {
    let rw = TarwinRights.read | TarwinRights.write
    // A token that starts outside, or runs off the end of, user memory.
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 0, 0x800, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 0, 0xFFF0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.pickerPresent, [7, 2, 0xFFF0, 0x2060, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.pickerPresent, [7, 2, 0x2000, 0xFFF0, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.settingsRedirect, [7, 0x2000, 12, 0, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.authorizationRequest, [7, 0x2000, 14, 0x2100, 64, 0, 0xFFF0, 22, 33]).code,
      1)
    XCTAssertTrue(calls.context.forwards.isEmpty)
    // A token ending exactly at the end of user memory is inside it.
    XCTAssertEqual(invoke(TarwinCall.grantRequest, [7, 9, rw, 1, 0, 0xFFE0, 22, 33]).status, 0)
  }

  func testPickerModeIsOneOfTheDefinedModes() {
    for mode in 0...5 {
      XCTAssertEqual(
        invoke(TarwinCall.pickerPresent, [7, UInt64(mode), 0x2000, 0x2060, 22, 33]).status, 0)
    }
    XCTAssertEqual(invoke(TarwinCall.pickerPresent, [7, 6, 0x2000, 0x2060, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.pickerPresent, [7, 1 << 32, 0x2000, 0x2060, 22, 33]).code, 1)
  }

  func testOutputBuffersMayBeEmptyButNeverOutsideUserMemory() {
    // An empty buffer asks for the required size; its pointer is not read.
    XCTAssertEqual(invoke(TarwinCall.grantList, [7, 0, 0, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.grantInfo, [1, 2, 0, 0, 22, 33]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.grantList, [7, 0x800, 16, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.grantList, [7, 0xF000, 0x2000, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.grantInfo, [1, 2, 0xF000, 0x2000, 22, 33]).code, 1)
    XCTAssertEqual(invoke(TarwinCall.grantInfo, [1, 2, 0x3000, UInt64.max, 22, 33]).code, 1)
    XCTAssertEqual(calls.context.forwards.count, 2)
  }

  func testCapabilityAndSettingNamesAreRequiredAndBounded() {
    let longest = PresenceCalls<Caller>.maximumNameBytes
    let most = PresenceCalls<Caller>.maximumParameterBytes
    func authorize(_ name: UInt64, _ parameters: UInt64) -> CallResult {
      invoke(
        TarwinCall.authorizationRequest, [7, 0x1000, name, 0x4000, parameters, 0, 0x2200, 22, 33])
    }
    XCTAssertEqual(authorize(0, 0).code, 1)
    XCTAssertEqual(authorize(longest + 1, 0).code, 1)
    XCTAssertEqual(authorize(14, most + 1).code, 1)
    XCTAssertEqual(authorize(14, 0xD000).code, 1)  // runs past user memory
    XCTAssertEqual(authorize(longest, 0).status, 0)
    XCTAssertEqual(authorize(14, 0x1000).status, 0)
    XCTAssertEqual(invoke(TarwinCall.settingsRedirect, [7, 0x2000, 0, 0x2100, 22, 33]).code, 1)
    XCTAssertEqual(
      invoke(TarwinCall.settingsRedirect, [7, 0x2000, longest + 1, 0x2100, 22, 33]).code, 1)
    XCTAssertEqual(calls.context.forwards.count, 2)
  }

  func testTheServicesAnswerIsTheCallsStatus() {
    let answers: [(PresenceOutcome, UInt32)] = [
      (.invalidArgument, 1), (.invalidHandle, 2), (.wrongType, 3), (.accessDenied, 4),
      (.notEntitled, 5), (.unsupported, 10), (.notFound, 20), (.quotaExceeded, 32),
      (.notMainProcess, 52), (.internalError, 90),
    ]
    for (outcome, code) in answers {
      calls.context.forwardOutcome = outcome
      XCTAssertEqual(invoke(TarwinCall.grantRestore, [7, 1, 2, 22, 33]).code, code)
    }
  }

  /// Validation is a fixed number of checks, whatever the request names.
  func testValidationBenchmark() {
    let requests = valid
    var accepted = 0
    measure {
      for i in 0..<200_000 {
        let request = requests[i & 7]
        calls.context.forwards.removeAll(keepingCapacity: true)
        calls.context.order.removeAll(keepingCapacity: true)
        if invoke(request.number, request.words).status == 0 { accepted += 1 }
      }
    }
    XCTAssertEqual(accepted % 200_000, 0)
    XCTAssertGreaterThan(accepted, 0)
  }
}
