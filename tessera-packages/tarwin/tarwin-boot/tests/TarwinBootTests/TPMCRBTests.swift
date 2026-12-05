import KCore
import TarwinBoot
import Testing

private final class CRBBacking {
  var bytes: [UInt8]

  init(count: Int) {
    bytes = Array(repeating: 0, count: count)
  }
}

private struct CRBMemory: ByteBuffer {
  let backing: CRBBacking

  func byteCount() -> UInt64 { UInt64(backing.bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { backing.bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { backing.bytes[Int(offset)] = value }
}

private final class CRB: TPMCRBRegisters {
  var locality: UInt32 = 0x80
  var request: UInt32 = 0
  var status: UInt32 = 0
  var cancel: UInt32 = 0
  var start: UInt32 = 0
  var completionDelay = 0
  var replyLength: UInt8 = 11
  var replyByte: UInt8 = 42
  var grantLocality = true
  var clearCancel = true
  var commandBacking: CRBBacking
  var responseBacking: CRBBacking
  var commandBase: UInt64
  var responseBase: UInt64
  var commandBytes: UInt32
  var responseBytes: UInt32
  var localityRequests = 0
  var localityReleases = 0
  var readyRequests = 0
  var startWrites = 0
  var executions = 0
  var writeOrders = 0
  var readOrders = 0

  init(
    commandBacking: CRBBacking, responseBacking: CRBBacking,
    commandBase: UInt64, responseBase: UInt64, commandBytes: UInt32 = 4096,
    responseBytes: UInt32 = 4096
  ) {
    self.commandBacking = commandBacking
    self.responseBacking = responseBacking
    self.commandBase = commandBase
    self.responseBase = responseBase
    self.commandBytes = commandBytes
    self.responseBytes = responseBytes
  }

  func localityState() -> UInt32 { locality }
  func setLocalityControl(_ value: UInt32) {
    if value == TPMCRBBits.localityRequestAccess {
      localityRequests += 1
      if grantLocality { locality |= TPMCRBBits.localityAssigned }
    }
    if value == TPMCRBBits.localityRelinquish {
      localityReleases += 1
      locality &= ~TPMCRBBits.localityAssigned
    }
  }
  func controlRequest() -> UInt32 { request }
  func setControlRequest(_ value: UInt32) {
    if value == TPMCRBBits.controlCommandReady { readyRequests += 1 }
    request = 0
  }
  func controlStatus() -> UInt32 { status }
  func controlCancel() -> UInt32 { cancel }
  func setControlCancel(_ value: UInt32) {
    cancel = clearCancel ? value : TPMCRBBits.controlCancelInvoke
  }
  func controlStart() -> UInt32 {
    if start != 0 {
      if completionDelay > 0 {
        completionDelay -= 1
      } else {
        execute()
        start = 0
      }
    }
    return start
  }
  func setControlStart(_ value: UInt32) {
    guard value == TPMCRBBits.controlStartInvoke else { return }
    startWrites += 1
    start = value
  }
  func commandSize() -> UInt32 { commandBytes }
  func commandAddress() -> UInt64 { commandBase }
  func responseSize() -> UInt32 { responseBytes }
  func responseAddress() -> UInt64 { responseBase }
  func orderCommandWrites() { writeOrders += 1 }
  func orderResponseReads() { readOrders += 1 }

  private func execute() {
    executions += 1
    let reply: [UInt8] = [0x80, 1, 0, 0, 0, replyLength, 0, 0, 0, 0, replyByte]
    for i in 0..<min(reply.count, responseBacking.bytes.count) {
      responseBacking.bytes[i] = reply[i]
    }
  }
}

private func crbCommand() -> [UInt8] {
  [0x80, 1, 0, 0, 0, 10, 0, 0, 0, 0, 0xcc, 0xcc]
}

private func crbFixture(
  responseLength: UInt8 = 11, completionDelay: Int = 1
) -> (CRB, CRBMemory, CRBMemory) {
  let commandBacking = CRBBacking(count: 4096)
  let responseBacking = CRBBacking(count: 4096)
  let io = CRB(
    commandBacking: commandBacking, responseBacking: responseBacking,
    commandBase: 0x1000, responseBase: 0x2000)
  io.replyLength = responseLength
  io.completionDelay = completionDelay
  return (io, CRBMemory(backing: commandBacking), CRBMemory(backing: responseBacking))
}

@Test func crbLayoutAndControlBitsAreTheHardwareInterface() {
  #expect(TPMCRBLayout.localityState == 0 && TPMCRBLayout.localityControl == 8)
  #expect(TPMCRBLayout.controlCommandSize == 0x18 && TPMCRBLayout.controlAreaSize == 0x30)
  #expect(TPMCRBBits.localityRequestAccess == 1 && TPMCRBBits.localityRelinquish == 2)
  #expect(TPMCRBBits.controlCommandReady == 1 && TPMCRBBits.controlStartInvoke == 1)
}

@Test func crbCopiesOneCommandAndReadsOnlyTheDeclaredReply() throws {
  let (io, command, response) = crbFixture()
  var buffer = crbCommand()
  try buffer.withUnsafeMutableBytes {
    var port = try #require(
      TPMCRB(
        registers: io,
        command: TPMCRBMemory(buffer: command, physicalAddress: 0x1000),
        response: TPMCRBMemory(buffer: response, physicalAddress: 0x2000),
        scratch: $0, pollLimit: 32))
    #expect(port.submit(10) == 11)
    #expect(port.byteAt(10) == 42 && port.byteAt(11) == 0xcc)
    #expect(!port.stopped && port.failure == nil)
  }
  #expect(
    io.localityRequests == 1 && io.localityReleases == 1 && io.readyRequests == 1
      && io.startWrites == 1 && io.executions == 1 && io.writeOrders == 1
      && io.readOrders == 1)
}

@Test func crbRejectsDistinctOverlappingWindowsBeforeExecution() throws {
  let commandBacking = CRBBacking(count: 4096)
  let responseBacking = CRBBacking(count: 4096)
  let io = CRB(
    commandBacking: commandBacking, responseBacking: responseBacking,
    commandBase: 0x1000, responseBase: 0x1000, commandBytes: 4096, responseBytes: 2048)
  var buffer = crbCommand()
  try buffer.withUnsafeMutableBytes {
    var port = try #require(
      TPMCRB(
        registers: io,
        command: TPMCRBMemory(buffer: CRBMemory(backing: commandBacking), physicalAddress: 0x1000),
        response: TPMCRBMemory(buffer: CRBMemory(backing: responseBacking), physicalAddress: 0x1000),
        scratch: $0, pollLimit: 32))
    #expect(port.submit(10) == 0)
    #expect(port.stopped && port.failure == .overlappingWindowsDiffer)
  }
  #expect(io.executions == 0 && io.localityReleases == 1)
}

@Test func crbAcceptsOneIdenticalCommandAndResponseWindow() throws {
  let backing = CRBBacking(count: 4096)
  let io = CRB(
    commandBacking: backing, responseBacking: backing,
    commandBase: 0x1000, responseBase: 0x1000, commandBytes: 4096, responseBytes: 4096)
  io.completionDelay = 1
  var buffer = crbCommand()
  try buffer.withUnsafeMutableBytes {
    var port = try #require(
      TPMCRB(
        registers: io,
        command: TPMCRBMemory(buffer: CRBMemory(backing: backing), physicalAddress: 0x1000),
        response: TPMCRBMemory(buffer: CRBMemory(backing: backing), physicalAddress: 0x1000),
        scratch: $0, pollLimit: 32))
    #expect(port.submit(10) == 11)
    #expect(!port.stopped && port.failure == nil)
  }
  #expect(io.startWrites == 1 && io.executions == 1 && io.localityReleases == 1)
}

@Test func crbCompletionTimeoutNeverStartsTheCommandTwice() throws {
  let (io, command, response) = crbFixture(completionDelay: 100)
  var buffer = crbCommand()
  try buffer.withUnsafeMutableBytes {
    var port = try #require(
      TPMCRB(
        registers: io,
        command: TPMCRBMemory(buffer: command, physicalAddress: 0x1000),
        response: TPMCRBMemory(buffer: response, physicalAddress: 0x2000),
        scratch: $0, pollLimit: 16))
    #expect(port.submit(10) == 0)
    #expect(port.stopped && port.failure == .completionTimeout)
    #expect(port.submit(10) == 0)
  }
  #expect(io.startWrites == 1 && io.executions == 0 && io.localityReleases == 1)
}

@Test func crbMalformedReplyIsTerminalAfterOneExecution() throws {
  for length: UInt8 in [9, 255] {
    let (io, command, response) = crbFixture(responseLength: length)
    var buffer = crbCommand()
    try buffer.withUnsafeMutableBytes {
      var port = try #require(
        TPMCRB(
          registers: io,
          command: TPMCRBMemory(buffer: command, physicalAddress: 0x1000),
          response: TPMCRBMemory(buffer: response, physicalAddress: 0x2000),
          scratch: $0, pollLimit: 32))
      #expect(port.submit(10) == 0)
      #expect(port.stopped && port.failure == .malformedResponse)
    }
    #expect(io.executions == 1 && io.localityReleases == 1)
  }
}

@Test func crbPreStartEvidenceNamesTheExactRefusal() throws {
  for variant in 0..<4 {
    let (io, command, response) = crbFixture()
    let expected: TPMCRBFailure
    switch variant {
    case 0:
      io.grantLocality = false
      expected = .localityNotGranted
    case 1:
      io.commandBase = 0x3000
      expected = .commandWindowMismatch
    case 2:
      io.start = TPMCRBBits.controlStartInvoke
      io.completionDelay = 100
      expected = .deviceBusy
    default:
      io.clearCancel = false
      expected = .cancelDidNotClear
    }
    var buffer = crbCommand()
    try buffer.withUnsafeMutableBytes {
      var port = try #require(
        TPMCRB(
          registers: io,
          command: TPMCRBMemory(buffer: command, physicalAddress: 0x1000),
          response: TPMCRBMemory(buffer: response, physicalAddress: 0x2000),
          scratch: $0, pollLimit: 24))
      #expect(port.submit(10) == 0)
      #expect(port.failure == expected)
    }
    #expect(io.executions == 0)
  }
}
