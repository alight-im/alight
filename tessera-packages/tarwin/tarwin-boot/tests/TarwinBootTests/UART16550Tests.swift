import KCore
import TarwinBoot
import Testing

private final class UART16550Mock: UART16550Registers {
  var scratch: UInt8 = 0
  var scratchRoundTrips = true
  var interruptEnable: UInt8 = 0xff
  var lineControl: UInt8 = 0x80
  var modemControl: UInt8 = 0
  var fifoCapable = true
  var fifoEnabled = false
  var initialStatus: UInt8 = 0x60
  var statusOverride: UInt8?
  var busyPolls = 0
  var readyWriteCount = Int.max
  var transmitterEmpty = true
  var firstLineStatusRead = true
  var wire: [UInt8] = []
  var reads = 0
  var writes = 0
  var fifoWrites = 0

  private func status() -> UInt8 {
    if let statusOverride { return statusOverride }
    if busyPolls > 0 {
      busyPolls -= 1
      return 0
    }
    if wire.count >= readyWriteCount { return 0 }
    return transmitterEmpty ? 0x60 : 0x20
  }

  @_semantics("tarwin.context.any")
  func readUART16550(_ register: UART16550Register) -> UInt8 {
    reads += 1
    switch register {
    case .data: return 0
    case .interruptEnable: return interruptEnable
    case .interruptIdentificationFIFOControl: return fifoEnabled ? 0xc1 : 0x01
    case .lineControl: return lineControl
    case .modemControl: return modemControl
    case .lineStatus:
      if firstLineStatusRead {
        firstLineStatusRead = false
        return initialStatus
      }
      return status()
    case .modemStatus: return 0xb0
    case .scratch: return scratchRoundTrips ? scratch : 0xff
    }
  }

  @_semantics("tarwin.context.any")
  func writeUART16550(_ register: UART16550Register, value: UInt8) {
    writes += 1
    switch register {
    case .data: wire.append(value)
    case .interruptEnable: interruptEnable = value
    case .interruptIdentificationFIFOControl:
      fifoWrites += 1
      fifoEnabled = fifoCapable && (value & 1) != 0
    case .lineControl: lineControl = value
    case .modemControl: modemControl = value
    case .lineStatus, .modemStatus: break
    case .scratch:
      if scratchRoundTrips { scratch = value }
    }
  }
}

private struct TestBytes: ByteSource {
  let bytes: [UInt8]

  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { UInt64(bytes.count) }

  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct HugeBytes: ByteSource {
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { UInt64(Int.max) + 1 }

  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 {
    preconditionFailure("an unindexable source must not be read")
  }
}

private func startMockUART(
  _ mock: UART16550Mock, pollLimit: Int = 8
) -> UART16550<UART16550Mock>? {
  switch UART16550.start(registers: mock, pollLimit: pollLimit) {
  case .success(let console): return console
  case .failure: return nil
  }
}

@Test func startRequiresAPositivePollBoundBeforeTouchingTheMachine() {
  let mock = UART16550Mock()
  switch UART16550.start(registers: mock, pollLimit: 0) {
  case .success:
    Issue.record("started without a poll bound")
  case .failure(let failure):
    #expect(failure == .invalidPollLimit)
  }
  #expect(mock.reads == 0 && mock.writes == 0)
}

@Test func startIdentifiesAndProgramsA16550AConsole() {
  let mock = UART16550Mock()
  switch UART16550.start(registers: mock, pollLimit: 8) {
  case .success:
    #expect(mock.interruptEnable == 0)
    #expect(mock.lineControl == 0x03)
    #expect(mock.modemControl == 0x03)
    #expect(mock.fifoEnabled)
    #expect(mock.scratch == 0x5a)
    #expect(mock.wire.isEmpty)
  case .failure(let failure):
    Issue.record("unexpected start failure: \(failure)")
  }
}

@Test func startFailsClosedOnAnAbsentStatusWindowBeforeAnyWrite() {
  let mock = UART16550Mock()
  mock.initialStatus = 0xff
  switch UART16550.start(registers: mock, pollLimit: 8) {
  case .success:
    Issue.record("started an absent UART")
  case .failure(let failure):
    #expect(failure == .lineStatusUnreadable(status: 0xff))
  }
  #expect(mock.writes == 0)
}

@Test func startRefusesFIFOlessHardwareBeforeScratchAccess() {
  let mock = UART16550Mock()
  mock.fifoCapable = false
  switch UART16550.start(registers: mock, pollLimit: 8) {
  case .success:
    Issue.record("started a FIFO-less UART")
  case .failure(let failure):
    #expect(failure == .fifoBitsAbsent(interruptIdentification: 0x01))
  }
  #expect(mock.fifoWrites == 1)
  #expect(mock.scratch == 0)
}

@Test func startRefusesAPartWhoseScratchRegisterDoesNotRoundTrip() {
  let mock = UART16550Mock()
  mock.scratchRoundTrips = false
  switch UART16550.start(registers: mock, pollLimit: 8) {
  case .success:
    Issue.record("started a scratchless UART")
  case .failure(let failure):
    #expect(failure == .scratchRoundTripMismatch(probe: 0xa5, readBack: 0xff))
  }
}

@Test func logicalTextUsesSerialNewlinesWithoutDuplicatingCRLF() {
  let mock = UART16550Mock()
  guard var console = startMockUART(mock) else {
    Issue.record("UART did not start")
    return
  }
  switch console.write("a\nb\r\n") {
  case .success(let report):
    #expect(report.logicalBytes == 5)
    #expect(report.wireBytes == 6)
    #expect(report.statusPolls == 6)
  case .failure(let failure):
    Issue.record("unexpected write failure: \(failure)")
  }
  #expect(mock.wire == Array("a\r\nb\r\n".utf8))
}

@Test func binaryBytesAreWrittenExactlyWithoutNewlineTranslation() {
  let mock = UART16550Mock()
  guard var console = startMockUART(mock) else {
    Issue.record("UART did not start")
    return
  }
  let source = TestBytes(bytes: [0, 10, 13, 10, 0xff])
  switch console.write(bytes: source) {
  case .success(let report):
    #expect(report.logicalBytes == 5)
    #expect(report.wireBytes == 5)
  case .failure(let failure):
    Issue.record("unexpected binary write failure: \(failure)")
  }
  #expect(mock.wire == source.bytes)
}

@Test func writeByteIsABinaryPrimitiveForDynamicFormatting() {
  let mock = UART16550Mock()
  guard var console = startMockUART(mock) else {
    Issue.record("UART did not start")
    return
  }
  switch console.writeByte(10) {
  case .success(let polls): #expect(polls == 1)
  case .failure(let failure): Issue.record("unexpected byte failure: \(failure)")
  }
  #expect(mock.wire == [10])
}

@Test func aBusyTransmitterStopsTheWriteAtItsExactLogicalByte() {
  let mock = UART16550Mock()
  mock.readyWriteCount = 1
  guard var console = startMockUART(mock, pollLimit: 3) else {
    Issue.record("UART did not start")
    return
  }
  switch console.write(bytes: TestBytes(bytes: [65, 66, 67])) {
  case .success:
    Issue.record("write completed behind a busy transmitter")
  case .failure(let failure):
    #expect(failure == .transmitterTimeout(logicalOffset: 1, wireBytesWritten: 1, polls: 3))
  }
  #expect(mock.wire == [65])
}

@Test func anUnreadableWriteStatusIsExactMachineEvidence() {
  let mock = UART16550Mock()
  guard var console = startMockUART(mock) else {
    Issue.record("UART did not start")
    return
  }
  mock.statusOverride = 0xff
  switch console.writeByte(65) {
  case .success:
    Issue.record("write succeeded through an absent status window")
  case .failure(let failure):
    #expect(
      failure == .lineStatusUnreadable(
        logicalOffset: 0, wireBytesWritten: 0, status: 0xff, polls: 1))
  }
  #expect(mock.wire.isEmpty)
}

@Test func drainWaitsForTheShiftRegisterWithinTheSameBound() {
  let mock = UART16550Mock()
  mock.transmitterEmpty = false
  mock.busyPolls = 2
  guard var console = startMockUART(mock, pollLimit: 4) else {
    Issue.record("UART did not start")
    return
  }
  switch console.drain() {
  case .success:
    Issue.record("drain completed while the transmitter remained occupied")
  case .failure(let failure):
    #expect(failure == .transmitterTimeout(logicalOffset: 0, wireBytesWritten: 0, polls: 4))
  }
}

@Test func anUnindexableByteSourceIsRefusedBeforeInputOrOutput() {
  let mock = UART16550Mock()
  guard var console = startMockUART(mock) else {
    Issue.record("UART did not start")
    return
  }
  let wireWritesBefore = mock.writes
  switch console.write(bytes: HugeBytes()) {
  case .success:
    Issue.record("wrote a byte source too large to index")
  case .failure(let failure):
    #expect(failure == .malformedByteCount(byteCount: UInt64(Int.max) + 1))
  }
  #expect(mock.writes == wireWritesBefore)
}

@Test func manyBytesCostOneReadyStatusPollPerByte() {
  let mock = UART16550Mock()
  guard var console = startMockUART(mock, pollLimit: 1) else {
    Issue.record("UART did not start")
    return
  }
  var written = 0
  for _ in 0..<256 {
    if case .success = console.writeByte(88) { written += 1 }
  }
  #expect(written == 256)
  #expect(mock.wire.count == 256)
  #expect(mock.wire.allSatisfy { $0 == 88 })
}

@Test func memoryMappedRegistersUseExactlyOneVolatileBytePerLogicalAccess() {
  let allocation = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  defer { allocation.deallocate() }
  for index in 0..<64 { allocation[index] = 0 }
  guard let base = allocation.baseAddress else { return }
  guard var registers = UART16550MemoryMappedRegisters(
    baseAddress: UInt(bitPattern: base), registerStride: 4)
  else {
    Issue.record("representable MMIO register window was refused")
    return
  }
  registers.writeUART16550(.scratch, value: 0x5a)
  #expect(allocation[7 * 4] == 0x5a)
  allocation[5 * 4] = 0x60
  #expect(registers.readUART16550(.lineStatus) == 0x60)
  #expect(UART16550MemoryMappedRegisters(baseAddress: 0, registerStride: 4) == nil)
  #expect(
    UART16550MemoryMappedRegisters(baseAddress: UInt(bitPattern: base), registerStride: 0) == nil)
}
