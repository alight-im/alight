import Testing
@testable import Tarboot

// One fake firmware: four processors, the caller is number 2, number 3 is
// disabled unless `allEnabled`.
nonisolated(unsafe) private var allEnabled = true
nonisolated(unsafe) private var ran: [(UInt, UInt)] = []

private typealias Procedure = @convention(c) (UnsafeMutableRawPointer?) -> Void

private func makeTable(_ raw: UnsafeMutableRawBufferPointer) {
  let count: FirmwareProcessorService.Count = { _, total, enabled in
    total.pointee = 4
    enabled.pointee = allEnabled ? 4 : 3
    return 0
  }
  let info: FirmwareProcessorService.Info = { _, number, out in
    guard number < 4 else { return 2 }
    out.storeBytes(of: UInt64(0x100 + UInt64(number)), as: UInt64.self)
    let enabled: UInt32 = number == 3 && !allEnabled ? 0 : 2
    out.storeBytes(
      of: enabled | 4 | (number == 2 ? 1 : 0), toByteOffset: 8, as: UInt32.self)
    return 0
  }
  let start: FirmwareProcessorService.StartOne = { _, procedure, number, event, timeout, argument, _ in
    guard number < 4, number != 2, event == nil else { return 2 }
    ran.append((number, timeout))
    unsafeBitCast(procedure, to: Procedure.self)(argument)
    return 0
  }
  let current: FirmwareProcessorService.Current = { _, out in
    out.pointee = 2
    return 0
  }
  raw.storeBytes(of: count, toByteOffset: 0, as: FirmwareProcessorService.Count.self)
  raw.storeBytes(of: info, toByteOffset: 8, as: FirmwareProcessorService.Info.self)
  raw.storeBytes(of: start, toByteOffset: 24, as: FirmwareProcessorService.StartOne.self)
  raw.storeBytes(of: current, toByteOffset: 48, as: FirmwareProcessorService.Current.self)
}

// The fake firmware is one shared machine: one test at a time.
@Suite(.serialized) struct FirmwareProcessorServiceTests {
  @Test func processorServiceRunsAProcedureOnEachOtherProcessor() throws {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 56, alignment: 8)
    defer { raw.deallocate() }
    raw.initializeMemory(as: UInt8.self, repeating: 0)
    // A table without its methods is not a service.
    #expect(FirmwareProcessorService(table: UnsafeRawPointer(raw.baseAddress!)) == nil)
    makeTable(raw)
    allEnabled = true
    ran = []
    let service = try #require(FirmwareProcessorService(table: UnsafeRawPointer(raw.baseAddress!)))
    let count = try #require(service.processorCount())
    let me = try #require(service.currentProcessor())
    var visited: [UInt64] = []
    let procedure: Procedure = { $0!.assumingMemoryBound(to: UInt64.self).pointee += 1 }
    var calls: UInt64 = 0
    for number in 0..<count where number != me {
      visited.append(try #require(service.hardwareID(of: number)))
      #expect(service.run(
          on: number, procedure: unsafeBitCast(procedure, to: UnsafeRawPointer.self),
          argument: &calls, timeoutMicroseconds: 1000))
    }
    // Every processor but the caller ran the procedure once, and each has
    // its own identifier.
    #expect(calls == UInt64(count) - 1)
    #expect(Set(visited).count == Int(count) - 1)
    #expect(ran.map(\.0).sorted() == (0..<count).filter { $0 != me })
    // The caller cannot be started, and a wait without bound is refused.
    #expect(!service.run(
        on: me, procedure: unsafeBitCast(procedure, to: UnsafeRawPointer.self),
        argument: &calls, timeoutMicroseconds: 1000))
    #expect(!service.run(
        on: 0, procedure: unsafeBitCast(procedure, to: UnsafeRawPointer.self),
        argument: &calls, timeoutMicroseconds: 0))
    #expect(service.hardwareID(of: count) == nil)
  }

  @Test func processorServiceRefusesAMachineWithADisabledProcessor() throws {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 56, alignment: 8)
    defer { raw.deallocate() }
    raw.initializeMemory(as: UInt8.self, repeating: 0)
    makeTable(raw)
    let service = try #require(FirmwareProcessorService(table: UnsafeRawPointer(raw.baseAddress!)))
    allEnabled = false
    defer { allEnabled = true }
    #expect(service.processorCount() == nil)
    #expect(service.hardwareID(of: 3) == nil)
    #expect(service.hardwareID(of: 0) != nil)
  }
}
