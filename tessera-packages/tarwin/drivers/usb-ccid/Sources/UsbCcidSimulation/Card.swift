// A smart card for tests: what ISO/IEC 7816-3 says a card does at its
// contacts (the answer to reset, T=0 and T=1) and a small application
// behind it, written from that text and sharing nothing with the driver.
// It records what the other side does against the rules in
// `protocolErrors`.

/// What a card's application answers a command with: all the data it has
/// for it and the status words.
public struct SimulatedCardAnswer: Sendable {
  public var data: [UInt8]
  public var status: UInt16
  public init(_ data: [UInt8] = [], status: UInt16 = 0x9000) {
    self.data = data
    self.status = status
  }
}

public final class SimulatedSmartCard {
  public struct Options: Sendable {
    /// The protocols the card offers, in its order: 0 and 1.
    public var protocols: [UInt8] = [1]
    /// The card is in specific mode: it speaks the first protocol only
    /// and says so (TA2).
    public var specificMode = false
    /// The largest information field the card takes in a T=1 block.
    public var fieldSize: UInt8 = 32
    /// T=1 blocks end in a CRC.
    public var crc = false
    /// TA1, when the card sends one.
    public var speed: UInt8?
    public var inverseConvention = false
    /// The voltages the card works at, as bits: 1 is 5 V, 2 is 3 V,
    /// 4 is 1.8 V.
    public var voltages: UInt8 = 7
    public var historical: [UInt8] = [0x54, 0x57]
    public init() {}
  }

  public let options: Options
  /// The application: header (CLA INS P1 P2), command data, and how many
  /// response bytes the command allows (nil when the card cannot know).
  /// By default: INS 0xA0 answers with the command's data, INS 0xB0
  /// with P1 P2 bytes of a pattern, INS 0xD0 takes data and answers
  /// nothing.
  public var application: ([UInt8], [UInt8], Int?) -> SimulatedCardAnswer
  /// The card does not answer its reset.
  public var mute = false
  /// The card answers no block or command while this is set.
  public var silent = false
  /// How often the card asks for more time before it answers a command.
  public var waitingExtensions = 0
  /// The next blocks the card sends have a wrong check.
  public var corruptBlocks = 0
  /// The next blocks the card gets are lost on the way: it sees a block
  /// whose check is wrong.
  public var garbleReceived = 0
  /// The card gives the next command up with an abort request.
  public var abortNext = false
  /// The card answers no protocol parameter selection, as one that does
  /// not take the offer.
  public var refusesPPS = false
  /// The card echoes its protocol parameter selection wrong and does not
  /// take the offer.
  public var corruptsPPS = false

  public private(set) var protocolErrors: [String] = []
  public private(set) var resets = 0
  /// Command APDUs the application got.
  public private(set) var commands = 0
  public private(set) var powered = false
  /// T=1 blocks the card got, and those it asked for again.
  public private(set) var blocksReceived = 0
  public private(set) var resynchronizations = 0
  /// The information field size the other side announced.
  public private(set) var announcedFieldSize: UInt8?
  /// Protocol parameter selections the card was offered.
  public private(set) var ppsExchanges = 0
  /// What the accepted selection put in force.
  public private(set) var negotiatedProtocol: UInt8?
  public private(set) var negotiatedSpeed: UInt8?
  /// The selection of this power-up was answered, taken or not: a card
  /// negotiates once after its reset (ISO/IEC 7816-3 section 9).
  private var ppsDone = false

  public init(_ options: Options = Options()) {
    self.options = options
    application = { header, data, _ in
      switch header[1] {
      case 0xa0: return SimulatedCardAnswer(data)
      case 0xb0:
        let count = Int(header[2]) << 8 | Int(header[3])
        return SimulatedCardAnswer((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) })
      case 0xd0: return SimulatedCardAnswer()
      default: return SimulatedCardAnswer(status: 0x6d00)
      }
    }
  }

  // MARK: Reset

  /// The answer to reset, built from the options (ISO/IEC 7816-3
  /// section 8.2): TS, T0, the interface bytes each TD announces, the
  /// historical bytes and, unless T=0 is all there is, the check byte.
  public var answerToReset: [UInt8] {
    let first = options.protocols.first ?? 0
    let onlyT0 = options.protocols == [0] && !options.specificMode
    // One entry for each TD: the protocol it names, and the TA, TB and
    // TC that follow it.
    var announcements: [(type: UInt8, a: UInt8?, b: UInt8?, c: UInt8?)] = []
    if !onlyT0 {
      let named = options.specificMode ? [first] : options.protocols
      for type in named { announcements.append((type, nil, nil, nil)) }
      // TA2 after TD1: specific mode, with the protocol it is fixed to.
      if options.specificMode { announcements[0].a = first }
      if named.contains(1) {
        // T=1's own bytes follow a TD that names T=1, the first TD
        // excepted, whose bytes are for every protocol.
        var place = announcements.indices.dropFirst().first { announcements[$0].type == 1 }
        if place == nil {
          announcements.append((1, nil, nil, nil))
          place = announcements.count - 1
        }
        announcements[place!].a = options.fieldSize
        announcements[place!].b = 0x45
        if options.crc { announcements[place!].c = 1 }
      }
    }
    var bytes: [UInt8] = [options.inverseConvention ? 0x3f : 0x3b]
    var indicator = UInt8(options.historical.count & 0x0f)
    if options.speed != nil { indicator |= 0x10 }
    if !announcements.isEmpty { indicator |= 0x80 }
    bytes.append(indicator)
    if let speed = options.speed { bytes.append(speed) }
    for (index, entry) in announcements.enumerated() {
      var announcement = entry.type
      if entry.a != nil { announcement |= 0x10 }
      if entry.b != nil { announcement |= 0x20 }
      if entry.c != nil { announcement |= 0x40 }
      if index + 1 < announcements.count { announcement |= 0x80 }
      bytes.append(announcement)
      for value in [entry.a, entry.b, entry.c] { if let value { bytes.append(value) } }
    }
    bytes += options.historical.prefix(15)
    // The check byte is there when a protocol other than T=0 is named.
    if announcements.contains(where: { $0.type != 0 }) {
      bytes.append(bytes.dropFirst().reduce(0, ^))
    }
    return bytes
  }

  /// Power and reset at a voltage (1 is 5 V, 2 is 3 V, 4 is 1.8 V). Nil
  /// when the card stays mute.
  public func reset(voltage: UInt8) -> [UInt8]? {
    guard !mute, options.voltages & voltage != 0 else {
      powered = false
      return nil
    }
    powered = true
    resets += 1
    sendNumber = 0
    expectedNumber = 0
    assembling = []
    outgoing = []
    lastSent = nil
    waiting = nil
    stored = []
    storedStatus = 0x9000
    announcedFieldSize = nil
    ppsDone = false
    negotiatedProtocol = nil
    negotiatedSpeed = nil
    return answerToReset
  }

  // MARK: Protocol and parameters selection

  /// Bytes of a protocol and parameters selection (ISO/IEC 7816-3
  /// section 9): the first exchange after the reset when it starts with
  /// PPSS, answered with its echo, the protocol and speed it names in
  /// force from then on. The first element is true when the bytes were a
  /// selection, whatever the card answered; the answer is nil when the
  /// card sends nothing.
  public func ppsExchange(_ bytes: [UInt8]) -> (Bool, [UInt8]?) {
    guard !ppsDone, bytes.count >= 2, bytes[0] == 0xff else { return (false, nil) }
    ppsDone = true
    ppsExchanges += 1
    guard !options.specificMode else {
      // A card in specific mode does not negotiate; the exchange is the
      // other side's mistake.
      protocolErrors.append("a protocol selection offered to a card in specific mode")
      return (true, nil)
    }
    guard !refusesPPS else { return (true, nil) }
    let descriptor = bytes[1]
    var optionals = 0
    if descriptor & 0x10 != 0 { optionals += 1 }
    if descriptor & 0x20 != 0 { optionals += 1 }
    if descriptor & 0x40 != 0 { optionals += 1 }
    guard bytes.count == 2 + optionals + 1, bytes.reduce(0, ^) == 0,
      descriptor & 0x20 == 0, descriptor & 0x40 == 0
    else {
      protocolErrors.append("a malformed protocol selection")
      return (true, nil)
    }
    // A card answers nothing to what it cannot accept; the protocol in
    // force goes on.
    guard options.protocols.contains(descriptor & 0x0f) else { return (true, nil) }
    if corruptsPPS {
      var echo = bytes
      echo[echo.count - 1] ^= 0xff
      return (true, echo)
    }
    negotiatedProtocol = descriptor & 0x0f
    if descriptor & 0x10 != 0 { negotiatedSpeed = bytes[2] }
    return (true, bytes)
  }

  public func powerOff() {
    powered = false
  }

  // MARK: Commands

  /// A whole command APDU, as a reader that speaks the protocol itself
  /// hands it over. Nil for bytes that are none.
  public func command(_ apdu: [UInt8]) -> [UInt8]? {
    guard apdu.count >= 4 else { return nil }
    let header = Array(apdu[..<4])
    var data: [UInt8] = []
    var expected: Int?
    let rest = Array(apdu[4...])
    if rest.isEmpty {
    } else if rest.count == 1 {
      expected = rest[0] == 0 ? 256 : Int(rest[0])
    } else if rest[0] != 0 {
      let count = Int(rest[0])
      if rest.count == 1 + count {
        data = Array(rest[1...])
      } else if rest.count == 2 + count {
        data = Array(rest[1..<1 + count])
        expected = rest[1 + count] == 0 ? 256 : Int(rest[1 + count])
      } else {
        return nil
      }
    } else {
      guard rest.count >= 3 else { return nil }
      let count = Int(rest[1]) << 8 | Int(rest[2])
      if rest.count == 3 {
        expected = count == 0 ? 65536 : count
      } else if rest.count == 3 + count {
        data = Array(rest[3...])
      } else if rest.count == 5 + count {
        data = Array(rest[3..<3 + count])
        let wanted = Int(rest[3 + count]) << 8 | Int(rest[4 + count])
        expected = wanted == 0 ? 65536 : wanted
      } else {
        return nil
      }
    }
    commands += 1
    let answer = application(header, data, expected)
    return Array(answer.data.prefix(expected ?? 0))
      + [UInt8(answer.status >> 8), UInt8(answer.status & 0xff)]
  }

  // MARK: T=0

  private var stored: [UInt8] = []
  private var storedStatus: UInt16 = 0x9000

  /// A T=0 command as the reader sends it: five bytes of header, and the
  /// data P3 counts when the command carries data. What comes back is
  /// the data and the status words, the procedure bytes left out.
  public func commandT0(_ bytes: [UInt8]) -> [UInt8]? {
    guard !silent else { return nil }
    // A selection comes before everything the protocol carries, at the
    // characters of the reset.
    let (selection, echo) = ppsExchange(bytes)
    if selection { return echo }
    guard bytes.count >= 5 else {
      protocolErrors.append("a T=0 command of \(bytes.count) bytes")
      return nil
    }
    let header = Array(bytes[..<4])
    let third = Int(bytes[4])
    func words(_ status: UInt16) -> [UInt8] { [UInt8(status >> 8), UInt8(status & 0xff)] }
    if bytes.count == 5 {
      let wanted = third == 0 ? 256 : third
      if header[1] == 0xc0 {
        // GET RESPONSE: what the last command left.
        guard !stored.isEmpty else { return words(0x6f00) }
        guard wanted <= stored.count else { return [0x6c, UInt8(truncatingIfNeeded: stored.count)] }
        let part = Array(stored.prefix(wanted))
        stored.removeFirst(wanted)
        return part + (stored.isEmpty ? words(storedStatus) : [0x61, UInt8(truncatingIfNeeded: min(stored.count, 256))])
      }
      stored = []
      commands += 1
      let answer = application(header, [], nil)
      guard answer.status == 0x9000, !answer.data.isEmpty else { return words(answer.status) }
      // A card says the length it has when the command names another.
      guard answer.data.count >= wanted else { return [0x6c, UInt8(answer.data.count)] }
      return Array(answer.data.prefix(wanted)) + words(answer.status)
    }
    guard bytes.count == 5 + third, third > 0 else {
      protocolErrors.append("a T=0 command whose P3 does not count its data")
      return words(0x6700)
    }
    stored = []
    commands += 1
    let answer = application(header, Array(bytes[5...]), nil)
    guard !answer.data.isEmpty else { return words(answer.status) }
    stored = answer.data
    storedStatus = answer.status
    return [0x61, UInt8(truncatingIfNeeded: min(stored.count, 256))]
  }

  // MARK: T=1

  private var sendNumber: UInt8 = 0
  private var expectedNumber: UInt8 = 0
  private var assembling: [UInt8] = []
  private var outgoing: [UInt8] = []
  private var lastSent: [UInt8]?
  /// The command whose answer waits for the waiting time extension.
  private var waiting: [UInt8]?

  private func trailer(_ body: [UInt8]) -> [UInt8] {
    guard options.crc else {
      var sum: UInt8 = 0
      for byte in body { sum ^= byte }
      return [sum]
    }
    // ISO/IEC 13239's 16-bit frame check sequence: x^16 + x^12 + x^5 + 1,
    // bits sent least significant first, preset to ones, complemented.
    var register: UInt16 = 0xffff
    for byte in body {
      for bit in 0..<8 {
        let incoming = UInt16(byte >> UInt8(bit)) & 1
        let feedback = (register & 1) ^ incoming
        register >>= 1
        if feedback != 0 { register ^= 0x8408 }
      }
    }
    register ^= 0xffff
    return [UInt8(register >> 8), UInt8(register & 0xff)]
  }

  private func frame(_ control: UInt8, _ information: [UInt8] = []) -> [UInt8] {
    let body = [0, control, UInt8(information.count)] + information
    var sent = body + trailer(body)
    lastSent = sent
    if corruptBlocks > 0 {
      corruptBlocks -= 1
      sent[sent.count - 1] ^= 0x55
    }
    return sent
  }

  private func nextInformation() -> [UInt8] {
    let size = Int(announcedFieldSize ?? 32)
    let part = Array(outgoing.prefix(size))
    outgoing.removeFirst(part.count)
    let control = sendNumber << 6 | (outgoing.isEmpty ? 0 : 0x20)
    sendNumber ^= 1
    return frame(control, part)
  }

  private func answerCommand(_ apdu: [UInt8]) -> [UInt8] {
    if abortNext {
      abortNext = false
      return frame(0xc2)
    }
    if waitingExtensions > 0 {
      waitingExtensions -= 1
      waiting = apdu
      return frame(0xc3, [2])
    }
    guard let response = command(apdu) else {
      protocolErrors.append("bytes that are no command APDU")
      outgoing = [0x67, 0x00]
      return nextInformation()
    }
    outgoing = response
    return nextInformation()
  }

  /// A T=1 block from the reader; what the card sends back, or nil when
  /// it sends nothing.
  public func block(_ bytes: [UInt8]) -> [UInt8]? {
    guard !silent else { return nil }
    blocksReceived += 1
    let checkBytes = options.crc ? 2 : 1
    var whole = bytes.count >= 3 + checkBytes && bytes.count == 3 + Int(bytes[2]) + checkBytes
    if whole {
      let body = Array(bytes[..<(bytes.count - checkBytes)])
      whole = trailer(body) == Array(bytes[(bytes.count - checkBytes)...])
    }
    if garbleReceived > 0 {
      garbleReceived -= 1
      whole = false
    } else if !whole {
      protocolErrors.append("a T=1 block with a wrong length or check")
    }
    guard whole else { return frame(0x81 | expectedNumber << 4) }
    if bytes[0] != 0 { protocolErrors.append("a T=1 block to node address \(bytes[0])") }
    let control = bytes[1]
    let information = Array(bytes[3..<3 + Int(bytes[2])])
    if control & 0x80 == 0 {
      // An information block.
      if information.count > Int(options.fieldSize) {
        protocolErrors.append("an information field of \(information.count) bytes for a card that takes \(options.fieldSize)")
      }
      guard control >> 6 & 1 == expectedNumber else { return frame(0x82 | expectedNumber << 4) }
      if !outgoing.isEmpty {
        protocolErrors.append("a command while the card's response is not all taken")
        outgoing = []
      }
      expectedNumber ^= 1
      assembling += information
      if control & 0x20 != 0 { return frame(0x80 | expectedNumber << 4) }
      let apdu = assembling
      assembling = []
      return answerCommand(apdu)
    }
    if control & 0x40 == 0 {
      // A receive-ready block: the number of the block wanted next.
      if !information.isEmpty { protocolErrors.append("a receive-ready block with information") }
      let wanted = control >> 4 & 1
      if wanted == sendNumber, !outgoing.isEmpty, control & 0x0f == 0 {
        return nextInformation()
      }
      // The reader wants what was sent last once more.
      guard var again = lastSent else { return frame(0x80 | expectedNumber << 4) }
      if corruptBlocks > 0 {
        corruptBlocks -= 1
        again[again.count - 1] ^= 0x55
      }
      return again
    }
    switch control {
    case 0xc0:
      resynchronizations += 1
      sendNumber = 0
      expectedNumber = 0
      assembling = []
      outgoing = []
      waiting = nil
      return frame(0xe0)
    case 0xc1:
      guard information.count == 1, information[0] >= 1, information[0] != 0xff else {
        protocolErrors.append("an information field size request without a size")
        return frame(0x82 | expectedNumber << 4)
      }
      announcedFieldSize = information[0]
      return frame(0xe1, information)
    case 0xc2:
      assembling = []
      outgoing = []
      return frame(0xe2)
    case 0xe3:
      guard let apdu = waiting else {
        protocolErrors.append("a waiting time response nobody asked for")
        return frame(0x82 | expectedNumber << 4)
      }
      if information != [2] { protocolErrors.append("a waiting time response with another multiplier") }
      waiting = nil
      return answerCommand(apdu)
    case 0xe2:
      // The reader agreed to the card's abort; the card gives the turn
      // back with a receive-ready block.
      return frame(0x80 | expectedNumber << 4)
    default:
      protocolErrors.append("a supervisory block the card does not know")
      return frame(0x82 | expectedNumber << 4)
    }
  }
}
