import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinSyscall
import TarwinUpdate
import TarwinUpdateNet
import Testing

// §29.1 over LibTessera.md section 15: the endpoint-backed train connection
// against a scripted kernel endpoint transport. The gate below behaves as
// the kernel side of the endpoint calls: operations are accepted and their
// completions are posted to the caller's port, and the bytes of the stream
// are answered as a small HTTP range server.

private final class EndpointKernelGate: NativeGate {
  let isa: CallISA = .x64
  var object: [UInt8]
  var writeLimit = Int.max
  var readLimit = Int.max
  var connectError: ErrorCode?

  private var nextHandle: UInt64 = 100
  private var endpoints: Set<UInt64> = []
  private var ports: Set<UInt64> = []
  private var completions: [Completion] = []
  private var request: [UInt8] = []
  private var response: [UInt8] = []
  private var responseAt = 0

  private(set) var writes = 0
  private(set) var reads = 0
  private(set) var closedHandles: [UInt64] = []
  private(set) var shutdownEndpoints: [UInt64] = []
  private(set) var connected = false
  private(set) var requestText = ""

  init(object: [UInt8]) { self.object = object }

  private func error(_ code: ErrorCode) -> CallResult {
    CallResult(status: TesseraError(code, subsystem: .kernel).status)
  }

  private func completion(key: UInt64, result0: UInt64 = 0, error: ErrorCode? = nil) {
    var completion = Completion(key: key)
    completion.result0 = result0
    completion.words.3 = UInt64(CompletionKind.net.rawValue).littleEndian
    if let error {
      let failure = TesseraError(error, subsystem: .network)
      completion.words.1 = failure.status.littleEndian
      completion.words.2 = failure.detail.littleEndian
    }
    completions.append(completion)
  }

  private func buffer(_ word: UInt64) -> Buffer? {
    guard let pointer = UnsafePointer<Buffer>(bitPattern: UInt(word)) else { return nil }
    return pointer.pointee
  }

  private func serveRequest() {
    guard response.isEmpty, let text = String(bytes: request, encoding: .utf8),
      text.hasSuffix("\r\n\r\n")
    else { return }
    requestText = text
    var start = 0
    var end = -1
    for line in text.split(separator: "\r\n") where line.hasPrefix("Range: bytes=") {
      let range = line.dropFirst("Range: bytes=".count).split(separator: "-")
      if range.count == 2, let first = Int(range[0]), let last = Int(range[1]) {
        start = first
        end = last
      }
    }
    guard start >= 0, end >= start, end < object.count else { return }
    let count = end - start + 1
    let head = """
      HTTP/1.1 206 Partial Content\r
      Content-Length: \(count)\r
      Content-Range: bytes \(start)-\(end)/\(object.count)\r
      \r\n
      """
    response = Array(head.utf8) + object[start...end]
  }

  func enter(number: UInt64, registers r: CallRegisters) -> CallResult {
    switch number {
    case TarwinSyscall.TarwinCall.portCreate:
      nextHandle += 1
      ports.insert(nextHandle)
      return CallResult(first: nextHandle)

    case TarwinSyscall.TarwinCall.endpointCreate:
      guard r.a0 == UInt64(AddressFamily.ipv4.rawValue), r.a1 == UInt64(NetProtocol.tcp.rawValue)
      else { return error(.invalidArgument) }
      nextHandle += 1
      endpoints.insert(nextHandle)
      return CallResult(first: nextHandle)

    case TarwinSyscall.TarwinCall.endpointConnect:
      guard endpoints.contains(r.a0), ports.contains(r.a2), r.a1 != 0 else {
        return error(.invalidHandle)
      }
      if let connectError {
        completion(key: r.a3, error: connectError)
      } else {
        connected = true
        completion(key: r.a3)
      }
      return CallResult()

    case TarwinSyscall.TarwinCall.endpointSend:
      guard endpoints.contains(r.a0), ports.contains(r.a4), r.a2 == 1,
        let first = buffer(r.a1), first.address != 0, first.length > 0
      else { return error(.invalidArgument) }
      let offered = Int(first.length)
      let taken = min(offered, writeLimit)
      if let bytes = UnsafeRawPointer(bitPattern: UInt(first.address)), taken > 0 {
        request.append(contentsOf: UnsafeBufferPointer(
          start: bytes.assumingMemoryBound(to: UInt8.self), count: taken))
      }
      writes += 1
      serveRequest()
      completion(key: r.a5, result0: UInt64(taken))
      return CallResult()

    case TarwinSyscall.TarwinCall.endpointReceive:
      guard endpoints.contains(r.a0), ports.contains(r.a4), r.a2 == 1,
        let first = buffer(r.a1), first.address != 0, first.length > 0
      else { return error(.invalidArgument) }
      let left = response.count - responseAt
      let count = min(Int(first.length), left, readLimit)
      if count > 0, let output = UnsafeMutableRawPointer(bitPattern: UInt(first.address)) {
        response.withUnsafeBytes { bytes in
          output.copyMemory(from: bytes.baseAddress!.advanced(by: responseAt), byteCount: count)
        }
        responseAt += count
      }
      reads += 1
      completion(key: r.a5, result0: UInt64(count))
      return CallResult()

    case TarwinSyscall.TarwinCall.portWait:
      guard ports.contains(r.a0), r.a1 != 0, r.a2 >= 1, !completions.isEmpty else {
        return error(.timeout)
      }
      var completion = completions.removeFirst()
      withUnsafeBytes(of: &completion) { bytes in
        UnsafeMutableRawPointer(bitPattern: UInt(r.a1))!.copyMemory(
          from: bytes.baseAddress!, byteCount: bytes.count)
      }
      return CallResult(first: 1)

    case TarwinSyscall.TarwinCall.endpointShutdown:
      guard endpoints.contains(r.a0) else { return error(.invalidHandle) }
      shutdownEndpoints.append(r.a0)
      return CallResult()

    case TarwinSyscall.TarwinCall.handleClose:
      guard endpoints.contains(r.a0) || ports.contains(r.a0) else {
        return error(.invalidHandle)
      }
      endpoints.remove(r.a0)
      ports.remove(r.a0)
      closedHandles.append(r.a0)
      return CallResult()

    default:
      return error(.unsupported)
    }
  }
}

private func trainObject() -> [UInt8] {
  var object: [UInt8] = []
  object.reserveCapacity(512)
  for i in 0..<512 { object.append(UInt8(truncatingIfNeeded: i * 37 + 11)) }
  return object
}

@Test func anEndpointConnectionCarriesAnHTTPRangeExchange() throws {
  let object = trainObject()
  let gate = EndpointKernelGate(object: object)
  gate.writeLimit = 17
  gate.readLimit = 5
  let connection = EndpointTrainConnection(
    gate: gate, remote: NetAddress(ipv4: (127, 0, 0, 1), port: 8080))

  let hostBytes = Array("updates.example".utf8)
  let prefixBytes = Array("/trains/26.11.2/".utf8)
  var scratchBytes = [UInt8](repeating: 0, count: 2048)
  var outputBytes = [UInt8](repeating: 0, count: 37)
  let count = try hostBytes.withUnsafeBytes { host in
    try prefixBytes.withUnsafeBytes { prefix in
      try scratchBytes.withUnsafeMutableBytes { scratch in
        let made = HttpTrainSource(
          connection: connection, host: host, prefix: prefix, slot: .b, scratch: scratch)
        var source = try #require(made)
        return outputBytes.withUnsafeMutableBytes { output in
          source.read(.delta, at: 11, into: output)
        }
      }
    }
  }

  #expect(count == 37)
  #expect(outputBytes == Array(object[11..<48]))
  #expect(gate.connected)
  #expect(gate.writes > 1)
  #expect(gate.reads > 1)
  #expect(gate.requestText.contains("GET /trains/26.11.2/IMAGE-B.TDL HTTP/1.1"))
  #expect(gate.requestText.contains("Range: bytes=11-47"))
}

@Test func aRefusedConnectOpensNothingAndReportsTheNetworkError() {
  let gate = EndpointKernelGate(object: trainObject())
  gate.connectError = .connectionRefused
  let connection = EndpointTrainConnection(
    gate: gate, remote: NetAddress(ipv4: (127, 0, 0, 1), port: 8080))

  let refused = connection.open()
  #expect(!refused)
  #expect(connection.lastError?.code == .connectionRefused)
  #expect(gate.closedHandles.count == 2)
  #expect(gate.shutdownEndpoints.count == 1)
  #expect(!connection.isOpen)
}

@Test func closeFinishesTheEndpointAndAReopenUsesFreshHandles() {
  let gate = EndpointKernelGate(object: trainObject())
  let connection = EndpointTrainConnection(
    gate: gate, remote: NetAddress(ipv4: (127, 0, 0, 1), port: 8080))

  let opened = connection.open()
  #expect(opened)
  let firstClosed = gate.closedHandles.count
  connection.close()
  #expect(gate.closedHandles.count == firstClosed + 2)
  #expect(gate.shutdownEndpoints.count == 1)
  #expect(!connection.isOpen)

  let reopened = connection.open()
  #expect(reopened)
  #expect(gate.closedHandles.count == firstClosed + 2)
  connection.close()
  #expect(gate.closedHandles.count == firstClosed + 4)
  #expect(gate.shutdownEndpoints.count == 2)
}
