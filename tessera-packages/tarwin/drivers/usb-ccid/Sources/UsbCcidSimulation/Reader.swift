import TarwinDeviceKit
import UsbSimulation

/// A smart card reader for tests: a CCID interface as "Specification for
/// Integrated Circuit(s) Cards Interface Devices", revision 1.1, describes
/// it, written from that text and sharing nothing with the driver. Cards
/// are `SimulatedSmartCard`s put into its slots. It checks what the host
/// does against the class rules and records each breach in
/// `protocolErrors`.
public final class SimulatedCardReader: SimulatedUsbDevice {
  public enum Level: Sendable { case character, tpdu, shortAPDU, extendedAPDU }

  public struct Options: Sendable {
    public var slots = 1
    public var level = Level.tpdu
    /// Voltages the reader applies, as bits: 1 is 5 V, 2 is 3 V, 4 is
    /// 1.8 V.
    public var voltages: UInt8 = 7
    /// The reader finds the card's voltage itself.
    public var selectsVoltage = false
    /// The reader sets its parameters from the answer to reset.
    public var configuresParameters = false
    /// The reader negotiates protocol and speed with the card.
    public var negotiatesParameters = false
    /// The reader tells a T=1 card its information field size.
    public var negotiatesFieldSize = false
    /// dwProtocols.
    public var protocols: UInt32 = 3
    public var maxFieldSize: UInt32 = 254
    public var maxMessageBytes: UInt32 = 271
    public var hasInterrupt = true
    /// The reader calls every card "changed" the first time it tells.
    public var announces = true
    public var hasAbort = true
    /// The class descriptor comes after the endpoints, as on readers
    /// older than the class.
    public var descriptorAfterEndpoints = false
    /// A keyboard interface comes first, as on keyboards with a reader.
    public var keyboard = false
    /// The reader has a keypad on which a PIN is verified (bPINSupport
    /// bit 0). PIN entry is carried only at the APDU levels.
    public var pinVerification = false
    /// The keypad carries PIN modification (bPINSupport bit 1).
    public var pinModification = false
    public init() {}
  }

  public let options: Options
  /// Answer the next transfer on this endpoint with a stall.
  public var stallNext: Set<UInt8> = []
  /// The reader takes commands and answers none.
  public var mute = false
  /// Answers wait in the reader until this is cleared.
  public var holdsAnswers = false
  /// The most bytes of an answer the reader hands over in one transfer.
  public var burstBytes = Int.max
  /// On a reader of single characters, the most of the card's
  /// characters one answer carries: the rest wait in the reader for
  /// the host to clock out with a later command, as they reach the
  /// host on the wire only as the reader's clocking carries them.
  public var characterBurst = Int.max
  /// The next command fails with this error code.
  public var failNext: UInt8?
  /// The digits the user enters at the keypad, one string per prompt in
  /// order: a verification takes one, a modification one per PIN it
  /// asks for. An operation that finds no entry left times the entry
  /// out, as a user who never finishes.
  public var pinEntries: [String] = []
  /// The user cancels the PIN entry under way on the keypad.
  public var pinEntryCancelled = false
  /// The command APDUs the reader sent to cards with the PIN formatted
  /// in, most recent last.
  public private(set) var pinCommands: [[UInt8]] = []
  /// How often each kind of message arrived, by its type byte.
  public private(set) var messages: [UInt8: Int] = [:]
  /// bPowerSelect of every power-on, in order of arrival, at most the
  /// last sixty-four.
  public private(set) var powerSelections: [UInt8] = []
  public private(set) var abortRequests = 0

  public static let bulkOut: UInt8 = 0x01
  public static let bulkIn: UInt8 = 0x82
  public static let interruptIn: UInt8 = 0x83

  private struct Held {
    var kind: UInt8
    var sequence: UInt8
    var specific: [UInt8]
    var data: [UInt8]
  }
  private struct Slot {
    var card: SimulatedSmartCard?
    var powered = false
    var changed = false
    var protocolNumber: UInt8 = 0
    var parameters: [UInt8] = [0x11, 0, 0, 10, 0]
    var parametersSet = false
    /// Pieces of a command APDU taken so far.
    var assembling: [UInt8]?
    /// What is left of a response APDU sent in pieces.
    var outgoing: [UInt8] = []
    /// On a reader of single characters, what the card has said that
    /// the host has not yet clocked out: the wire is slower than the
    /// answer's production, and a card's characters reach the host as
    /// the reader's clocking carries them, not all at once.
    var characterQueue: [UInt8] = []
    var aborting: UInt8?
    var holds = false
    var held: Held?
    var multiplierExpected = false
  }
  private var slots: [Slot]
  private var answers: [[UInt8]] = []
  private var answerOffset = 0
  private var errors: [[UInt8]] = []

  public init(_ options: Options = Options()) {
    self.options = options
    slots = .init(repeating: Slot(changed: options.announces), count: options.slots)
    var features: UInt32 = 0
    if options.configuresParameters { features |= 0x02 }
    if options.selectsVoltage { features |= 0x08 }
    if options.negotiatesParameters { features |= 0x40 }
    if options.negotiatesFieldSize { features |= 0x400 }
    switch options.level {
    case .character: break
    case .tpdu: features |= 0x0001_0000
    case .shortAPDU: features |= 0x0002_0000
    case .extendedAPDU: features |= 0x0004_0000
    }
    func word(_ value: UInt32) -> [UInt8] {
      [UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 24)]
    }
    var descriptor: [UInt8] = [0x36, 0x21, 0x10, 0x01, UInt8(options.slots - 1), options.voltages]
    descriptor += word(options.protocols)
    descriptor += word(3580) + word(3580) + [0]
    descriptor += word(9600) + word(9600) + [0]
    descriptor += word(options.maxFieldSize)
    descriptor += word(0) + word(0)
    descriptor += word(features)
    descriptor += word(options.maxMessageBytes)
    var pinSupport: UInt8 = 0
    if options.pinVerification { pinSupport |= 1 }
    if options.pinModification { pinSupport |= 2 }
    descriptor += [0xff, 0xff, 0, 0, pinSupport, 1]
    var endpoints = [
      SimulatedEndpoint(address: Self.bulkOut, attributes: 2, maxPacket: 512, interval: 0),
      SimulatedEndpoint(address: Self.bulkIn, attributes: 2, maxPacket: 512, interval: 0),
    ]
    if options.hasInterrupt {
      endpoints.append(
        SimulatedEndpoint(address: Self.interruptIn, attributes: 3, maxPacket: 8, interval: 8))
    }
    if options.descriptorAfterEndpoints { endpoints[endpoints.count - 1].extra = descriptor }
    var interfaces: [SimulatedInterface] = []
    if options.keyboard {
      interfaces.append(
        SimulatedInterface(
          number: 0, alternate: 0, classCode: 3, subclass: 1, interfaceProtocol: 1,
          endpoints: [SimulatedEndpoint(address: 0x84, attributes: 3, maxPacket: 8, interval: 8)],
          extra: []))
    }
    interfaces.append(
      SimulatedInterface(
        number: options.keyboard ? 1 : 0, alternate: 0, classCode: 0x0b, subclass: 0,
        interfaceProtocol: 0, endpoints: endpoints,
        extra: options.descriptorAfterEndpoints ? [] : descriptor))
    super.init(speed: .high, configurations: [SimulatedConfiguration(interfaces: interfaces)])
  }

  /// The number of the CCID interface.
  public var interface: UInt8 { options.keyboard ? 1 : 0 }

  // MARK: What a test does to the reader

  public func insert(_ card: SimulatedSmartCard, slot: Int = 0) {
    remove(slot: slot)
    slots[slot].card = card
    slots[slot].changed = true
  }

  public func remove(slot: Int = 0) {
    guard let card = slots[slot].card else { return }
    card.powerOff()
    slots[slot].card = nil
    slots[slot].powered = false
    slots[slot].changed = true
    slots[slot].assembling = nil
    slots[slot].outgoing = []
    if let held = slots[slot].held {
      slots[slot].held = nil
      fail(held.kind, slot, held.sequence, 0xfe)
    }
  }

  /// Forgets that slots changed, as if the host had been told.
  public func settle() { for index in slots.indices { slots[index].changed = false } }

  /// The card in the slot takes its time: the reader keeps the next
  /// command for it until `release(slot:)`.
  public func hold(slot: Int = 0) { slots[slot].holds = true }

  public func release(slot: Int = 0) {
    slots[slot].holds = false
    guard let held = slots[slot].held else { return }
    slots[slot].held = nil
    perform(held, slot)
  }

  /// The reader takes the slot's power and reports why.
  public func hardwareError(slot: Int = 0, code: UInt8 = 1) {
    slots[slot].card?.powerOff()
    slots[slot].powered = false
    errors.append([0x51, UInt8(slot), 0, code])
  }

  public func isPowered(slot: Int = 0) -> Bool { slots[slot].powered }
  public var answersWaiting: Int { answers.count }

  // MARK: The device

  public override func reset() {
    super.reset()
    answers = []
    answerOffset = 0
    for index in slots.indices {
      slots[index].card?.powerOff()
      let card = slots[index].card
      slots[index] = Slot(card: card, changed: options.announces)
    }
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x21 else { return nil }
    guard setup.index == UInt16(interface) else {
      noteProtocolError("a class request to interface \(setup.index)")
      return .stall
    }
    // ABORT (section 5.3.1): the slot in the value's low byte, the
    // sequence number in its high byte.
    guard setup.request == 1, setup.requestType == 0x21, options.hasAbort else { return .stall }
    let slot = Int(setup.value & 0xff)
    guard slot < slots.count, setup.length == 0 else {
      noteProtocolError("an abort request the class does not define")
      return .stall
    }
    abortRequests += 1
    slots[slot].aborting = UInt8(setup.value >> 8)
    slots[slot].held = nil
    slots[slot].assembling = nil
    slots[slot].outgoing = []
    slots[slot].characterQueue = []
    // What the slot had to say is dropped with the command.
    if answerOffset == 0 { answers.removeAll { $0[5] == UInt8(slot) } }
    return .ack
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    if endpoint == Self.interruptIn, options.hasInterrupt {
      if !errors.isEmpty { return .data(errors.removeFirst()) }
      guard slots.contains(where: \.changed) else { return .nak }
      // RDR_to_PC_NotifySlotChange: two bits a slot, the low one says a
      // card is there, the high one that this changed.
      var bytes = [UInt8](repeating: 0, count: 1 + (slots.count + 3) / 4)
      bytes[0] = 0x50
      for index in slots.indices {
        var bits: UInt8 = slots[index].card != nil ? 1 : 0
        if slots[index].changed { bits |= 2 }
        bytes[1 + index / 4] |= bits << UInt8(2 * (index % 4))
        slots[index].changed = false
      }
      return .data(Array(bytes.prefix(length)))
    }
    guard endpoint == Self.bulkIn else { return .nak }
    guard !mute, !holdsAnswers, let answer = answers.first else { return .nak }
    let count = min(answer.count - answerOffset, length, burstBytes)
    let part = Array(answer[answerOffset..<answerOffset + count])
    answerOffset += count
    if answerOffset == answer.count {
      answers.removeFirst()
      answerOffset = 0
    }
    return .data(part)
  }

  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    if stallNext.remove(endpoint) != nil { return .stall }
    guard endpoint == Self.bulkOut else { return .ack }
    guard data.count >= 10 else {
      noteProtocolError("a message of \(data.count) bytes")
      return .ack
    }
    let counted =
      Int(data[1]) | Int(data[2]) << 8 | Int(data[3]) << 16 | Int(data[4]) << 24
    guard data.count == 10 + counted else {
      noteProtocolError("a message whose length does not count its data")
      return .ack
    }
    if data.count > Int(options.maxMessageBytes) {
      noteProtocolError("a message longer than the reader takes")
    }
    messages[data[0], default: 0] += 1
    guard !mute else { return .ack }
    let command = Held(
      kind: data[0], sequence: data[6], specific: Array(data[7..<10]), data: Array(data[10...]))
    let slot = Int(data[5])
    guard slot < slots.count else {
      // bError 5: the slot does not exist.
      answer(answerKind(command.kind), UInt8(truncatingIfNeeded: slot), command.sequence, 0x42, 5)
      noteProtocolError("a command for slot \(slot)")
      return .ack
    }
    if let aborting = slots[slot].aborting {
      if command.kind == 0x72, command.sequence == aborting {
        slots[slot].aborting = nil
        succeed(0x81, slot, command.sequence)
      } else {
        fail(command.kind, slot, command.sequence, 0xff)
      }
      return .ack
    }
    if slots.contains(where: { $0.held != nil }) {
      // One slot is busy at a time (bMaxCCIDBusySlots).
      noteProtocolError("a command while the reader has one")
      fail(command.kind, slot, command.sequence, 0xe0)
      return .ack
    }
    if let code = failNext {
      failNext = nil
      fail(command.kind, slot, command.sequence, code)
      return .ack
    }
    if slots[slot].holds, command.kind == 0x6f || command.kind == 0x69 {
      slots[slot].held = command
      return .ack
    }
    perform(command, slot)
    return .ack
  }

  // MARK: Answers

  private func answerKind(_ command: UInt8) -> UInt8 {
    switch command {
    case 0x62, 0x6f: return 0x80
    case 0x61, 0x6c: return 0x82
    default: return 0x81
    }
  }

  private func cardStatus(_ slot: Int) -> UInt8 {
    guard slot < slots.count, slots[slot].card != nil else { return 2 }
    return slots[slot].powered ? 0 : 1
  }

  private func answer(
    _ kind: UInt8, _ slot: UInt8, _ sequence: UInt8, _ status: UInt8, _ error: UInt8,
    _ last: UInt8 = 0, _ data: [UInt8] = []
  ) {
    let count = data.count
    answers.append(
      [
        kind, UInt8(count & 0xff), UInt8(count >> 8 & 0xff), UInt8(count >> 16 & 0xff),
        UInt8(count >> 24), slot, sequence, status, error, last,
      ] + data)
  }

  private func succeed(
    _ kind: UInt8, _ slot: Int, _ sequence: UInt8, last: UInt8 = 0, _ data: [UInt8] = []
  ) {
    answer(kind, UInt8(slot), sequence, cardStatus(slot), 0, last, data)
  }

  private func fail(_ command: UInt8, _ slot: Int, _ sequence: UInt8, _ error: UInt8) {
    answer(answerKind(command), UInt8(slot), sequence, 0x40 | cardStatus(slot), error)
  }

  // MARK: Commands

  private func perform(_ command: Held, _ slot: Int) {
    let sequence = command.sequence
    switch command.kind {
    case 0x62:
      powerOn(command, slot)
    case 0x63:
      slots[slot].card?.powerOff()
      slots[slot].powered = false
      succeed(0x81, slot, sequence)
    case 0x65:
      succeed(0x81, slot, sequence)
    case 0x6c:
      guard slots[slot].powered else { return fail(command.kind, slot, sequence, 0xfe) }
      succeed(0x82, slot, sequence, last: slots[slot].protocolNumber, slots[slot].parameters)
    case 0x61:
      setParameters(command, slot)
    case 0x69:
      secure(command, slot)
    case 0x6f:
      transfer(command, slot)
    case 0x72:
      noteProtocolError("an abort message without the request before it")
      fail(command.kind, slot, sequence, 0xff)
    default:
      // bError 0: the command is not supported.
      fail(command.kind, slot, sequence, 0)
    }
  }

  private func powerOn(_ command: Held, _ slot: Int) {
    let select = command.specific[0]
    if powerSelections.count == 64 { powerSelections.removeFirst() }
    powerSelections.append(select)
    if !command.data.isEmpty { noteProtocolError("a power-on message with data") }
    var tries: [UInt8]
    switch select {
    case 0:
      guard options.selectsVoltage else {
        noteProtocolError("automatic voltage asked of a reader without it")
        return fail(command.kind, slot, command.sequence, 7)
      }
      tries = [4, 2, 1].filter { options.voltages & $0 != 0 }
    case 1, 2, 3:
      let bit: UInt8 = select == 1 ? 1 : select == 2 ? 2 : 4
      guard options.voltages & bit != 0 else {
        noteProtocolError("a voltage the reader does not have")
        return fail(command.kind, slot, command.sequence, 7)
      }
      tries = [bit]
    default:
      noteProtocolError("power selection \(select)")
      return fail(command.kind, slot, command.sequence, 7)
    }
    slots[slot].powered = false
    slots[slot].assembling = nil
    slots[slot].outgoing = []
    slots[slot].characterQueue = []
    slots[slot].multiplierExpected = false
    guard let card = slots[slot].card else { return fail(command.kind, slot, command.sequence, 0xfe) }
    var reply: [UInt8]?
    while reply == nil, !tries.isEmpty { reply = card.reset(voltage: tries.removeFirst()) }
    guard let reply else { return fail(command.kind, slot, command.sequence, 0xfe) }
    slots[slot].powered = true
    let own = options.configuresParameters || options.negotiatesParameters || options.level != .tpdu
    let chosen = card.options.protocols.first { options.protocols & (1 << UInt32($0)) != 0 }
    if own, let chosen {
      slots[slot].protocolNumber = chosen
      slots[slot].parametersSet = true
    } else {
      slots[slot].protocolNumber = 0
      slots[slot].parametersSet = false
    }
    slots[slot].parameters =
      slots[slot].protocolNumber == 1
      ? [0x11, 0x10 | (card.options.crc ? 1 : 0), 0, 0x45, 0, card.options.fieldSize, 0]
      : [0x11, 0, 0, 10, 0]
    succeed(0x80, slot, command.sequence, reply)
  }

  private func setParameters(_ command: Held, _ slot: Int) {
    guard slots[slot].powered, let card = slots[slot].card else {
      return fail(command.kind, slot, command.sequence, 0xfe)
    }
    let number = command.specific[0]
    guard number <= 1, command.data.count == (number == 0 ? 5 : 7) else {
      noteProtocolError("parameters of \(command.data.count) bytes for protocol \(number)")
      return fail(command.kind, slot, command.sequence, 1)
    }
    guard options.protocols & (1 << UInt32(number)) != 0 else {
      return fail(command.kind, slot, command.sequence, 7)
    }
    if !card.options.protocols.contains(number) {
      noteProtocolError("parameters for a protocol the card does not offer")
    }
    if number == 1, (command.data[1] & 1 != 0) != card.options.crc {
      noteProtocolError("parameters with another check than the card's")
    }
    if number == 1, command.data[5] != card.options.fieldSize {
      noteProtocolError("parameters with another field size than the card's")
    }
    slots[slot].protocolNumber = number
    slots[slot].parameters = command.data
    slots[slot].parametersSet = true
    succeed(0x82, slot, command.sequence, last: number, command.data)
  }

  private func transfer(_ command: Held, _ slot: Int) {
    let sequence = command.sequence
    guard slots[slot].powered, let card = slots[slot].card else {
      return fail(command.kind, slot, sequence, 0xfe)
    }
    let level = UInt16(command.specific[1]) | UInt16(command.specific[2]) << 8
    switch options.level {
    case .character:
      // The reader knows no protocol: every character the message
      // carries is clocked out to the card in order, and whatever the
      // card answered while they left is what the answer carries. An
      // empty message clocks out what the card still has to say.
      if level != 0 { noteProtocolError("a level parameter on a reader of characters") }
      for byte in command.data { slots[slot].characterQueue += card.character(byte) }
      let count = min(slots[slot].characterQueue.count, characterBurst)
      let reply = Array(slots[slot].characterQueue.prefix(count))
      slots[slot].characterQueue.removeFirst(count)
      succeed(0x80, slot, sequence, reply)
    case .tpdu:
      // A protocol and parameters selection is the one exchange the card
      // takes before its parameters are set; the reader carries its
      // characters as it does the protocol's own.
      let selection = command.data.count >= 3 && command.data[0] == 0xff
      if !slots[slot].parametersSet, !selection {
        noteProtocolError("a block before the parameters were set")
      }
      if level != 0 { noteProtocolError("a level parameter on a reader of protocol units") }
      let reply: [UInt8]?
      if slots[slot].protocolNumber == 0 {
        if command.specific[0] != 0 { noteProtocolError("a waiting time multiplier for T=0") }
        reply = card.commandT0(command.data)
      } else {
        if command.specific[0] != 0, !slots[slot].multiplierExpected {
          noteProtocolError("a waiting time multiplier the card did not ask for")
        }
        if command.data.count > Int(options.maxFieldSize) + 5 {
          noteProtocolError("a block longer than the reader's field size allows")
        }
        reply = card.block(command.data)
        // The card asks for more time with S(WTX request).
        slots[slot].multiplierExpected = reply.map { $0.count > 1 && $0[1] == 0xc3 } ?? false
      }
      guard let reply else { return fail(command.kind, slot, sequence, 0xfe) }
      succeed(0x80, slot, sequence, reply)
    case .shortAPDU, .extendedAPDU:
      let extended = options.level == .extendedAPDU
      var apdu: [UInt8]?
      switch level {
      case 0:
        if slots[slot].assembling != nil { noteProtocolError("a whole command inside a chain") }
        slots[slot].assembling = nil
        apdu = command.data
      case 1 where extended:
        if slots[slot].assembling != nil { noteProtocolError("a chain begun twice") }
        slots[slot].assembling = command.data
      case 3 where extended, 2 where extended:
        guard let begun = slots[slot].assembling else {
          noteProtocolError("a chain continued that was not begun")
          return fail(command.kind, slot, sequence, 8)
        }
        if level == 3 {
          slots[slot].assembling = begun + command.data
        } else {
          slots[slot].assembling = nil
          apdu = begun + command.data
        }
      case 0x10 where extended:
        guard !slots[slot].outgoing.isEmpty, command.data.isEmpty else {
          noteProtocolError("a response asked on that is not there")
          return fail(command.kind, slot, sequence, 8)
        }
        return deliver(slot, sequence, first: false)
      default:
        noteProtocolError("level parameter \(level)")
        return fail(command.kind, slot, sequence, 8)
      }
      guard let apdu else {
        // The reader has a piece and waits for the next.
        return succeed(0x80, slot, sequence, last: 0x10)
      }
      if !slots[slot].outgoing.isEmpty {
        noteProtocolError("a command while the response is not all taken")
        slots[slot].outgoing = []
      }
      if !extended, apdu.count > 5, apdu[4] == 0 {
        return fail(command.kind, slot, sequence, 7)
      }
      runCommand(apdu, slot: slot, sequence: sequence, kind: command.kind)
    }
  }

  /// A whole command APDU to the card, as every level that carries
  /// APDUs ends in: time extensions, the answer in pieces as it is long.
  private func runCommand(_ apdu: [UInt8], slot: Int, sequence: UInt8, kind: UInt8) {
    guard let card = slots[slot].card else { return fail(kind, slot, sequence, 0xfe) }
    guard !card.silent else { return fail(kind, slot, sequence, 0xfe) }
    // The card asks its reader for more time; the reader tells the
    // host each time (bmCommandStatus 2).
    while card.waitingExtensions > 0 {
      card.waitingExtensions -= 1
      answer(0x80, UInt8(slot), sequence, 0x80 | cardStatus(slot), 1)
    }
    guard let response = card.command(apdu) else {
      return fail(kind, slot, sequence, 0xf4)
    }
    slots[slot].outgoing = response
    deliver(slot, sequence, first: true)
  }


  // MARK: PIN entry (CCID 1.1 section 6.1.11)

  /// A PIN verification or modification (PC_to_RDR_Secure). The reader
  /// prompts on its own display, takes the digits on its keypad,
  /// formats them into the command APDU as the structure says and sends
  /// the command to the card; the PIN never leaves the reader.
  private func secure(_ command: Held, _ slot: Int) {
    let sequence = command.sequence
    guard slots[slot].powered, slots[slot].card != nil else {
      return fail(command.kind, slot, sequence, 0xfe)
    }
    guard options.level == .shortAPDU || options.level == .extendedAPDU else {
      // This reader's keypad is carried at the APDU levels only.
      return fail(command.kind, slot, sequence, 0)
    }
    let level = UInt16(command.specific[1]) | UInt16(command.specific[2]) << 8
    let extended = options.level == .extendedAPDU
    var data: [UInt8]?
    switch level {
    case 0:
      if slots[slot].assembling != nil { noteProtocolError("a whole command inside a chain") }
      slots[slot].assembling = nil
      data = command.data
    case 1 where extended:
      if slots[slot].assembling != nil { noteProtocolError("a chain begun twice") }
      slots[slot].assembling = command.data
    case 3 where extended, 2 where extended:
      guard let begun = slots[slot].assembling else {
        noteProtocolError("a chain continued that was not begun")
        return fail(command.kind, slot, sequence, 8)
      }
      if level == 3 {
        slots[slot].assembling = begun + command.data
      } else {
        slots[slot].assembling = nil
        data = begun + command.data
      }
    case 0x10 where extended:
      guard !slots[slot].outgoing.isEmpty, command.data.isEmpty else {
        noteProtocolError("a response asked on that is not there")
        return fail(command.kind, slot, sequence, 8)
      }
      return deliver(slot, sequence, first: false)
    default:
      noteProtocolError("level parameter \(level) on a PIN command")
      return fail(command.kind, slot, sequence, 8)
    }
    guard let data else {
      return succeed(0x80, slot, sequence, last: 0x10)
    }
    guard let operation = data.first, operation <= 1 else {
      // Operations past PIN modification are the character level's.
      return fail(command.kind, slot, sequence, 10)
    }
    let verify = operation == 0
    if verify, !options.pinVerification { return fail(command.kind, slot, sequence, 0) }
    if !verify, !options.pinModification { return fail(command.kind, slot, sequence, 0) }
    // The fixed fields end where the message indices begin. Layouts of
    // CCID 1.1 sections 6.1.11.2 and 6.1.11.7, within abData: the
    // verification has its one message index always, the modification
    // one per message the host named, the first always.
    let head = verify ? 11 : 14
    guard data.count >= head else {
      noteProtocolError("a PIN structure of \(data.count) bytes")
      return fail(command.kind, slot, sequence, 10)
    }
    let messages = Int(data[verify ? 8 : 11])
    let indices = verify ? 1 : (messages == 0 || messages == 0xff ? 1 : min(messages, 3))
    let apduAt = head + indices + 3
    guard data.count > apduAt + 4 else {
      noteProtocolError("a PIN structure without its APDU")
      return fail(command.kind, slot, sequence, 10)
    }
    let template = Array(data[apduAt...])
    // Only VERIFY and CHANGE/UNBLOCK may carry a PIN (CCID 1.1 section
    // 6.1.11.7): the reader refuses every other INS with the index of
    // the byte in the message.
    let instruction = template[1]
    let expected: UInt8 = verify ? 0x20 : 0x24
    guard instruction == expected else {
      noteProtocolError("a PIN command with INS \(instruction)")
      return fail(command.kind, slot, sequence, UInt8(10 + apduAt + 1))
    }
    if !slots[slot].outgoing.isEmpty {
      noteProtocolError("a PIN command while the response is not all taken")
      slots[slot].outgoing = []
    }
    // The keypad. An entry missing is a user who never finishes; the
    // cancel key is the user's refusal.
    if pinEntryCancelled {
      pinEntryCancelled = false
      pinEntries = []
      return fail(command.kind, slot, sequence, 0xef)
    }
    let confirm = !verify ? data[9] : 0
    var prompts = 1
    if !verify {
      prompts = (confirm & 2 != 0 ? 1 : 0) + 1 + (confirm & 1 != 0 ? 1 : 0)
    }
    guard pinEntries.count >= prompts else {
      pinEntries = []
      return fail(command.kind, slot, sequence, 0xf0)
    }
    let entries = Array(pinEntries.prefix(prompts))
    pinEntries.removeFirst(prompts)
    if !verify, confirm & 1 != 0 {
      // The confirmation has to be the new PIN again; a user who cannot
      // repeat it gives up.
      let newAt = confirm & 2 != 0 ? 1 : 0
      if entries[newAt] != entries[newAt + 1] { return fail(command.kind, slot, sequence, 0xef) }
    }
    guard let apdu = format(template, entries: entries, structure: data, verify: verify, slot: slot)
    else {
      return fail(command.kind, slot, sequence, 13)
    }
    pinCommands.append(apdu)
    runCommand(apdu, slot: slot, sequence: sequence, kind: command.kind)
  }

  /// The command APDU with the entered PINs formatted into it; nil when
  /// the structure describes what cannot be laid out. `entries` are the
  /// digits of each prompt in order: for a modification the current
  /// PIN, the new PIN, its confirmation.
  private func format(
    _ template: [UInt8], entries: [String], structure data: [UInt8], verify: Bool, slot: Int
  ) -> [UInt8]? {
    // Where the command's data field begins: past the header and Lc.
    let dataAt: Int
    if template.count <= 5 { return nil }
    if template[4] != 0 {
      dataAt = 5
    } else {
      guard template.count > 7 else { return nil }
      dataAt = 7
    }
    var apdu = template
    let formatByte = data[2]
    let blockString = data[3]
    let lengthFormat = data[4]
    let blockBytes = Int(blockString & 0xf)
    let lengthBits = Int(blockString >> 4)
    let byteUnits = formatByte & 0x80 != 0
    let position = Int(formatByte >> 3 & 0xf)
    let right = formatByte & 4 != 0
    let kind = formatByte & 3
    guard blockBytes > 0, blockBytes <= 15 else {
      noteProtocolError("a PIN block of \(blockBytes) bytes")
      return nil
    }
    if !byteUnits, position % 8 != 0 {
      noteProtocolError("a PIN position that is no whole bytes")
      return nil
    }
    let positionBytes = byteUnits ? position : position / 8
    // One entry per PIN the structure carries: the verification's one,
    // or the modification's current and new PIN (the confirmation is
    // the new PIN again and is not formatted twice).
    let placements: [(entry: Int, offset: Int)]
    if verify {
      placements = [(0, 0)]
    } else {
      let confirm = data[9]
      let newAt = confirm & 2 != 0 ? 1 : 0
      placements =
        (confirm & 2 != 0 ? [(0, Int(data[5]))] : []) + [(newAt, Int(data[6]))]
    }
    for (entryIndex, insertion) in placements {
      let digits = entries[entryIndex].compactMap { $0.wholeNumberValue }
      guard digits.count == entries[entryIndex].count, !digits.isEmpty else {
        noteProtocolError("a PIN that is no digits")
        return nil
      }
      let start = dataAt + insertion + positionBytes
      guard start + blockBytes <= apdu.count else {
        noteProtocolError("a PIN block past the command's end")
        return nil
      }
      var block = Array(apdu[start..<start + blockBytes])
      switch kind {
      case 0, 2:
        // Binary: one digit's value a byte; ASCII: its character.
        let bytes =
          kind == 0
          ? digits.map { UInt8($0) } : digits.map { UInt8(0x30 + $0) }
        guard bytes.count <= blockBytes else {
          noteProtocolError("a PIN longer than its block")
          return nil
        }
        let at = right ? blockBytes - bytes.count : 0
        block.replaceSubrange(at..<at + bytes.count, with: bytes)
      default:
        // BCD: the block is nibbles; the digits fill them packed two a
        // byte, justified in the block, and what they leave is the
        // padding the template had.
        var nibbles: [UInt8] = []
        for byte in block { nibbles += [byte >> 4, byte & 0xf] }
        guard digits.count <= nibbles.count else {
          noteProtocolError("a PIN longer than its block")
          return nil
        }
        let at = right ? nibbles.count - digits.count : 0
        for (offset, digit) in digits.enumerated() { nibbles[at + offset] = UInt8(digit) }
        block = (0..<blockBytes).map { nibbles[2 * $0] << 4 | nibbles[2 * $0 + 1] }
      }
      apdu.replaceSubrange(start..<start + blockBytes, with: block)
      // The PIN's length as the count of its digits, most significant
      // bit first, as many bits as the structure gives it. The position
      // counts in its units from the insertion offset (CCID 1.1
      // section 8.2.2.4), after the PIN conversion.
      if lengthBits > 0 {
        let lengthPosition = Int(lengthFormat & 0xf)
        let bits = lengthFormat & 0x10 != 0 ? lengthPosition * 8 : lengthPosition
        let base = (dataAt + insertion) * 8 + bits
        for bit in 0..<lengthBits {
          let value = (digits.count >> (lengthBits - 1 - bit)) & 1
          let at = base + bit
          let byteAt = at / 8
          guard byteAt < apdu.count else {
            noteProtocolError("a PIN length past the command's end")
            return nil
          }
          let mask: UInt8 = 0x80 >> UInt8(at % 8)
          if value != 0 {
            apdu[byteAt] |= mask
          } else {
            apdu[byteAt] &= ~mask
          }
        }
      }
    }
    return apdu
  }

  /// The next piece of the slot's response APDU.
  private func deliver(_ slot: Int, _ sequence: UInt8, first: Bool) {
    let room = Int(options.maxMessageBytes) - 10
    let part = Array(slots[slot].outgoing.prefix(room))
    slots[slot].outgoing.removeFirst(part.count)
    let more = !slots[slot].outgoing.isEmpty
    // bChainParameter: 0 the whole response, 1 its beginning, 2 its end,
    // 3 a piece between.
    let chain: UInt8 = first ? (more ? 1 : 0) : (more ? 3 : 2)
    succeed(0x80, slot, sequence, last: chain, part)
  }
}
