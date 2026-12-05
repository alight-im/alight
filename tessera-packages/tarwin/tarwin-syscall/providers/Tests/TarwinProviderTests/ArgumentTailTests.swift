import XCTest

@testable import TarwinKernelCalls
import TarwinABI
import TarwinObject
import TarwinSyscall

/// Appendix A.3 argument-tail copying through the providers' own contexts.
/// x64 passes six argument words in registers, so every call wider than that
/// carries a tail the dispatcher copies through the owning provider before
/// invocation. Each harness serves the copy from the same fault-recoverable
/// user memory the boundary uses, so a tail word either arrives exactly or
/// the call is refused before any object is touched.
final class ArgumentTailTests: XCTestCase {
  /// One harness user memory: byte copies with an optional fault floor,
  /// indexed from the base of the user range.
  final class Memory {
    let userRange: Range<UInt64> = 0x1000..<0x10000
    var bytes = [UInt8](repeating: 0, count: 0xF000)
    var faultAt: UInt64? = nil

    func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
      if let faultAt, address + UInt64(output.count) > faultAt { return false }
      guard address >= userRange.lowerBound,
        address + UInt64(output.count) <= userRange.upperBound
      else { return false }
      let offset = Int(address - userRange.lowerBound)
      for index in 0..<output.count { output[index] = bytes[offset + index] }
      return true
    }

    func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
      count == 0 || (address >= userRange.lowerBound && count <= userRange.upperBound - address)
    }

    /// Write little-endian words at `address`, returning nothing.
    func seed(_ address: UInt64, _ words: [UInt64]) {
      let offset = Int(address - userRange.lowerBound)
      for (index, word) in words.enumerated() {
        for byte in 0..<8 {
          bytes[offset + index * 8 + byte] = UInt8(truncatingIfNeeded: word >> (byte * 8))
        }
      }
    }
  }

  /// Dispatch `number` on x64 with its first five words in registers and the
  /// rest in the argument block seeded at `tail`, returning the result and
  /// running `observe` on the gathered outcome. A nil `faultAt` copies
  /// cleanly; setting it inside the block must refuse the call.
  private func dispatch<P: CallProvider>(
    _ provider: inout P, number: UInt64, words: [UInt64], tailAt: UInt64
  ) -> CallResult {
    var scratch = [UInt64](repeating: 0, count: 16)
    let registers = CallRegisters(
      words[0], words[1], words[2], words[3], words[4], tailAt)
    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x2000,
        userRange: 0x1000..<0x10000, number: number,
        registers: registers, scratch: storage, provider: &provider)
    }
    guard case .returned(let result) = outcome else {
      XCTFail("the call returns")
      return CallResult(status: syscallStatus(90, 1))
    }
    return result
  }

  func testChannelCallCopiesItsTailOnX64() {
    final class Context: ChannelCallContext {
      let memory = Memory()
      var userRange: Range<UInt64> { memory.userRange }
      var recorded: [(UInt64, UInt64, UInt64, UInt64)] = []
      func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
        memory.readBytes(from: address, into: output)
      }
      func preflight(channel: UInt64, port: UInt64) -> ChannelCallOutcome? { nil }
      func call(
        channel: UInt64, request: UInt64, requestCount: UInt64,
        requestHandles: UInt64, requestHandleCount: UInt32,
        response: UInt64, responseCount: UInt64,
        responseHandles: UInt64, responseHandleCapacity: UInt32,
        deadline: UInt64, port: UInt64, key: UInt64
      ) -> ChannelCallOutcome {
        recorded.append((responseCount, deadline, port, key))
        return .submitted
      }
    }
    var calls = ChannelCallCalls(context: Context())
    let tailAt = UInt64(0x6000)
    // 12 words: channel 11, request 0x2000 len 64, no handles, response
    // 0x4000 len 128, no response handles, deadline 99, port 22, key 33.
    let words: [UInt64] = [11, 0x2000, 64, 0, 0, 0x4000, 128, 0, 0, 99, 22, 33]
    calls.context.memory.seed(tailAt, Array(words[5...]))
    let result = dispatch(&calls, number: TarwinCall.channelCall, words: words, tailAt: tailAt)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.context.recorded.count, 1)
    XCTAssertEqual(calls.context.recorded[0].0, 128)
    XCTAssertEqual(calls.context.recorded[0].1, 99)
    XCTAssertEqual(calls.context.recorded[0].2, 22)
    XCTAssertEqual(calls.context.recorded[0].3, 33)

    // A fault inside the argument block refuses the call before invocation.
    calls.context.memory.faultAt = tailAt + 1
    let faulted = dispatch(&calls, number: TarwinCall.channelCall, words: words, tailAt: tailAt)
    XCTAssertEqual(faulted.code, 1)
    XCTAssertEqual(calls.context.recorded.count, 1)
  }

  func testNamespaceRenameCopiesItsTailOnX64() {
    final class Context: NamespaceContext {
      let memory = Memory()
      var forwarded: [(UInt64, [UInt64])] = []
      func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
        memory.readBytes(from: address, into: output)
      }
      func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64)
        -> NamespaceOutcome? { nil }
      func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> NamespaceOutcome {
        forwarded.append((number, Array(words)))
        return .submitted
      }
      func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64) { (.unsupported, 0) }
      func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64) -> (NamespaceOutcome?, UInt64) {
        (.unsupported, 0)
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        memory.spanInRange(address, count)
      }
    }
    var calls = NamespaceCalls(context: Context())
    let tailAt = UInt64(0x6000)
    // 9 words: source 11 path 0x2000 len 4, destination 12 path 0x2100 len 4,
    // flags 0, port 22, key 33.
    let words: [UInt64] = [11, 0x2000, 4, 12, 0x2100, 4, 0, 22, 33]
    calls.context.memory.seed(tailAt, Array(words[5...]))
    let result = dispatch(&calls, number: TarwinCall.nodeRename, words: words, tailAt: tailAt)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.context.forwarded.count, 1)
    XCTAssertEqual(calls.context.forwarded[0].1, words)

    calls.context.memory.faultAt = tailAt + 1
    let faulted = dispatch(&calls, number: TarwinCall.nodeRename, words: words, tailAt: tailAt)
    XCTAssertEqual(faulted.code, 1)
    XCTAssertEqual(calls.context.forwarded.count, 1)
  }

  func testPresenceAuthorizationCopiesItsTailOnX64() {
    final class Context: PresenceContext {
      let memory = Memory()
      var forwarded: [(UInt64, [UInt64])] = []
      func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
        memory.readBytes(from: address, into: output)
      }
      func preflight(handle: UInt64, kind: UInt32, need: UInt64, port: UInt64)
        -> PresenceOutcome? { nil }
      func brokered(process: UInt64) -> PresenceOutcome? { nil }
      func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> PresenceOutcome {
        forwarded.append((number, Array(words)))
        return .submitted
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        memory.spanInRange(address, count)
      }
    }
    var calls = PresenceCalls(context: Context())
    let tailAt = UInt64(0x6000)
    // 9 words: presence 11, capability 0x2000 len 4, no parameters,
    // forProcess 13, token 0x2200, port 22, key 33.
    let words: [UInt64] = [11, 0x2000, 4, 0, 0, 13, 0x2200, 22, 33]
    calls.context.memory.seed(tailAt, Array(words[5...]))
    let result = dispatch(
      &calls, number: TarwinCall.authorizationRequest, words: words, tailAt: tailAt)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.context.forwarded.count, 1)
    XCTAssertEqual(calls.context.forwarded[0].1, words)

    calls.context.memory.faultAt = tailAt + 1
    let faulted = dispatch(
      &calls, number: TarwinCall.authorizationRequest, words: words, tailAt: tailAt)
    XCTAssertEqual(faulted.code, 1)
    XCTAssertEqual(calls.context.forwarded.count, 1)
  }

  func testStreamControlCopiesItsTailOnX64() {
    final class Context: StreamContext {
      let memory = Memory()
      var forwarded: [(UInt64, [UInt64])] = []
      func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
        memory.readBytes(from: address, into: output)
      }
      func preflight(stream: UInt64, need: UInt64, port: UInt64) -> StreamOutcome? { nil }
      func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> StreamOutcome {
        forwarded.append((number, Array(words)))
        return .submitted
      }
      func buffer(stream: UInt64, index: UInt64) -> (StreamOutcome?, UInt64) { (.unsupported, 0) }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        memory.spanInRange(address, count)
      }
    }
    var calls = StreamCalls(context: Context())
    let tailAt = UInt64(0x6000)
    // 8 words: stream 11, empty in and out buffers, port 22, key 33.
    let words: [UInt64] = [11, 0, 0, 0, 0, 0, 22, 33]
    calls.context.memory.seed(tailAt, Array(words[5...]))
    let result = dispatch(&calls, number: TarwinCall.streamControl, words: words, tailAt: tailAt)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.context.forwarded.count, 1)
    XCTAssertEqual(calls.context.forwarded[0].1, words)

    calls.context.memory.faultAt = tailAt + 1
    let faulted = dispatch(&calls, number: TarwinCall.streamControl, words: words, tailAt: tailAt)
    XCTAssertEqual(faulted.code, 1)
    XCTAssertEqual(calls.context.forwarded.count, 1)
  }

  func testEndpointSendToCopiesItsTailOnX64() {
    final class Context: EndpointIoContext {
      let memory = Memory()
      var asyncs: [(UInt64, [UInt64])] = []
      func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
        memory.readBytes(from: address, into: output)
      }
      var userRange: Range<UInt64> { memory.userRange }
      func preflight(endpoint: UInt64, need: UInt64, port: UInt64) -> EndpointIoOutcome? { nil }
      func create(family: UInt32, proto: UInt32, options: UInt64) -> (EndpointIoOutcome, UInt64) {
        (.unsupported, 0)
      }
      func state(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome {
        .unsupported
      }
      func async(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> EndpointIoOutcome {
        asyncs.append((number, Array(words)))
        return .submitted
      }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        memory.spanInRange(address, count)
      }
    }
    var calls = EndpointIoCalls(context: Context())
    let tailAt = UInt64(0x6000)
    // 7 words: endpoint 11, one scatter entry at 0x2000, address at 0x3000,
    // no flags, port 22, key 33.
    let words: [UInt64] = [11, 0x2000, 1, 0x3000, 0, 22, 33]
    calls.context.memory.seed(tailAt, Array(words[5...]))
    let result = dispatch(&calls, number: TarwinCall.endpointSendTo, words: words, tailAt: tailAt)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.context.asyncs.count, 1)
    XCTAssertEqual(calls.context.asyncs[0].1, words)

    calls.context.memory.faultAt = tailAt + 1
    let faulted = dispatch(&calls, number: TarwinCall.endpointSendTo, words: words, tailAt: tailAt)
    XCTAssertEqual(faulted.code, 1)
    XCTAssertEqual(calls.context.asyncs.count, 1)
  }

  func testFileReadMemoryCopiesItsTailOnX64() {
    final class Context: FileIoContext {
      let memory = Memory()
      var memIos: [(UInt64, UInt64)] = []
      func readBytes(from address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
        memory.readBytes(from: address, into: output)
      }
      var userRange: Range<UInt64> { memory.userRange }
      func preflight(file: UInt64, need: UInt64, port: UInt64) -> FileIoOutcome? { nil }
      func io(
        file: UInt64, offset: UInt64, buffers: UInt64, bufferCount: UInt32,
        write: Bool, port: UInt64, key: UInt64
      ) -> FileIoOutcome { .unsupported }
      func ioMemory(
        file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64,
        length: UInt64, write: Bool, port: UInt64, key: UInt64
      ) -> FileIoOutcome {
        memIos.append((port, key))
        return .submitted
      }
      func control(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> FileIoOutcome {
        .unsupported
      }
      func info(file: UInt64, into address: UInt64) -> FileIoOutcome { .unsupported }
      func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
        memory.spanInRange(address, count)
      }
    }
    var calls = FileIoCalls(context: Context())
    let tailAt = UInt64(0x6000)
    // 7 words: file 11, offset 99, memory 44, memory offset 8, length 4096,
    // port 22, key 33.
    let words: [UInt64] = [11, 99, 44, 8, 4096, 22, 33]
    calls.context.memory.seed(tailAt, Array(words[5...]))
    let result = dispatch(&calls, number: TarwinCall.fileReadMemory, words: words, tailAt: tailAt)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(calls.context.memIos.count, 1)
    XCTAssertEqual(calls.context.memIos[0].0, 22)
    XCTAssertEqual(calls.context.memIos[0].1, 33)

    calls.context.memory.faultAt = tailAt + 1
    let faulted = dispatch(&calls, number: TarwinCall.fileReadMemory, words: words, tailAt: tailAt)
    XCTAssertEqual(faulted.code, 1)
    XCTAssertEqual(calls.context.memIos.count, 1)
  }
}
