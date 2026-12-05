import XCTest

@testable import TarwinObject

final class InfoTopicsTests: XCTestCase {
  private func word(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
    return value
  }

  private func dword(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    var value: UInt32 = 0
    for i in 0..<4 { value |= UInt32(bytes[offset + i]) << UInt32(i * 8) }
    return value
  }

  func testThreadInfoWireIsExactAndPhasesMapToPublicStates() {
    var storage = [UInt8](repeating: 0xaa, count: 48)
    let written = storage.withUnsafeMutableBytes { out in
      ObjectInfoWire.writeThreadV1(
        into: out, version: 1, threadId: 0x1122_3344_5566_7788,
        processId: 99, phase: .blocked, qos: 4, exitCode: -7, cpuTime: 1234)
    }
    XCTAssertTrue(written)
    XCTAssertEqual(word(storage, 0), 0x1122_3344_5566_7788)
    XCTAssertEqual(word(storage, 8), 99)
    XCTAssertEqual(dword(storage, 16), 2)
    XCTAssertEqual(dword(storage, 20), 4)
    XCTAssertEqual(word(storage, 24), UInt64(bitPattern: -7))
    XCTAssertEqual(word(storage, 32), 1234)
    XCTAssertEqual(word(storage, 40), 0)

    for (phase, state): (ThreadPhase, UInt32) in [
      (.created, 0), (.runnable, 1), (.blocked, 2), (.terminated, 3),
    ] {
      var bytes = [UInt8](repeating: 0, count: 48)
      XCTAssertTrue(bytes.withUnsafeMutableBytes {
        ObjectInfoWire.writeThreadV1(
          into: $0, version: 1, threadId: 1, processId: 2, phase: phase, qos: 2,
          exitCode: 0, cpuTime: 0)
      })
      XCTAssertEqual(dword(bytes, 16), state)
    }
  }

  func testProcessInfoWireIsExactAndTransitionPhasesAreNotTerminal() {
    var storage = [UInt8](repeating: 0xaa, count: 96)
    XCTAssertTrue(storage.withUnsafeMutableBytes {
      ObjectInfoWire.writeProcessV1(
        into: $0, version: 1, processId: 11, jobId: 22, appId: 33,
        phase: .suspended, isMain: true, exitCode: -3, startTime: 44, cpuTime: 55,
        threadCount: 6, handleCount: 7, residentBytes: 88, mappedBytes: 99,
        terminationReason: .jobKilled)
    })
    XCTAssertEqual(word(storage, 0), 11)
    XCTAssertEqual(word(storage, 8), 22)
    XCTAssertEqual(word(storage, 16), 33)
    XCTAssertEqual(dword(storage, 24), 2)
    XCTAssertEqual(storage[28], 1)
    XCTAssertEqual(storage[29...31], [0, 0, 0])
    XCTAssertEqual(word(storage, 32), UInt64(bitPattern: -3))
    XCTAssertEqual(word(storage, 40), 44)
    XCTAssertEqual(word(storage, 48), 55)
    XCTAssertEqual(dword(storage, 56), 6)
    XCTAssertEqual(dword(storage, 60), 7)
    XCTAssertEqual(word(storage, 64), 88)
    XCTAssertEqual(word(storage, 72), 99)
    XCTAssertEqual(dword(storage, 80), 3)
    XCTAssertEqual(dword(storage, 84), 0)
    XCTAssertEqual(word(storage, 88), 0)

    for phase in [ProcessPhase.running, .stopping, .cleaning] {
      var bytes = [UInt8](repeating: 0, count: 96)
      XCTAssertTrue(bytes.withUnsafeMutableBytes {
        ObjectInfoWire.writeProcessV1(
          into: $0, version: 1, processId: 1, jobId: 2, appId: 3, phase: phase,
          isMain: false, exitCode: 0, startTime: 0, cpuTime: 0, threadCount: 0,
          handleCount: 0, residentBytes: 0, mappedBytes: 0, terminationReason: .exited)
      })
      XCTAssertEqual(dword(bytes, 24), 1)
    }
    var terminal = [UInt8](repeating: 0, count: 96)
    XCTAssertTrue(terminal.withUnsafeMutableBytes {
      ObjectInfoWire.writeProcessV1(
        into: $0, version: 1, processId: 1, jobId: 2, appId: 3, phase: .terminated,
        isMain: false, exitCode: 0, startTime: 0, cpuTime: 0, threadCount: 0,
        handleCount: 0, residentBytes: 0, mappedBytes: 0, terminationReason: .exited)
    })
    XCTAssertEqual(dword(terminal, 24), 3)
  }

  func testJobInfoWireAndInputValidationAreExact() {
    var storage = [UInt8](repeating: 0xaa, count: 48)
    XCTAssertTrue(storage.withUnsafeMutableBytes {
      ObjectInfoWire.writeJobV1(
        into: $0, version: 1, jobId: 10, parentJobId: 20, processCount: 3,
        childJobCount: 2, state: 1, residentBytes: 77, cpuTime: 88)
    })
    XCTAssertEqual(word(storage, 0), 10)
    XCTAssertEqual(word(storage, 8), 20)
    XCTAssertEqual(dword(storage, 16), 3)
    XCTAssertEqual(dword(storage, 20), 2)
    XCTAssertEqual(dword(storage, 24), 1)
    XCTAssertEqual(dword(storage, 28), 0)
    XCTAssertEqual(word(storage, 32), 77)
    XCTAssertEqual(word(storage, 40), 88)

    XCTAssertFalse(storage.withUnsafeMutableBytes {
      ObjectInfoWire.writeJobV1(
        into: $0, version: 2, jobId: 10, parentJobId: 20, processCount: 3,
        childJobCount: 2, state: 1, residentBytes: 77, cpuTime: 88)
    })
    XCTAssertFalse(storage.withUnsafeMutableBytes {
      ObjectInfoWire.writeJobV1(
        into: $0, version: 1, jobId: 10, parentJobId: 20, processCount: 3,
        childJobCount: 2, state: 3, residentBytes: 77, cpuTime: 88)
    })
    XCTAssertTrue(ObjectInfoWire.topicMatches(kind: TarwinKind.process, topic: TarwinKind.process))
    XCTAssertFalse(ObjectInfoWire.topicMatches(kind: TarwinKind.process, topic: TarwinKind.job))
    XCTAssertTrue(ObjectInfoWire.topicMatches(kind: TarwinKind.channel, topic: TarwinKind.channel))
  }

  func testSpareOutputCapacityIsNotOverwritten() {
    var storage = [UInt8](repeating: 0xaa, count: 80)
    XCTAssertTrue(storage.withUnsafeMutableBytes {
      ObjectInfoWire.writeJobV1(
        into: $0, version: 1, jobId: 1, parentJobId: 0, processCount: 0,
        childJobCount: 0, state: 0, residentBytes: 0, cpuTime: 0)
    })
    XCTAssertEqual(Array(storage[48...]), [UInt8](repeating: 0xaa, count: 32))
  }

  func testInfoSerializationBenchmarkAtScale() {
    var storage = [UInt8](repeating: 0, count: 96)
    measureKernelOperations {
      var sum: UInt64 = 0
      var failed = false
      storage.withUnsafeMutableBytes { out in
        for i in 0..<20_000 {
          if !ObjectInfoWire.writeProcessV1(
            into: out, version: 1, processId: UInt64(i), jobId: 2, appId: 3,
            phase: .running, isMain: false, exitCode: 0, startTime: 4, cpuTime: 5,
            threadCount: 6, handleCount: 7, residentBytes: 8, mappedBytes: 9,
            terminationReason: .exited)
          {
            failed = true
          }
          sum &+= UInt64(out[0])
        }
      }
      XCTAssertFalse(failed)
      XCTAssertNotEqual(sum, 0)
    }
  }
}
