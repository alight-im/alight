// Tarwin §29.1 ("The update service downloads a train's boot set and system
// image delta"): a train served by an HTTP/1.1 server, as the source of a
// download (decision UP-040). Each read is one range request for exactly the
// bytes asked for, on a connection kept open between reads, so a download
// costs per byte fetched and resumes at any offset. The server is as
// untrusted as any transport: the download checks every byte against the
// signed manifest, and this source only has to deliver the bytes of the
// range it asked for or say that it could not.

import TarwinBoot

/// A byte stream to the server that publishes trains: a TCP connection, or
/// one inside a secure channel. The update service supplies it over
/// LibTessera's stream endpoints.
public protocol TrainConnection {
  /// Connect. False when the server cannot be reached now.
  mutating func open() -> Bool
  /// Send bytes from the start of `bytes` and return how many were taken;
  /// nil when the connection failed.
  mutating func send(_ bytes: UnsafeRawBufferPointer) -> Int?
  /// Receive into `buffer` and return how many bytes arrived: zero when the
  /// peer finished, nil when the connection failed.
  mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Int?
  /// Drop the connection. A later `open` starts a new one.
  mutating func close()
}

/// Why the last read of an `HttpTrainSource` delivered nothing.
public enum HttpTrainFailure: Equatable, Sendable {
  /// The server could not be reached.
  case unreachable
  /// The connection ended before a whole response arrived.
  case connectionLost
  /// The response is not one this source can take bytes from: not HTTP, a
  /// head larger than the scratch memory, no usable length, or a body in a
  /// transfer or content coding.
  case malformedResponse
  /// The server answered with a status that neither carries the range nor
  /// says the object ends.
  case status(UInt16)
  /// The server answered with other bytes than the range asked for: the
  /// whole object where a part was wanted, or another range.
  case rangeIgnored
}

/// The name of a train's object under the prefix a server publishes it at:
/// the names a carried train has on a FAT volume (decision UP-036).
func trainObjectName(_ artifact: TrainArtifact, slot: BootSlot) -> StaticString {
  switch (artifact, slot) {
  case (.manifest, .a): return "TRAIN-A.MAN"
  case (.manifest, .b): return "TRAIN-B.MAN"
  case (.signature, .a): return "TRAIN-A.SIG"
  case (.signature, .b): return "TRAIN-B.SIG"
  case (.bootSet, .a): return "BOOT-A.TIR"
  case (.bootSet, .b): return "BOOT-B.TIR"
  case (.bootSetSignature, .a): return "BOOT-A.SIG"
  case (.bootSetSignature, .b): return "BOOT-B.SIG"
  case (.delta, .a): return "IMAGE-A.TDL"
  case (.delta, .b): return "IMAGE-B.TDL"
  }
}

/// The least scratch memory an `HttpTrainSource` works with: room for a
/// response head.
public let httpTrainScratchMinimum = 1024

/// A train published by an HTTP/1.1 server under `prefix`, for `slot`.
public struct HttpTrainSource<C: TrainConnection>: TrainTransport {
  var connection: C
  var connected = false
  let host: UnsafeRawBufferPointer
  let prefix: UnsafeRawBufferPointer
  let slot: BootSlot
  let scratch: UnsafeMutableRawBufferPointer
  /// The edition the reads are for.
  var edition = TrainEdition.wholeImage
  /// Why the last read returned nil; nil after a read that delivered bytes
  /// or found the object's end.
  public private(set) var lastFailure: HttpTrainFailure? = nil

  /// `host` is the server's name as the `Host` field carries it, `prefix`
  /// the path the train's objects are under, starting and ending with `/`.
  /// Both, and `scratch`, must stay valid while the source is used. Nil
  /// when either holds a byte that cannot appear in a request line or field
  /// value, or when `scratch` cannot hold a request and a response head.
  public init?(
    connection: consuming C, host: UnsafeRawBufferPointer, prefix: UnsafeRawBufferPointer,
    slot: BootSlot, scratch: UnsafeMutableRawBufferPointer
  ) {
    guard !host.isEmpty, prefix.count >= 1, prefix[0] == 0x2f, prefix[prefix.count - 1] == 0x2f
    else { return nil }
    for byte in host { guard byte > 0x20, byte < 0x7f else { return nil } }
    for byte in prefix { guard byte > 0x20, byte < 0x7f else { return nil } }
    // The request: both texts, an object name, two 20-digit numbers and
    // the fixed words.
    guard scratch.count >= httpTrainScratchMinimum,
      host.count <= scratch.count, prefix.count <= scratch.count - host.count,
      scratch.count - host.count - prefix.count >= 240
    else { return nil }
    self.connection = connection
    self.host = host
    self.prefix = prefix
    self.slot = slot
    self.scratch = scratch
  }

  /// The objects of the delta from the snapshot with root R are under
  /// `FROM-<R as 64 lowercase hexadecimal digits>/` below the prefix; the
  /// whole image's, and the boot set of every edition, are at the prefix.
  public mutating func ask(for edition: TrainEdition) { self.edition = edition }

  /// The connection, for the caller that set it up.
  public var underlying: C {
    _read { yield connection }
    _modify { yield &connection }
  }

  private enum Outcome {
    case delivered(Int)
    case ended
    case failed(HttpTrainFailure)
    /// A connection kept from an earlier read gave nothing back: the server
    /// had closed it. The request is repeated once on a new one.
    case stale
  }

  public mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard !buffer.isEmpty, offset <= UInt64.max - UInt64(buffer.count) else {
      lastFailure = .malformedResponse
      return nil
    }
    var outcome = exchange(artifact, at: offset, into: buffer)
    if case .stale = outcome {
      outcome = exchange(artifact, at: offset, into: buffer)
    }
    switch outcome {
    case .delivered(let count):
      lastFailure = nil
      return count
    case .ended:
      lastFailure = nil
      return 0
    case .failed(let failure):
      lastFailure = failure
      return nil
    case .stale:
      lastFailure = .connectionLost
      return nil
    }
  }

  private mutating func drop() {
    if connected { connection.close() }
    connected = false
  }

  private mutating func fail(_ failure: HttpTrainFailure) -> Outcome {
    drop()
    return .failed(failure)
  }

  /// Write the request for `count` bytes of `artifact` from `offset` into
  /// the scratch memory and return its length.
  private func request(_ artifact: TrainArtifact, at offset: UInt64, count: Int) -> Int {
    var at = 0
    func put(_ text: StaticString) {
      text.withUTF8Buffer { bytes in
        for byte in bytes {
          scratch[at] = byte
          at += 1
        }
      }
    }
    func put(_ bytes: UnsafeRawBufferPointer) {
      for byte in bytes {
        scratch[at] = byte
        at += 1
      }
    }
    func put(_ number: UInt64) {
      var digits = 1
      var scale: UInt64 = 1
      while number / scale >= 10 {
        scale *= 10
        digits += 1
      }
      for _ in 0..<digits {
        scratch[at] = 0x30 + UInt8(truncatingIfNeeded: (number / scale) % 10)
        at += 1
        scale /= 10
      }
    }
    put("GET ")
    put(prefix)
    if case .delta(let root) = edition, artifact != .bootSet, artifact != .bootSetSignature {
      put("FROM-")
      for i in 0..<32 {
        let byte = root.byte(i)
        let high = byte >> 4
        let low = byte & 15
        scratch[at] = high < 10 ? 0x30 + high : 0x57 + high
        scratch[at + 1] = low < 10 ? 0x30 + low : 0x57 + low
        at += 2
      }
      put("/")
    }
    put(trainObjectName(artifact, slot: slot))
    put(" HTTP/1.1\r\nHost: ")
    put(host)
    put("\r\nRange: bytes=")
    put(offset)
    put("-")
    put(offset + UInt64(count) - 1)
    put("\r\nAccept-Encoding: identity\r\n\r\n")
    return at
  }

  private mutating func exchange(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Outcome {
    var reused = connected
    if !connected {
      guard connection.open() else { return .failed(.unreachable) }
      connected = true
      reused = false
    }
    let length = request(artifact, at: offset, count: buffer.count)
    var sent = 0
    while sent < length {
      guard
        let count = connection.send(UnsafeRawBufferPointer(rebasing: scratch[sent..<length])),
        count > 0, count <= length - sent
      else {
        drop()
        return reused ? .stale : .failed(.connectionLost)
      }
      sent += count
    }

    // The head: everything up to the empty line.
    var filled = 0
    var headEnd: Int? = nil
    while headEnd == nil {
      guard filled < scratch.count else { return fail(.malformedResponse) }
      guard
        let count = connection.receive(
          into: UnsafeMutableRawBufferPointer(rebasing: scratch[filled...])),
        count > 0, count <= scratch.count - filled
      else {
        drop()
        return reused && filled == 0 ? .stale : .failed(.connectionLost)
      }
      var at = filled >= 3 ? filled - 3 : 0
      filled += count
      while at + 4 <= filled {
        if scratch[at] == 0x0d, scratch[at + 1] == 0x0a, scratch[at + 2] == 0x0d,
          scratch[at + 3] == 0x0a
        {
          headEnd = at + 4
          break
        }
        at += 1
      }
    }
    guard let bodyStart = headEnd,
      let head = HttpResponseHead(UnsafeRawBufferPointer(rebasing: scratch[0..<bodyStart]))
    else { return fail(.malformedResponse) }
    let surplus = filled - bodyStart

    switch head.status {
    case 206:
      guard let size = head.contentLength, !head.coded else { return fail(.malformedResponse) }
      guard let range = head.range, range.first == offset, size >= 1,
        size <= UInt64(buffer.count), range.last - range.first == size - 1
      else { return fail(.rangeIgnored) }
      return body(Int(size), surplus: surplus, from: bodyStart, into: buffer, close: head.close)
    case 200:
      // A server without range support sends the whole object. That is
      // the range asked for only when the object fits the read; past its
      // end there is nothing more. Anything else would cost the whole
      // object for each read.
      guard let size = head.contentLength, !head.coded else { return fail(.malformedResponse) }
      if offset == 0, size == 0 { return finish(head, surplus: surplus) }
      if offset == 0, size <= UInt64(buffer.count) {
        return body(Int(size), surplus: surplus, from: bodyStart, into: buffer, close: head.close)
      }
      drop()
      return offset > 0 && size <= offset ? .ended : .failed(.rangeIgnored)
    case 416, 404, 410:
      // No such range, or no such object: the artifact ends here.
      return finish(head, surplus: surplus)
    default:
      return fail(.status(head.status))
    }
  }

  /// A response whose body is not wanted: read past it when it is small,
  /// so the connection can carry the next request, and drop the connection
  /// otherwise.
  private mutating func finish(_ head: HttpResponseHead, surplus: Int) -> Outcome {
    guard !head.close, !head.coded, let size = head.contentLength,
      size <= UInt64(scratch.count), surplus <= Int(size)
    else {
      drop()
      return .ended
    }
    var left = Int(size) - surplus
    while left > 0 {
      guard
        let count = connection.receive(
          into: UnsafeMutableRawBufferPointer(rebasing: scratch[0..<left])),
        count > 0, count <= left
      else {
        drop()
        return .ended
      }
      left -= count
    }
    return .ended
  }

  /// Take the `size` bytes of a body: the ones that arrived with the head,
  /// then the rest straight into the caller's memory.
  private mutating func body(
    _ size: Int, surplus: Int, from bodyStart: Int, into buffer: UnsafeMutableRawBufferPointer,
    close: Bool
  ) -> Outcome {
    guard surplus <= size else { return fail(.malformedResponse) }
    if surplus > 0 {
      buffer.copyMemory(
        from: UnsafeRawBufferPointer(rebasing: scratch[bodyStart..<(bodyStart + surplus)]))
    }
    var got = surplus
    while got < size {
      guard
        let count = connection.receive(
          into: UnsafeMutableRawBufferPointer(rebasing: buffer[got..<size])),
        count > 0, count <= size - got
      else {
        // What arrived is the start of the range: the download keeps it
        // and asks for the rest.
        drop()
        return got > 0 ? .delivered(got) : .failed(.connectionLost)
      }
      got += count
    }
    if close { drop() }
    return .delivered(size)
  }
}

/// What a response head says about its body.
struct HttpResponseHead {
  var status: UInt16 = 0
  var contentLength: UInt64? = nil
  var range: (first: UInt64, last: UInt64)? = nil
  private var rangeFieldSeen = false
  /// The server closes the connection after this response.
  var close = false
  /// The body is in a transfer or content coding, so its bytes are not the
  /// object's.
  var coded = false

  /// Nil when `head`, which ends with the empty line, is not a response
  /// head or states its length inconsistently.
  init?(_ head: UnsafeRawBufferPointer) {
    // "HTTP/1.x NNN"
    guard head.count >= 14, Self.matches(head, 0, "http/1."), head[8] == 0x20,
      let minor = Self.digit(head[7]), let hundreds = Self.digit(head[9]),
      let tens = Self.digit(head[10]), let ones = Self.digit(head[11]),
      head[12] == 0x20 || head[12] == 0x0d
    else { return nil }
    status = UInt16(hundreds) * 100 + UInt16(tens) * 10 + UInt16(ones)
    close = minor == 0
    var line = 0
    while line < head.count, head[line] != 0x0a { line += 1 }
    line += 1
    while line < head.count {
      var end = line
      while end < head.count, head[end] != 0x0a { end += 1 }
      // Without its line ending.
      let stop = end > line && head[end - 1] == 0x0d ? end - 1 : end
      if stop > line {
        var colon = line
        while colon < stop, head[colon] != 0x3a { colon += 1 }
        guard colon < stop else { return nil }
        var from = colon + 1
        while from < stop, head[from] == 0x20 || head[from] == 0x09 { from += 1 }
        var to = stop
        while to > from, head[to - 1] == 0x20 || head[to - 1] == 0x09 { to -= 1 }
        let name = colon - line
        if name == 14, Self.matches(head, line, "content-length") {
          guard let value = Self.number(head, from, to), value.end == to,
            contentLength == nil || contentLength == value.value
          else { return nil }
          contentLength = value.value
        } else if name == 13, Self.matches(head, line, "content-range") {
          // "bytes first-last/size", or "bytes */size" when the object
          // has no such range.
          guard !rangeFieldSeen, to - from > 6, Self.matches(head, from, "bytes ") else { return nil }
          rangeFieldSeen = true
          if head[from + 6] == 0x2a {
            // "bytes */size": the form a 416 answer takes. The size is still
            // a decimal number that ends with the field.
            guard from + 8 < to, head[from + 7] == 0x2f,
              let size = Self.number(head, from + 8, to), size.end == to
            else { return nil }
            line = end + 1
            continue
          }
          guard
            let first = Self.number(head, from + 6, to), first.end < to,
            head[first.end] == 0x2d, let last = Self.number(head, first.end + 1, to),
            last.end < to, head[last.end] == 0x2f, last.value >= first.value, range == nil
          else { return nil }
          // The complete length is either unknown ("*") or a decimal number
          // the range's last byte is inside. Either way it ends the field;
          // trailing bytes make the head malformed rather than a range answer.
          let totalStart = last.end + 1
          guard totalStart < to else { return nil }
          if head[totalStart] == 0x2a {
            guard totalStart + 1 == to else { return nil }
          } else {
            guard let total = Self.number(head, totalStart, to), total.end == to,
              last.value < total.value
            else { return nil }
          }
          range = (first.value, last.value)
        } else if name == 10, Self.matches(head, line, "connection") {
          if to - from == 5, Self.matches(head, from, "close") { close = true }
        } else if name == 17, Self.matches(head, line, "transfer-encoding") {
          coded = true
        } else if name == 16, Self.matches(head, line, "content-encoding") {
          if !(to - from == 8 && Self.matches(head, from, "identity")) { coded = true }
        }
      }
      line = end + 1
    }
  }

  static func digit(_ byte: UInt8) -> UInt8? {
    byte >= 0x30 && byte <= 0x39 ? byte - 0x30 : nil
  }

  /// Whether `head` holds the lower-case `text` at `at`, in either case.
  static func matches(_ head: UnsafeRawBufferPointer, _ at: Int, _ text: StaticString) -> Bool {
    text.withUTF8Buffer { want in
      guard at + want.count <= head.count else { return false }
      for i in 0..<want.count {
        let byte = head[at + i]
        let lower = byte >= 0x41 && byte <= 0x5a ? byte + 0x20 : byte
        if lower != want[i] { return false }
      }
      return true
    }
  }

  /// The decimal number at `from`, at least one digit, and where it ends;
  /// nil when there is none or it does not fit 64 bits.
  static func number(_ head: UnsafeRawBufferPointer, _ from: Int, _ to: Int) -> (
    value: UInt64, end: Int
  )? {
    var value: UInt64 = 0
    var at = from
    while at < to, let next = digit(head[at]) {
      let (scaled, over) = value.multipliedReportingOverflow(by: 10)
      let (sum, carry) = scaled.addingReportingOverflow(UInt64(next))
      guard !over, !carry else { return nil }
      value = sum
      at += 1
    }
    return at > from ? (value, at) : nil
  }
}
