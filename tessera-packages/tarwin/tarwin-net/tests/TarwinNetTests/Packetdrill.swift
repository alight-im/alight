import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Packetdrill script model for the TCP conformance harness. This is the
/// packet/syscall notation, not a new wire format: timestamps and directions
/// come from Google's packetdrill language. The initial parser covers the
/// deterministic core used by the local conformance corpus; unsupported
/// syntax is rejected rather than interpreted loosely.
enum DrillAction {
  case packet(DrillPacket)
  case syscall(String)
}

struct DrillTcpOptions {
  /// Exact inbound wire bytes in packetdrill order. Header alignment is
  /// validated when the packet is injected.
  let bytes: [UInt8]
  /// Semantic assertions used for outbound packets. nil means the script did
  /// not name the semantic; nop/eol carry no semantic assertion here.
  let mss: UInt16?
  let sackPermitted: Bool?
  let windowScale: UInt8?
  /// RFC 7323 timestamp value and echo assertions/wire fields.
  let timestampValue: UInt32?
  let timestampEcho: UInt32?
  /// RFC 2018 selective acknowledgments in script-relative sequence space.
  /// `sackWireOffset` is the first left-edge field inside `bytes`; injection
  /// rewrites the encoded blocks into the fixture's absolute sequence space.
  let sacks: [SackBlock]
  let sackWireOffset: Int?
  /// RFC 7413 Fast Open assertions. The cookie is nil both when the script
  /// named none and when it named a wire length the RFC does not accept;
  /// outbound assertions use only the valid semantic form.
  let fastOpenCookieRequest: Bool?
  let fastOpenCookie: [UInt8]?
  /// `<...>` is packetdrill's wildcard annotation, not an omission.
  let wildcard: Bool
}

struct DrillPacket {
  enum Direction { case inbound, outbound }
  let direction: Direction
  /// Optional wire annotations in packetdrill's leading bracket form.
  /// nil means the script did not constrain the field; inbound injection
  /// uses the ordinary zero defaults.
  let ipEcn: UInt8?
  let ae: Bool?
  let flags: UInt8
  let sequence: UInt32
  let end: UInt32
  let payloadLength: Int
  let ack: UInt32?
  let window: UInt16?
  let options: DrillTcpOptions?
}

struct DrillEvent {
  let time: Double
  let action: DrillAction
}

struct DrillScript {
  let events: [DrillEvent]
}

enum DrillParse {
  private static func flags(_ text: String) -> UInt8? {
    var out: UInt8 = 0
    for c in text {
      switch c {
      case "F": out |= 1
      case "S": out |= 2
      case "R": out |= 4
      case "P": out |= 8
      case ".": out |= 16
      case "E": out |= 0x40
      case "W": out |= 0x80
      case "-": break
      default: return nil
      }
    }
    return out
  }

  private static func sequence(_ text: String) -> (start: UInt32, end: UInt32, length: Int)? {
    guard let colon = text.firstIndex(of: ":"), let open = text.firstIndex(of: "("),
      let close = text.firstIndex(of: ")"), colon < open, open < close,
      let start = UInt32(text[..<colon]), let end = UInt32(text[text.index(after: colon)..<open]),
      let length = Int(text[text.index(after: open)..<close])
    else { return nil }
    return (start, end, length)
  }

  private static func joinedTokens(_ input: [String]) -> [String]? {
    var out: [String] = []
    var i = 0
    while i < input.count {
      if input[i] != "<", input[i].hasPrefix("<"), !input[i].hasSuffix(">") {
        var token = input[i]
        i += 1
        while i < input.count {
          token += " " + input[i]
          let closed = input[i].hasSuffix(">")
          i += 1
          if closed { break }
        }
        guard token.hasSuffix(">") else { return nil }
        out.append(token)
      } else {
        out.append(input[i])
        i += 1
      }
    }
    return out
  }

  private static func hexBytes(_ text: String) -> [UInt8]? {
    guard !text.isEmpty, text.count % 2 == 0 else { return nil }
    var out: [UInt8] = []
    var index = text.startIndex
    while index < text.endIndex {
      let next = text.index(index, offsetBy: 2)
      guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
      out.append(byte)
      index = next
    }
    return out
  }

  private static func options(_ token: String) -> DrillTcpOptions? {
    guard token.hasPrefix("<"), token.hasSuffix(">") else { return nil }
    let inner = token.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
    if inner == "..." {
      return DrillTcpOptions(
        bytes: [], mss: nil, sackPermitted: nil, windowScale: nil,
        timestampValue: nil, timestampEcho: nil, sacks: [], sackWireOffset: nil,
        fastOpenCookieRequest: nil, fastOpenCookie: nil, wildcard: true)
    }
    var bytes: [UInt8] = []
    var mss: UInt16?, sack = false, scale: UInt8?
    var timestampValue: UInt32?, timestampEcho: UInt32?
    var sacks: [SackBlock] = []
    var sackWireOffset: Int?
    var fastOpenCookieRequest: Bool?
    var fastOpenCookie: [UInt8]?
    for rawPart in inner.split(separator: ",") {
      let part = rawPart.trimmingCharacters(in: .whitespaces)
      if part == "nop" {
        bytes.append(1)
      } else if part == "eol" {
        bytes.append(0)
      } else if part == "sackOK" {
        bytes += [4, 2]
        sack = true
      } else if part.hasPrefix("mss "), let value = UInt16(part.dropFirst(4)) {
        bytes += [2, 4, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
        mss = value
      } else if part.hasPrefix("wscale "), let value = UInt8(part.dropFirst(7)), value <= 14 {
        bytes += [3, 3, value]
        scale = value
      } else if part.hasPrefix("sack ") {
        let words = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard words.count >= 2, words.count <= 5, sacks.isEmpty else { return nil }
        var parsed: [SackBlock] = []
        for word in words.dropFirst() {
          let edges = word.split(separator: ":")
          guard edges.count == 2, let left = UInt32(edges[0]), let right = UInt32(edges[1]),
            let block = SackBlock(left: left, right: right)
          else { return nil }
          parsed.append(block)
        }
        sackWireOffset = bytes.count + 2
        bytes += [5, UInt8(2 + parsed.count * 8)]
        for block in parsed {
          for word in [block.left, block.right] {
            bytes += [
              UInt8(truncatingIfNeeded: word >> 24), UInt8(truncatingIfNeeded: word >> 16),
              UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word),
            ]
          }
        }
        sacks = parsed
      } else if part == "FO" {
        bytes += [34, 2]
        fastOpenCookieRequest = true
      } else if part.hasPrefix("FO "), let cookie = hexBytes(String(part.dropFirst(3))),
        cookie.count <= 18
      {
        bytes += [34, UInt8(2 + cookie.count)] + cookie
        fastOpenCookieRequest = false
        if cookie.count >= 4, cookie.count <= 16, cookie.count % 2 == 0 {
          fastOpenCookie = cookie
        }
      } else if part.hasPrefix("TS val ") || part.hasPrefix("ts val ") {
        let words = part.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard words.count == 5, words[1] == "val", words[3] == "ecr",
          let value = UInt32(words[2]), let echo = UInt32(words[4])
        else { return nil }
        bytes += [8, 10]
        for word in [value, echo] {
          bytes += [
            UInt8(truncatingIfNeeded: word >> 24), UInt8(truncatingIfNeeded: word >> 16),
            UInt8(truncatingIfNeeded: word >> 8), UInt8(truncatingIfNeeded: word),
          ]
        }
        timestampValue = value
        timestampEcho = echo
      } else {
        return nil
      }
    }
    guard bytes.count <= 40, (bytes.count + 20) % 4 == 0 else { return nil }
    return DrillTcpOptions(
      bytes: bytes, mss: mss, sackPermitted: sack,
      windowScale: scale, timestampValue: timestampValue, timestampEcho: timestampEcho,
      sacks: sacks, sackWireOffset: sackWireOffset,
      fastOpenCookieRequest: fastOpenCookieRequest, fastOpenCookie: fastOpenCookie, wildcard: false)
  }

  private static func time(_ text: String, previous: Double) -> Double? {
    if text == "*" { return previous }
    if text.hasPrefix("+"), let value = Double(text.dropFirst()) { return previous + value }
    return Double(text)
  }

  static func script(_ text: String) -> DrillScript? {
    var events: [DrillEvent] = []
    var now: Double = 0
    for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
      var line = String(rawLine).trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") { continue }
      if let comment = line.range(of: " #") { line = String(line[..<comment.lowerBound]) }
      if let comment = line.range(of: " //") { line = String(line[..<comment.lowerBound]) }
      let simple = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
      guard let parts = joinedTokens(simple), parts.count >= 2,
        let eventTime = time(parts[0], previous: now)
      else { return nil }
      now = eventTime
      let actionText = parts.dropFirst().joined(separator: " ")
      if actionText.hasPrefix("<") || actionText.hasPrefix(">") {
        var flagIndex = 2
        var ipEcn: UInt8?
        var ae: Bool?
        if parts.count > 2, parts[2].hasPrefix("[") {
          guard parts[2].hasSuffix("]") else { return nil }
          for item in parts[2].dropFirst().dropLast().split(separator: ",") {
            switch item {
            case "not-ect": ipEcn = 0
            case "ect1": ipEcn = 1
            case "ect0": ipEcn = 2
            case "ce": ipEcn = 3
            case "ae": ae = true
            default: return nil
            }
          }
          flagIndex = 3
        }
        guard parts.count >= flagIndex + 2 else { return nil }
        let direction: DrillPacket.Direction = parts[1] == "<" ? .inbound : .outbound
        guard let flags = flags(parts[flagIndex]), let seq = sequence(parts[flagIndex + 1])
        else { return nil }
        var ack: UInt32?, window: UInt16?, packetOptions: DrillTcpOptions?
        var i = flagIndex + 2
        while i < parts.count {
          if parts[i] == "ack", i + 1 < parts.count, let value = UInt32(parts[i + 1]) {
            ack = value
            i += 2
          } else if parts[i] == "win", i + 1 < parts.count, let value = UInt16(parts[i + 1]) {
            window = value
            i += 2
          } else if parts[i].hasPrefix("<"), packetOptions == nil,
            let parsed = options(parts[i])
          {
            packetOptions = parsed
            i += 1
          } else {
            return nil
          }
        }
        events.append(DrillEvent(time: eventTime, action: .packet(DrillPacket(
          direction: direction, ipEcn: ipEcn, ae: ae, flags: flags, sequence: seq.start,
          end: seq.end, payloadLength: seq.length, ack: ack, window: window,
          options: packetOptions))))
      } else {
        let known = [
          "socket(", "connect(", "write(", "read(", "close(", "bind(", "listen(",
          "accept(",
        ]
        let reuseAddress = actionText.hasPrefix("setsockopt(3, SOL_SOCKET, SO_REUSEADDR, [1], 4) = 0")
        guard known.contains(where: { actionText.hasPrefix($0) }) || reuseAddress else { return nil }
        events.append(DrillEvent(time: eventTime, action: .syscall(actionText)))
      }
    }
    return events.isEmpty ? nil : DrillScript(events: events)
  }
}

/// Deterministic active-open packetdrill core over TcpConnection. Abstract
/// peer sequence zero maps to the fixture's peer ISS 70; abstract local zero
/// maps to ISS 1000. Every outbound packet is matched in emission order —
/// silent extra or missing packets are conformance failures, not noise.
final class DrillHarness {
  static let fastOpenKey = (1...32).map(UInt8.init)
  static func fastOpenAuthority() -> TcpFastOpenCookieAuthority {
    TcpFastOpenCookieAuthority(lifetime: 60_000_000_000) { (fastOpenKey, nil) }!
  }

  private var connection: TcpConnection?
  private var listener: TcpListener?
  private var emitted: [TcpSegment] = []
  private var outboundIndex = 0
  private let localBase: UInt32 = 1000
  private let peerBase: UInt32 = 70
  private let timestampOffset: UInt32?
  private let control: TcpControlLaw
  private let receiveBytes: Int
  private let noDelay: Bool
  private let delayedAcknowledgementDelay: UInt64
  private(set) var failure: String?

  init(
    timestampOffset: UInt32? = nil, control: TcpControlLaw = .cubic,
    receiveBytes: Int = 4096, noDelay: Bool = false,
    delayedAcknowledgementDelay: UInt64 = 0
  ) {
    self.timestampOffset = timestampOffset
    self.control = control
    self.receiveBytes = receiveBytes
    self.noDelay = noDelay
    self.delayedAcknowledgementDelay = delayedAcknowledgementDelay
  }

  private func emit(_ bytes: [UInt8]) -> Bool {
    guard let segment = tcpSegment(bytes) else {
      failure = failure ?? "implementation emitted an undecodable TCP packet"
      return false
    }
    emitted.append(segment)
    return true
  }

  private func emitFrame(_ path: TcpPath, _ bytes: [UInt8]) -> Bool {
    emit(bytes)
  }

  private func integerArgument(_ text: String, ordinal: Int) -> Int? {
    let pieces = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard pieces.count > ordinal else { return nil }
    return Int(pieces[ordinal].prefix(while: { $0.isNumber }))
  }

  private func expectedResult(_ text: String) -> Int? {
    guard let equals = text.lastIndex(of: "=") else { return nil }
    return Int(text[text.index(after: equals)...].trimmingCharacters(in: .whitespaces).prefix(while: {
      $0.isNumber
    }))
  }

  private func syscall(_ text: String, at now: UInt64) {
    if text.hasPrefix("listen(") {
      listener = TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: 0x8144, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: receiveBytes, control: control, fastOpen: Self.fastOpenAuthority())
      if listener == nil { failure = failure ?? "listen fixture was rejected" }
      return
    }
    if text.hasPrefix("connect(") {
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
        remotePort: 80, mtu: 1500)!
      connection = TcpConnection(
        path: path, initialSequence: localBase, receiveBytes: receiveBytes, retries: 3,
        timestampOffset: timestampOffset, control: control)
      connection?.corkSmallWrites = !noDelay
      connection?.delayedAcknowledgementDelay = delayedAcknowledgementDelay
      guard connection?.connect(at: now, emit: emit) == true else {
        failure = failure ?? "connect did not emit"
        return
      }
      return
    }
    if text.hasPrefix("write("), let length = integerArgument(text, ordinal: 2) {
      // Socket writes own their bytes in TCP even when Nagle, congestion or
      // the peer window prevents immediate emission. Use the endpoint-facing
      // buffered write rather than the exact one-shot mapping-preserving form.
      let accepted = connection?.writeBuffered(
        [UInt8](repeating: 0, count: length)[...], at: now, emit: emit) ?? 0
      let expected = expectedResult(text) ?? length
      if accepted != expected { failure = failure ?? "write accepted \(accepted), expected \(expected)" }
      return
    }
    if text.hasPrefix("close(") {
      guard connection?.finish(at: now, emit: emit) != nil else {
        failure = failure ?? "close before connect"
        return
      }
      return
    }
    if text.hasPrefix("read("), let length = integerArgument(text, ordinal: 2) {
      var copied = 0
      _ = connection?.read(upTo: length) { slice in
        copied += slice.count
        return true
      }
      let expected = expectedResult(text) ?? length
      if copied != expected { failure = failure ?? "read returned \(copied), expected \(expected)" }
      return
    }
    // socket/bind/accept and the exact reuse-address setup are endpoint-shape events;
    // the connection-level core treats them as ordering markers.
  }

  private func input(_ packet: DrillPacket, at now: UInt64) {
    let ack = packet.ack.map { localBase + $0 } ?? 0
    var optionBytes = packet.options?.bytes ?? []
    if let options = packet.options, let firstEdge = options.sackWireOffset {
      for (index, block) in options.sacks.enumerated() {
        let edges = [(firstEdge + index * 8, block.left), (firstEdge + index * 8 + 4, block.right)]
        for (edge, value) in edges {
          let absolute = localBase &+ value
          optionBytes[edge] = UInt8(truncatingIfNeeded: absolute >> 24)
          optionBytes[edge + 1] = UInt8(truncatingIfNeeded: absolute >> 16)
          optionBytes[edge + 2] = UInt8(truncatingIfNeeded: absolute >> 8)
          optionBytes[edge + 3] = UInt8(truncatingIfNeeded: absolute)
        }
      }
    }
    let bytes = wire(
      peerBase + packet.sequence, [UInt8](repeating: 0, count: packet.payloadLength),
      flags: packet.flags, options: optionBytes, ack: ack,
      window: packet.window ?? 4096, ae: packet.ae ?? false, ecn: packet.ipEcn ?? 0)
    guard let segment = tcpSegment(bytes) else {
      failure = failure ?? "harness generated an invalid inbound packet"
      return
    }
    if connection != nil {
      _ = connection?.input(segment, at: now) { _ in true }
      _ = connection?.pump(at: now, emit: emit)
      return
    }
    guard listener != nil else {
      failure = failure ?? "passive input before listen"
      return
    }
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144,
      remotePort: 80, mtu: 1500)!
    let result = listener!.input(
      segment, path: path, interface: 1, epoch: 1, at: now, permit: { _ in true },
      initial: { (self.localBase, self.timestampOffset) }, canPromote: { true }, emit: emitFrame)
    switch result {
    case .established(var established):
      established.corkSmallWrites = !noDelay
      established.delayedAcknowledgementDelay = delayedAcknowledgementDelay
      _ = established.pump(at: now, emit: emit)
      connection = consume established
    case .ignored:
      break
    case .pending:
      break
    case .full:
      break
    }
  }

  private func expect(_ packet: DrillPacket, at now: UInt64) {
    if connection == nil, listener == nil {
      failure = failure ?? "outbound expectation before connect or listen"
      return
    }
    if connection != nil {
      _ = connection?.pump(at: now, emit: emit)
    } else {
      listener?.pump(at: now, emit: emitFrame)
    }
    guard outboundIndex < emitted.count else {
      failure = failure ?? "missing outbound packet at expectation \(outboundIndex)"
      return
    }
    let actual = emitted[outboundIndex]
    outboundIndex += 1
    guard actual.flags == packet.flags else {
      failure = failure ?? "outbound flags \(actual.flags), expected \(packet.flags)"
      return
    }
    guard actual.sequence &- localBase == packet.sequence else {
      failure = failure ?? "outbound seq \(actual.sequence &- localBase), expected \(packet.sequence)"
      return
    }
    if let expectedEcn = packet.ipEcn, actual.ecn.rawValue != expectedEcn {
      failure = failure ?? "outbound IP ECN \(actual.ecn.rawValue), expected \(expectedEcn)"
      return
    }
    if let expectedAe = packet.ae, actual.ae != expectedAe {
      failure = failure ?? "outbound AE \(actual.ae), expected \(expectedAe)"
      return
    }
    guard actual.payload.count == packet.payloadLength else {
      failure = failure ?? "outbound payload \(actual.payload.count), expected \(packet.payloadLength)"
      return
    }
    if let ack = packet.ack, actual.ack &- peerBase != ack {
      failure = failure ?? "outbound ack \(actual.ack &- peerBase), expected \(ack)"
      return
    }
    if let expected = packet.options, !expected.wildcard {
      if let mss = expected.mss, actual.options.mss != mss {
        failure = failure ?? "outbound mss \(actual.options.mss ?? 0), expected \(mss)"
        return
      }
      if let sackPermitted = expected.sackPermitted,
        actual.options.sackPermitted != sackPermitted
      {
        failure = failure ?? "outbound sackOK \(actual.options.sackPermitted), expected \(sackPermitted)"
        return
      }
      if let scale = expected.windowScale, actual.options.scale != scale {
        failure = failure ?? "outbound wscale \(actual.options.scale ?? 255), expected \(scale)"
        return
      }
      if let value = expected.timestampValue, actual.options.timestamp != value {
        failure = failure ?? "outbound timestamp \(actual.options.timestamp ?? 0), expected \(value)"
        return
      }
      if let echo = expected.timestampEcho, actual.options.timestampEcho != echo {
        failure = failure ?? "outbound timestamp echo \(actual.options.timestampEcho ?? 0), expected \(echo)"
        return
      }
      if let request = expected.fastOpenCookieRequest,
        actual.options.fastOpenCookieRequest != request
      {
        failure = failure ?? "outbound Fast Open request \(actual.options.fastOpenCookieRequest), expected \(request)"
        return
      }
      if let cookie = expected.fastOpenCookie, actual.options.fastOpenCookie != cookie {
        failure = failure ?? "outbound Fast Open cookie did not match the script"
        return
      }
      if !expected.sacks.isEmpty {
        guard actual.options.sacks.count == expected.sacks.count else {
          failure = failure ?? "outbound sack blocks \(actual.options.sacks.count), expected \(expected.sacks.count)"
          return
        }
        for (actualBlock, expectedBlock) in zip(actual.options.sacks, expected.sacks) {
          guard actualBlock.left &- peerBase == expectedBlock.left,
            actualBlock.right &- peerBase == expectedBlock.right
          else {
            failure = failure ?? "outbound sack \(actualBlock.left &- peerBase):\(actualBlock.right &- peerBase), "
              + "expected \(expectedBlock.left):\(expectedBlock.right)"
            return
          }
        }
      }
    }
    if let window = packet.window, actual.window != window {
      failure = failure ?? "outbound window \(actual.window), expected \(window)"
    }
  }

  func run(_ script: DrillScript) -> String? {
    for event in script.events {
      let now = UInt64((event.time * 1_000_000_000).rounded())
      switch event.action {
      case .syscall(let text): syscall(text, at: now)
      case .packet(let packet):
        packet.direction == .inbound ? input(packet, at: now) : expect(packet, at: now)
      }
      if failure != nil { return failure }
    }
    if outboundIndex != emitted.count {
      return "implementation emitted \(emitted.count - outboundIndex) unexpected packets"
    }
    return failure
  }
}

final class PacketdrillTests: XCTestCase {
  func testPacketdrillCoreActiveOpenDataAndClose() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096 <...>
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill core script did not parse")
    }
    let failure = DrillHarness().run(script)
    XCTAssertNil(failure)
  }

  func testPacketdrillFastOpenCookieRequestAndAnswer() {
    let issued = DrillHarness.fastOpenAuthority().issue(client: [192, 0, 2, 1], at: 3_000_000)!
    let hex = issued.map { String(format: "%02x", $0) }.joined()
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 bind(3, 16) = 0
      +0.001 listen(3, 4) = 0
      +0.001 < S 0:0(0) win 60000 <FO,nop,nop>
      +0.001 > S. 0:0(0) ack 1 win 4096 <mss 1460,FO \(hex),nop,nop>
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill Fast Open script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillParserCarriesFastOpenWireLengths() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 listen(3, 4) = 0
      +0.001 < S 0:0(0) win 60000 <FO 112233,nop,nop,nop>
      """
    guard let script = DrillParse.script(scriptText),
      case .packet(let packet) = script.events[2].action,
      let options = packet.options
    else { return XCTFail("packetdrill invalid-length Fast Open wire form did not parse") }
    XCTAssertEqual(Array(options.bytes.prefix(5)), [34, 5, 0x11, 0x22, 0x33])
    XCTAssertNil(options.fastOpenCookie)
  }

  func testPacketdrillCorePassiveOpenAcceptAndWrite() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 bind(3, 16) = 0
      +0.001 listen(3, 4) = 0
      +0.001 < S 0:0(0) win 60000
      +0.001 > S. 0:0(0) ack 1 win 4096
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 accept(3, 16) = 4
      +0.001 write(4, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill passive-open script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreOutOfOrderAckAndClose() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      +0.001 < . 5:8(3) ack 101 win 60000
      +0.001 > . 101:101(0) ack 1
      +0.001 < . 1:5(4) ack 101 win 60000
      +0.001 > . 101:101(0) ack 8
      +0.001 close(3) = 0
      +0.001 > F. 101:101(0) ack 8
      +0.001 < . 8:8(0) ack 102 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill out-of-order script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillUpstreamShapedPassiveMssAndClose() {
    let scriptText = """
      // Shape follows packetdrill's passive close corpus, with fixture-owned
      // addresses and without Linux-only ioctl assertions.
      0 socket(..., SOCK_STREAM, IPPROTO_TCP) = 3
      +0 setsockopt(3, SOL_SOCKET, SO_REUSEADDR, [1], 4) = 0
      +0 bind(3, ..., ...) = 0
      +0 listen(3, 1) = 0
      +0.1 < S 0:0(0) win 32792 <mss 1000,sackOK,nop,nop>
      +0 > S. 0:0(0) ack 1 win 4096 <mss 1460,nop,nop,sackOK>
      +0.1 < . 1:1(0) ack 1 win 60000
      +0 accept(3, ..., ...) = 4
      +0 write(4, ..., 1000) = 1000
      +0 > P. 1:1001(1000) ack 1
      +0 < . 1:1(0) ack 1001 win 60000
      +0 close(4) = 0
      +0 > F. 1001:1001(0) ack 1
      +0 < . 1:1(0) ack 1002 win 60000
      +0 < F. 1:1(0) ack 1002 win 60000
      +0 > . 1002:1002(0) ack 2
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("upstream-shaped passive close script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreDropsEstablishedSegmentWithoutAckFlag() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < - 1:1001(1000) win 60000
      +0.001 read(3, x, 1) = 0
      +0.001 < . 1:1001(1000) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1001
      +0.001 read(3, x, 1000) = 1000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill no-ACK validation script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreFastRetransmitAfterThreeDuplicateAcks() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000 <mss 1460,nop,nop,sackOK>
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 1460) = 1460
      +0.001 > P. 1:1461(1460) ack 1
      +0.001 write(3, x, 1460) = 1460
      +0.001 > P. 1461:2921(1460) ack 1
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 > P. 1:1461(1460) ack 1
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill fast-retransmit script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreRetransmissionAfterAckLoss() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 100) = 100
      +0.001 > P. 1:101(100) ack 1 win 4096
      +1.0 > P. 1:101(100) ack 1 win 4096
      +0.001 < . 1:1(0) ack 101 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill retransmission script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreOutOfOrderEmitsSackBlock() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096 <...>
      +0.001 < S. 0:0(0) ack 1 win 60000 <sackOK,nop,nop>
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < . 5:8(3) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096 <sack 5:8,nop,nop>
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill SACK script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillCoreTimestampNegotiationAndEcho() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096 <...>
      +0.001 < S. 0:0(0) ack 1 win 60000 <TS val 5000 ecr 1001,nop,nop>
      +0.001 > . 1:1(0) ack 1 win 4096 <TS val 1003 ecr 5000,nop,nop>
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill timestamp script did not parse")
    }
    XCTAssertNil(DrillHarness(timestampOffset: 1000).run(script))
  }


  func testPacketdrillCoreZeroWindowProbeRetransmitsAndResumes() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 0
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 2) = 2
      +1.0 > P. 1:2(1) ack 1
      +2.0 > P. 1:2(1) ack 1
      +0.001 < . 1:1(0) ack 2 win 10
      +0.001 > P. 2:3(1) ack 1
      +0.001 write(3, x, 1) = 1
      +0.001 > P. 3:4(1) ack 1
      +0.001 < . 1:1(0) ack 4 win 10
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill zero-window script did not parse")
    }
    // Nagle is orthogonal to zero-window probing; disable it so the final
    // one-byte write tests window reopening rather than small-write corking.
    XCTAssertNil(DrillHarness(noDelay: true).run(script))
  }


  func testPacketdrillNagleHoldsSmallWriteBehindUnacknowledgedPayload() {
    let scriptText = """
      // RFC 9293 small-segment avoidance: a socket write is accepted into
      // kernel memory even while it cannot be emitted, then the ACK that
      // drains the earlier small flight releases it.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 10) = 10
      +0.001 > P. 1:11(10) ack 1
      +0.001 write(3, x, 5) = 5
      +0.001 < . 1:1(0) ack 11 win 60000
      +0.001 > P. 11:16(5) ack 1
      +0.001 < . 1:1(0) ack 16 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill Nagle script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillNoDelayEmitsSmallWriteBehindUnacknowledgedPayload() {
    let scriptText = """
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 10) = 10
      +0.001 > P. 1:11(10) ack 1
      +0.001 write(3, x, 5) = 5
      +0.001 > P. 11:16(5) ack 1
      +0.001 < . 1:1(0) ack 16 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill TCP_NODELAY script did not parse")
    }
    XCTAssertNil(DrillHarness(noDelay: true).run(script))
  }

  func testPacketdrillDelayedAcknowledgesSecondContiguousSegment() {
    let scriptText = """
      // RFC 1122 delayed acknowledgments: one lone in-order segment may
      // wait, but the arrival of a second contiguous segment makes the
      // cumulative acknowledgment due without waiting for the timer. If the
      // first segment were acknowledged immediately, this expectation would
      // consume an ACK of 101 rather than 201.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < . 1:101(100) ack 1 win 60000
      +0.005 < . 101:201(100) ack 1 win 60000
      +0.005 > . 1:1(0) ack 201 win 3896
      +0.001 read(3, x, 200) = 200
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill delayed-ACK script did not parse")
    }
    XCTAssertNil(DrillHarness(delayedAcknowledgementDelay: 20_000_000).run(script))
  }

  func testPacketdrillSimultaneousOpenCrossedSynBecomesSynAck() {
    let scriptText = """
      // RFC 9293 simultaneous open: the crossed SYN is answered as a
      // SYN/ACK without moving the local sequence number, and the final ACK
      // establishes both sides of the crossing.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S 0:0(0) win 60000
      +0.001 > S. 0:0(0) ack 1 win 4096
      +0.001 < . 1:1(0) ack 1 win 60000
      +0.001 write(3, x, 20) = 20
      +0.001 > P. 1:21(20) ack 1 win 4096
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill simultaneous-open script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillRstInsideWindowButOffEdgeOnlyChallenges() {
    let scriptText = """
      // RFC 5961: in synchronized state an in-window RST whose sequence is
      // not exactly RCV.NXT is a probe, answered by one challenge ACK rather
      // than teardown. The following in-order data proves the connection
      // survived.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < R 5:5(0) win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < . 1:11(10) ack 1 win 60000
      +0.001 > . 1:1(0) ack 11 win 4086
      +0.001 read(3, x, 10) = 10
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill RST challenge script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillSynInSynchronizedStateOnlyChallenges() {
    let scriptText = """
      // RFC 5961: a SYN arriving in synchronized state is never allowed to
      // reinitialize the connection. It is answered by the current
      // challenge ACK, after which ordinary data remains deliverable.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < S. 500:500(0) ack 1 win 60000
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 < . 1:11(10) ack 1 win 60000
      +0.001 > . 1:1(0) ack 11 win 4086
      +0.001 read(3, x, 10) = 10
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill SYN challenge script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillNegotiatedTimestampIsMandatory() {
    let scriptText = """
      // RFC 7323 §3.2: after successful TSopt negotiation a non-RST segment
      // without the option is silently discarded. If the first hundred
      // bytes were accepted by mistake, the second hundred would advance
      // the cumulative ACK to 201 instead of being out of order at 101.
      // TS.Recent still echoes 200: RFC 7323 does not move it forward on
      // a future out-of-order sequence edge.
      0 socket(2, 1, 6) = 3
      0.001 bind(3, 16) = 0
      0.002 listen(3, 4) = 0
      0.003 < S 0:0(0) win 20000 <mss 1000,sackOK,TS val 100 ecr 0>
      0.003 > S. 0:0(0) ack 1 <mss 1460,sackOK,TS val 3 ecr 100>
      0.004 < . 1:1(0) ack 1 win 20000 <nop,nop,TS val 200 ecr 3>
      0.004 accept(3, 16) = 4
      0.005 < . 1:101(100) ack 1 win 20000
      0.006 < . 101:201(100) ack 1 win 20000 <nop,nop,TS val 201 ecr 3>
      0.006 > . 1:1(0) ack 1 <sack 101:201,nop,nop,nop,nop,TS val 6 ecr 200>
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill mandatory-timestamp script did not parse")
    }
    XCTAssertNil(DrillHarness(timestampOffset: 0).run(script))
  }

  func testPacketdrillPawsRejectsOldTimestampWithoutLosingSequenceTruth() {
    let scriptText = """
      // RFC 7323 PAWS: the old TSval copy is answered with the unchanged
      // TS.Recent and dropped; the fresh retransmission then fills the same
      // sequence range exactly once.
      0 socket(2, 1, 6) = 3
      0.001 bind(3, 16) = 0
      0.002 listen(3, 4) = 0
      0.003 < S 0:0(0) win 20000 <mss 1000,sackOK,TS val 100 ecr 0>
      0.003 > S. 0:0(0) ack 1 <mss 1460,sackOK,TS val 3 ecr 100>
      0.004 < . 1:1(0) ack 1 win 20000 <nop,nop,TS val 200 ecr 3>
      0.004 accept(3, 16) = 4
      0.005 < . 1:101(100) ack 1 win 20000 <nop,nop,TS val 150 ecr 3>
      0.005 > . 1:1(0) ack 1 <nop,nop,TS val 5 ecr 200>
      0.006 < . 1:101(100) ack 1 win 20000 <nop,nop,TS val 201 ecr 3>
      0.006 > . 1:1(0) ack 101 <nop,nop,TS val 6 ecr 201>
      0.006 read(4, x, 100) = 100
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill PAWS script did not parse")
    }
    XCTAssertNil(DrillHarness(timestampOffset: 0).run(script))
  }

  func testPacketdrillWindowScalingNegotiationScalesPeerWindow() {
    let scriptText = """
      // RFC 7323: SYN windows are unscaled, while the peer's scaled SYN
      // shift applies to every later window it advertises. Here win 500 on
      // the final ACK is 2000 bytes with shift two, enough for two full
      // segments; without scaling only a small first flight could leave.
      0 socket(2, 1, 6) = 3
      +0.001 bind(3, 16) = 0
      +0.001 listen(3, 4) = 0
      +0.001 < S 0:0(0) win 32792 <mss 1000,wscale 2,nop>
      +0.001 > S. 0:0(0) ack 1 win 65535 <mss 1460,wscale 1,nop>
      +0.001 < . 1:1(0) ack 1 win 500
      +0.001 accept(3, 16) = 4
      +0.001 write(4, x, 2000) = 2000
      +0.001 > P. 1:1001(1000) ack 1
      +0.001 > P. 1001:2001(1000) ack 1
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill window-scaling script did not parse")
    }
    XCTAssertNil(DrillHarness(receiveBytes: 100_000).run(script))
  }

  func testPacketdrillSackFastRetransmitDoesNotRepairSackedFlight() {
    let scriptText = """
      // Shape follows packetdrill fast_retransmit/fr-4pkt-sack.pkt, reduced
      // to the deterministic two-flight loss this harness can schedule.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > S 0:0(0) win 4096
      +0.001 < S. 0:0(0) ack 1 win 60000 <mss 1460,nop,nop,sackOK>
      +0.001 > . 1:1(0) ack 1 win 4096
      +0.001 write(3, x, 1460) = 1460
      +0.001 > P. 1:1461(1460) ack 1
      +0.001 write(3, x, 1460) = 1460
      +0.001 > P. 1461:2921(1460) ack 1
      +0.001 < . 1:1(0) ack 1 win 60000 <sack 1461:2921,nop,nop>
      +0.001 < . 1:1(0) ack 1 win 60000 <sack 1461:2921,nop,nop>
      +0.001 < . 1:1(0) ack 1 win 60000 <sack 1461:2921,nop,nop>
      +0.001 > P. 1:1461(1460) ack 1
      +0.001 < . 1:1(0) ack 1461 win 60000 <sack 1461:2921,nop,nop>
      // The second flight is already SACKed: once the hole repair is
      // acknowledged, loss recovery must not repair the sacked flight merely
      // because its retransmission timer expires.
      +1.500 < . 1:1(0) ack 2921 win 60000
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill SACK fast-retransmit script did not parse")
    }
    XCTAssertNil(DrillHarness().run(script))
  }

  func testPacketdrillTimestampInvalidAckDoesNotAdvanceTsRecent() {
    let scriptText = """
      // Shape follows packetdrill ts_recent/invalid_ack.pkt. Tarwin's
      // RFC 9293 challenge ACK is explicit; its echo must still use the old
      // TS.Recent rather than the invalid segment's huge TSval.
      0 socket(2, 1, 6) = 3
      0.001 bind(3, 16) = 0
      0.002 listen(3, 4) = 0
      0.003 < S 0:0(0) win 20000 <mss 1000,sackOK,TS val 100 ecr 0>
      0.003 > S. 0:0(0) ack 1 <mss 1460,sackOK,TS val 3 ecr 100>
      0.004 < . 1:1(0) ack 1 win 20000 <nop,nop,TS val 200 ecr 3>
      0.004 accept(3, 16) = 4
      0.005 < . 1:1(0) ack 9999 win 20000 <nop,nop,TS val 200000 ecr 3>
      0.005 > . 1:1(0) ack 1 <nop,nop,TS val 5 ecr 200>
      0.006 < . 1:1001(1000) ack 1 win 20000 <nop,nop,TS val 201 ecr 3>
      0.006 > . 1:1(0) ack 1001 <nop,nop,TS val 6 ecr 201>
      0.006 read(4, x, 1000) = 1000
      1.006 close(4) = 0
      1.006 > F. 1:1(0) ack 1001 <nop,nop,TS val 1006 ecr 201>
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill invalid-ACK timestamp script did not parse")
    }
    XCTAssertNil(DrillHarness(timestampOffset: 0).run(script))
  }


  func testPacketdrillAccEcnNegotiatesAceAndMarksL4SData() {
    let scriptText = """
      // RFC 9768 AccECN does not exist in upstream packetdrill's flag
      // vocabulary; the leading [ae]/[ect1] annotations are the harness's
      // exact wire assertions for the AE bit and IP-ECN field.
      0 socket(2, 1, 6) = 3
      +0.001 connect(3, 16) = 0
      +0.001 > [ae,not-ect] SEW 0:0(0) win 4096
      +0.001 < [not-ect] SW. 0:0(0) ack 1 win 60000 <mss 1460,nop,nop,sackOK>
      +0.001 > [ect1] W. 1:1(0) ack 1
      +0.001 write(3, x, 100) = 100
      +0.001 > [ae,ect1] PE. 1:101(100) ack 1
      """
    guard let script = DrillParse.script(scriptText) else {
      return XCTFail("packetdrill AccECN script did not parse")
    }
    XCTAssertNil(DrillHarness(control: .prague).run(script))
  }

  func testPacketdrillParserRejectsMalformedSequence() {
    XCTAssertNil(DrillParse.script("+0 > S no-sequence win 4096"))
    XCTAssertNil(DrillParse.script("+0 > S 0:0(0) win 4096 <unknown 1>"))
    XCTAssertNil(DrillParse.script("+0 > S 0:0(0) win 4096 <mss 1460,nop"))
    XCTAssertNil(DrillParse.script("+0 > S 0:0(0) win 4096 <TS val 1 ecr>"))
    XCTAssertNotNil(DrillParse.script("+0 > S 0:0(0) win 4096 <...>"))
  }
}
