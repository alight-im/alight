import Foundation
import LibTesseraNative
import TarwinTrace
import Testing

/// A production kernel log in pinned test storage. The forwarders keep the
/// noncopyable kernel object out of test-macro captures; only the shared ring
/// mapping is passed to LibTessera's reader.
private final class KernelLogTextTestLog {
  let storage: UnsafeMutableRawBufferPointer
  let log: KernelLog
  let view: KernelLogRingView

  init?(capacity: UInt64 = 64) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity) else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    guard let log = KernelLog(
      storage: storage, capacity: capacity, filter: KernelLogFilter(defaultLevel: .trace)),
      let view = KernelLogRingView(mapping: log.ringRegion)
    else {
      storage.deallocate()
      return nil
    }
    self.storage = storage
    self.log = log
    self.view = view
  }

  deinit { storage.deallocate() }

  func write(
    _ category: KernelCategory, _ level: KernelLogLevel, at nanoseconds: UInt64, _ text: String
  ) -> KernelLogWriteResult {
    let bytes = Array(text.utf8)
    return log.log(
      category, level, cpu: 0, at: { nanoseconds }, length: UInt64(bytes.count),
      byte: { bytes[Int($0)] })
  }

  func unattended(_ value: Bool) -> Bool { log.setUnattended(value, cpu: 0) }
}

@Test func kernelLogTextFormatsTheProductionRingWithoutConsumingIt() throws {
  let box = try #require(KernelLogTextTestLog())
  #expect(box.write(.boot, .info, at: 1_234_567_890, "boot ready") == .stored)
  #expect(box.write(.device, .error, at: 12_000_001_000, "device lost") == .stored)
  let reader = try #require(KernelLogTextReader(mapping: box.log.ringRegion))
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { output.deallocate() }
  let head = box.view.head()
  let tail = box.view.tail()

  let count = try reader.read(limit: 4096, into: output)

  let text = String(decoding: output[..<count], as: UTF8.self)
  #expect(text == "<2>[    1.234567] boot ready\n<5>[   12.000001] device lost\n")
  #expect(box.view.head() == head)
  #expect(box.view.tail() == tail)
}

@Test func kernelLogTextReturnsTheExactNewestByteSuffixEndingAtALine() throws {
  let box = try #require(KernelLogTextTestLog())
  #expect(box.write(.boot, .info, at: 1_000_000_000, "alpha") == .stored)
  #expect(box.write(.sched, .warning, at: 2_500_000_000, "beta") == .stored)
  #expect(box.write(.panic, .fault, at: 3_250_000_000, "omega") == .stored)
  let reader = try #require(KernelLogTextReader(mapping: box.log.ringRegion))
  let whole = Array(
    "<2>[    1.000000] alpha\n<4>[    2.500000] beta\n<6>[    3.250000] omega\n".utf8)
  let limit = 47
  #expect(whole.count > limit)
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: limit, alignment: 8)
  defer { output.deallocate() }

  let count = try reader.read(limit: limit, into: output)

  #expect(count == limit)
  #expect(Array(output[..<count]) == Array(whole.suffix(limit)))
  #expect(output[count - 1] == 10)
}

@Test func kernelLogTextKeepsOnlyTheNewestHistoryOfAnUnattendedRing() throws {
  let box = try #require(KernelLogTextTestLog())
  #expect(box.unattended(true))
  for ordinal in 0..<20_000 {
    if box.write(.boot, .info, at: UInt64(ordinal) &* 1_000, "boot \(ordinal)") != .stored {
      Issue.record("the production kernel log did not store ordinal \(ordinal)")
      return
    }
  }
  let reader = try #require(KernelLogTextReader(mapping: box.log.ringRegion))
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
  defer { output.deallocate() }
  let tail = box.view.tail()

  let count = try reader.read(limit: 512, into: output)

  let text = String(decoding: output[..<count], as: UTF8.self)
  #expect(count == 512)
  #expect(text.hasSuffix("boot 19999\n"))
  #expect(!text.contains("boot 0\n"))
  #expect(box.view.tail() == tail)
}

@Test func kernelLogTextRefusesMalformedRingEvidenceAndWritesNoPartialAnswer() throws {
  let box = try #require(KernelLogTextTestLog())
  #expect(box.write(.boot, .info, at: 1_000_000_000, "boot ready") == .stored)
  // A version-1 record's bytes six and seven are reserved zero. Shared-memory
  // evidence outside that canonical form is not printable text.
  box.log.ringRegion[Int(KernelLogRingLayout.recordsOffset + 6)] = 1
  let reader = try #require(KernelLogTextReader(mapping: box.log.ringRegion))
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
  output.initializeMemory(as: UInt8.self, repeating: 0xAA)
  defer { output.deallocate() }

  do {
    _ = try reader.read(limit: 128, into: output)
    Issue.record("malformed kernel log evidence was accepted")
  } catch let error as TesseraError {
    #expect(error.code == .badState)
  } catch {
    Issue.record("unexpected error \(error)")
  }
  #expect(output.allSatisfy { $0 == 0 })
}

@Test func kernelLogTextChecksItsLimitAndOutputGeometryBeforeReading() throws {
  let box = try #require(KernelLogTextTestLog())
  #expect(box.write(.boot, .info, at: 1_000_000_000, "boot ready") == .stored)
  let reader = try #require(KernelLogTextReader(mapping: box.log.ringRegion))
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
  output.initializeMemory(as: UInt8.self, repeating: 0xAA)
  defer { output.deallocate() }
  let head = box.view.head()

  do {
    _ = try reader.read(limit: 0, into: output)
    Issue.record("a zero kernel-text limit was accepted")
  } catch let error as TesseraError {
    #expect(error.code == .invalidArgument)
  }
  do {
    _ = try reader.read(limit: 16, into: output)
    Issue.record("a short kernel-text output was accepted")
  } catch let error as TesseraError {
    #expect(error.code == .bufferTooSmall)
    #expect(error.detail == 16)
  }
  #expect(box.view.head() == head)
  #expect(output.allSatisfy { $0 == 0xAA })
}

@Test func logKernelTextThroughLibTesseraIsANoTrapComposition() throws {
  let box = try #require(KernelLogTextTestLog())
  #expect(box.write(.boot, .notice, at: 4_000_000_000, "no trap") == .stored)
  let reader = try #require(KernelLogTextReader(mapping: box.log.ringRegion))
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  defer { output.deallocate() }

  try onEveryISA { tessera, _ in
    let count = try tessera.logKernelText(ring: reader, limit: 256, out: output)
    #expect(String(decoding: output[..<count], as: UTF8.self) == "<3>[    4.000000] no trap\n")
    #expect(tessera.gate.entries == 0)
  }
}
