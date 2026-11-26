import FuzzCore
import TarwinBoot
import TarwinUpdate

// Surface 7: the HTTP train source (UP-040). The server is the network: it
// fragments responses anywhere, answers the wrong status, the wrong range,
// a head that is not one, a body that ends early, and drops connections.
// The oracle: bytes a read delivers are exactly the body bytes the server
// sent after the response's first empty line, in their order; a sound
// exchange delivers exactly the object's bytes of the range asked for; and
// nothing outside the caller's buffer is ever written.

extension UpdateFuzz {
  /// A connection scripting a server. Each completed request draws the next
  /// scripted response, fed in fragments of the scripted sizes. Every byte
  /// fed past the response's first empty line — what the implementation
  /// takes the body to be — is remembered in `bodyStream`, so a read's
  /// deliveries can be held to exactly what was sent.
  final class Line: TrainConnection {
    var responses: [[UInt8]]
    var fragments: [Int]
    var fragmentAt = 0
    var failOpen = 0
    var failSend = 0
    var failReceive = 0
    var operations = 0
    var requestsSent = 0
    var served = 0
    var fed = 0
    var opened = false
    var openCount = 0
    var closes = 0
    var bodyStream: [UInt8] = []
    var sent: [UInt8] = []
    /// Responses whose bodies end before their declared length. Over a
    /// real connection such a truncation is indistinguishable from the
    /// bytes that follow, so the only thing a server can mean by it is
    /// that the connection ends there: receives draw nothing more until
    /// the connection is opened again.
    var truncated: Set<Int> = []
    var truncatedEnded = false

    init(responses: [[UInt8]], fragments: [Int]) {
      self.responses = responses
      self.fragments = fragments.isEmpty ? [9] : fragments
    }

    func open() -> Bool {
      operations += 1
      openCount += 1
      if failOpen > 0 { failOpen -= 1; return false }
      opened = true
      truncatedEnded = false
      // A new connection answers its request from the response's start,
      // as a server's does.
      fed = 0
      return true
    }

    func send(_ bytes: UnsafeRawBufferPointer) -> Int? {
      operations += 1
      guard opened else { return nil }
      if failSend > 0 { failSend -= 1; return nil }
      // A short send is what a connection does, never a failure.
      let count = min(bytes.count, 1 + (operations * 7) % max(1, bytes.count))
      for i in 0..<count {
        sent.append(bytes[i])
        if sent.count >= 4, sent[sent.count - 4] == 0x0d, sent[sent.count - 3] == 0x0a,
          sent[sent.count - 2] == 0x0d, sent[sent.count - 1] == 0x0a
        {
          requestsSent += 1
        }
      }
      return count
    }

    func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int? {
      operations += 1
      guard opened else { return nil }
      if failReceive > 0 { failReceive -= 1; return nil }
      // Responses answer requests in order; past the script the server has
      // nothing more to say, which a close of the stream is.
      if truncatedEnded { return 0 }
      let index = served
      guard index < responses.count, requestsSent > index else { return 0 }
      let response = responses[index]
      guard fed < response.count else { return 0 }
      let size = max(1, fragments[fragmentAt % fragments.count])
      fragmentAt += 1
      let count = min(size, buffer.count, response.count - fed)
      let headEnd = UpdateFuzz.headEnd(response)
      for i in 0..<count {
        buffer[i] = response[fed + i]
        if fed + i >= headEnd { bodyStream.append(response[fed + i]) }
      }
      fed += count
      if fed == response.count {
        if truncated.contains(index) { truncatedEnded = true }
        served += 1
        fed = 0
      }
      return count
    }

    func close() {
      closes += 1
      opened = false
    }
  }

  /// The end of the head in `response`: the byte after its first empty
  /// line, or the end when there is none.
  static func headEnd(_ bytes: [UInt8]) -> Int {
    var at = 0
    while at + 4 <= bytes.count {
      if bytes[at] == 0x0d, bytes[at + 1] == 0x0a, bytes[at + 2] == 0x0d, bytes[at + 3] == 0x0a {
        return at + 4
      }
      at += 1
    }
    return bytes.count
  }

  /// A response head for `status`, with the range and length fields the
  /// case picks. `extra` adds a field a sound answer never carries.
  static func head(
    _ bytes: inout FuzzBytes, status: UInt16, range: (UInt64, UInt64)?, length: UInt64?,
    extra: Bool
  ) -> [UInt8] {
    var out = Array("HTTP/1.1 \(status) x\r\n".utf8)
    if let length {
      out += Array("Content-Length: \(length)\r\n".utf8)
    }
    if let range {
      out += Array("Content-Range: bytes \(range.0)-\(range.1)/2400\r\n".utf8)
    }
    if extra {
      switch bytes.u8() % 5 {
      case 0: out += Array("Connection: close\r\n".utf8)
      case 1: out += Array("Transfer-Encoding: chunked\r\n".utf8)
      case 2: out += Array("Content-Encoding: gzip\r\n".utf8)
      case 3: out += Array("content-length: \(length ?? 0)\r\n".utf8)  // a duplicate
      default: out += Array("X-Pad: ".utf8) + [UInt8](repeating: 0x20, count: 40) + Array("\r\n".utf8)
      }
    }
    out += Array("\r\n".utf8)
    return out
  }

  static func httpCase(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "http:done")
    // The object the server publishes: patterned bytes, so the harness
    // knows every one of them.
    let objectBytes = 32 + Int(bytes.u8() % 96)
    let object: [UInt8] = (0..<objectBytes).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 0x21) }
    let slot: BootSlot = bytes.u8() & 1 == 0 ? .a : .b
    let askedOffset = UInt64(bytes.u8() % UInt8(truncatingIfNeeded: objectBytes / 2 + 1))
    let readLength = 1 + Int(bytes.u8() % 64)

    // Up to three responses. The first is the sound answer, unmutated:
    // the exact range of the first read with the object's bytes. The rest
    // are the network's own.
    var responses: [[UInt8]] = []
    let soundLast = askedOffset + UInt64(readLength) - 1
    var first = head(&bytes, status: 206, range: (askedOffset, soundLast), length: UInt64(readLength), extra: false)
    let start = Int(askedOffset)
    for i in 0..<readLength {
      first.append(start + i < object.count ? object[start + i] : 0)
    }
    responses.append(first)
    var truncatedIndexes: Set<Int> = []
    for template in 0..<2 {
      switch bytes.u8() % 8 {
      case 0, 1:
        // A range answer that is not the range asked for.
        let other = askedOffset &+ 1 &+ UInt64(bytes.u8() % 3)
        var response = head(
          &bytes, status: 206, range: (other, other + UInt64(readLength) - 1),
          length: UInt64(readLength), extra: bytes.u8() & 1 != 0)
        response += (0..<readLength).map { object[$0 % object.count] }
        responses.append(response)
      case 2:
        // The whole object, whatever was asked.
        var response = head(&bytes, status: 200, range: nil, length: UInt64(object.count), extra: false)
        response += object
        responses.append(response)
      case 3:
        // No such range or object.
        responses.append(
          head(&bytes, status: [404, 410, 416][Int(bytes.u8() % 3)], range: nil, length: 0, extra: false))
      case 4:
        // A sound head the mutations break, with a body behind it.
        var broken = head(
          &bytes, status: 206, range: (askedOffset, askedOffset + UInt64(readLength) - 1),
          length: UInt64(readLength), extra: false)
        let patches = 1 + Int(bytes.u8() % 3)
        for _ in 0..<patches {
          let at = Int(bytes.u8()) % max(1, broken.count)
          broken[at] ^= UInt8(1 + Int(bytes.u8()) % 255)
        }
        responses.append(broken + (0..<readLength).map { object[$0 % object.count] })
      case 5:
        // A status neither carrying the range nor ending the object.
        responses.append(
          head(&bytes, status: [301, 500, 503, 101][Int(bytes.u8() % 4)], range: nil, length: 0, extra: false))
      case 6:
        // The connection ends inside the body.
        var response = head(
          &bytes, status: 206, range: (askedOffset, soundLast), length: UInt64(readLength),
          extra: false)
        let cutBody = Int(bytes.u8() % UInt8(truncatingIfNeeded: readLength))
        for i in 0..<cutBody {
          response.append(start + i < object.count ? object[start + i] : 0)
        }
        truncatedIndexes.insert(1 + template)
        responses.append(response)
      default:
        // A sound answer carrying a field one never carries.
        var response = head(
          &bytes, status: 206, range: (askedOffset, soundLast), length: UInt64(readLength),
          extra: true)
        for i in 0..<readLength {
          response.append(start + i < object.count ? object[start + i] : 0)
        }
        responses.append(response)
      }
    }
    var fragments: [Int] = []
    for _ in 0..<3 { fragments.append(1 + Int(bytes.u8() % 31)) }
    let line = Line(responses: responses, fragments: fragments)
    line.truncated = truncatedIndexes
    switch bytes.u8() % 4 {
    case 1: line.failReceive = 1 + Int(bytes.u8() % 2)
    case 2: line.failSend = 1
    case 3: line.failOpen = 1
    default: break
    }

    let scratchBytes = 1024 + Int(bytes.u8() % 2) * 1024
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
    defer { scratch.deallocate() }
    let host = Array("train".utf8)
    let prefix = Array("/t/".utf8)
    let made = host.withUnsafeBytes { hostBytes in
      prefix.withUnsafeBytes { prefixBytes in
        HttpTrainSource(
          connection: line, host: hostBytes, prefix: prefixBytes, slot: slot, scratch: scratch)
      }
    }
    guard var source = made else {
      result.fail("http-source-refused-sound-arguments")
      return result
    }

    // Reads. The buffer carries a canary on both sides, so a write outside
    // it shows.
    let reads = 1 + Int(bytes.u8() % 3)
    for round in 0..<reads {
      let artifact = TrainArtifact(rawValue: bytes.u8() % 5) ?? .manifest
      let count = round == 0 ? readLength : 1 + Int(bytes.u8() % 64)
      let offset = round == 0 ? askedOffset : UInt64(bytes.u8() % UInt8(truncatingIfNeeded: objectBytes / 2 + 1))
      let allocation = UnsafeMutableRawBufferPointer.allocate(byteCount: count + 32, alignment: 16)
      defer { allocation.deallocate() }
      for i in 0..<allocation.count { allocation[i] = 0xcd }
      let buffer = UnsafeMutableRawBufferPointer(rebasing: allocation[16..<(16 + count)])
      let operationsBefore = line.operations
      let bodyBefore = line.bodyStream.count
      let servedBefore = line.served
      let delivered = source.read(artifact, at: offset, into: buffer)
      result.require(line.operations - operationsBefore < 4000, "http-read-unbounded")
      if let delivered, delivered > 0 {
        result.require(delivered <= count, "http-read-outside-buffer")
        // What was delivered is exactly what the server sent as the body,
        // byte for byte and in order, however it was fragmented.
        let fedBytes = Array(line.bodyStream[bodyBefore...])
        result.require(delivered == fedBytes.count, "http-body-count-differs")
        if delivered == fedBytes.count {
          var exact = true
          for i in 0..<delivered where buffer[i] != fedBytes[i] { exact = false }
          result.require(exact, "http-body-bytes-differ")
        }
        // The first read of a sound first answer, undisturbed, is the
        // object's bytes of the range asked for, whole.
        if round == 0, servedBefore == 0, line.failReceive == 0, line.failSend == 0,
          line.failOpen == 0, delivered == count
        {
          var exact = true
          for i in 0..<count {
            let want = start + i < object.count ? object[start + i] : 0
            if buffer[i] != want { exact = false }
          }
          result.require(exact, "sound-read-differs")
          result.edge("http:read:sound")
        }
        result.edge("http:read:delivered")
      } else if delivered == 0 {
        result.edge("http:read:ended")
      } else {
        result.edge("http:read:failed")
        result.require(source.lastFailure != nil, "http-failure-unreported")
      }
      // The canary around the buffer is untouched.
      var canary = true
      for i in 0..<16 where allocation[i] != 0xcd { canary = false }
      for i in (16 + count)..<allocation.count where allocation[i] != 0xcd { canary = false }
      result.require(canary, "http-write-outside-buffer")
    }
    result.edge("http:opens:\(min(line.openCount, 3))")
    result.edge("http:closes:\(min(line.closes, 3))")
    return result
  }
}
