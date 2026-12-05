import SmartCardDevice
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver

// The USB CCID class driver (DeviceKit.md section 14.4, `SmartCard`). It
// holds a `UsbDevice` session on one CCID interface and carries the
// family's operations to the reader's slots: powering a card and reading
// its answer to reset, setting the reader to the card's protocol where
// the reader does not do so itself, and exchanging APDUs, at whichever
// level the reader works: whole APDUs, or the commands of T=0 and the
// blocks of T=1 where the reader leaves the protocol to the host.
//
// Nothing here waits. Every CCID command is a bulk transfer on the
// session's ring and every step continues from the reader's answer. One
// command is with the reader at a time, whichever slot it is for; the
// slots take turns. A reader that does not answer is waited for only so
// long (`UsbCcidService.wait`, `deadlinePassed()`).

public struct UsbCcidConfiguration: Equatable, Sendable {
  /// The longest CCID message sent or taken; the reader's own limit when
  /// that is less.
  public var messageBytes = 65_556
  /// The longest response APDU kept for the client.
  public var responseBytes = 65_538
  /// How long the reader has to answer a command, or to say that the card
  /// asked for more time, before the command is given up.
  public var responseMilliseconds: UInt32 = 5000
  /// How often a card may ask for more time within one command.
  public var extensionLimit = 4096
  /// How often a reader without an interrupt endpoint is asked what is
  /// in its slots.
  public var pollMilliseconds: UInt32 = 1000
  /// How often a T=1 block is asked for again before the card is
  /// resynchronized, and how often that is tried.
  public var retryLimit = 3
  /// How many commands in a row the reader may fail to carry before the
  /// driver gives the function up.
  public var failureLimit = 3
  /// How long a PIN entry is waited for before it is given up: entering
  /// a PIN is as slow as its user. The reader's own timeout is usually
  /// shorter and ends the entry with `pinTimeout`, which is not a
  /// failure of the reader.
  public var pinMilliseconds: UInt32 = 90_000
  public init() {}
}

public enum UsbCcidEvent: Equatable, Sendable {
  /// Every slot's content is known and the reader takes operations.
  case ready
  /// The driver gave up on the function; `service()` does nothing more.
  case failed(DriverError)
  case removed
}

public struct UsbCcidService: Sendable {
  public var events: [UsbCcidEvent] = []
  /// Requests were put on the USB ring while the host had declared itself
  /// idle there: tell it (`UsbDeviceEndpoint.requestsWaiting`).
  public var notifyHost = false
  /// A slot's state moved.
  public var notifyClient = false
  /// Call `deadlinePassed()` after this many milliseconds, not sooner. A
  /// later wait replaces an earlier one.
  public var wait: UInt32?
  public init() {}
}

public struct UsbCcidCounters: Equatable, Sendable {
  /// Commands the reader answered.
  public var commands: UInt64 = 0
  /// Commands given up: no answer in time, or a transfer that failed.
  public var commandsLost: UInt64 = 0
  /// Messages from the reader that answered nothing asked.
  public var strays: UInt64 = 0
  /// T=1 blocks asked for again.
  public var blockRetries: UInt64 = 0
  /// Hardware errors the reader reported.
  public var hardwareErrors: UInt64 = 0
  public init() {}
}

public final class UsbCcidDriver {
  public enum State: Equatable, Sendable { case idle, starting, ready, suspended, failed, removed }

  /// The driver's entry for its package manifest (DeviceKit.md A.1): a
  /// generic class driver matching smart card interfaces, which a
  /// vendor's driver outranks.
  public static let manifestEntry = DriverManifestEntry(
    name: "UsbCcid", executable: "UsbCcid.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("usb.interfaceClass", .scalar(.u64(UInt64(UsbCcidFunction.interfaceClass))))],
        score: 400)!
    ],
    familiesOffered: [SmartCardFamily.familyName],
    familiesUsed: [UsbDeviceFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  public let function: UsbCcidFunction
  public let configuration: UsbCcidConfiguration
  public private(set) var state = State.idle
  public private(set) var counters = UsbCcidCounters()
  /// Bytes of the longest message, header and data.
  public let messageBytes: Int

  /// How large the session's transfer region has to be for `function`.
  public static func regionBytes(function: UsbCcidFunction, configuration: UsbCcidConfiguration)
    -> Int
  {
    let layout = Layout(function, configuration)
    return layout.interrupt + layout.interruptBytes
  }

  private struct Layout {
    let message: Int
    let input: Int
    let inputBytes: Int
    let interrupt: Int
    let interruptBytes: Int
    init(_ function: UsbCcidFunction, _ configuration: UsbCcidConfiguration) {
      message = max(0, min(function.maxMessageBytes, configuration.messageBytes))
      func up(_ value: Int, _ unit: Int) -> Int { (value + unit - 1) / unit * unit }
      input = up(message, 64)
      // Whole packets, so that no packet the reader sends overruns.
      inputBytes = up(message, max(1, Int(function.bulkIn.maxPacketBytes)))
      interrupt = up(input + inputBytes, 64)
      interruptBytes = Int(function.interruptIn?.maxPacketBytes ?? 0)
    }
  }
  private let layout: Layout

  private var client: UsbDeviceRingClient
  private let region: UsbTransferRegion

  // MARK: The session's ring

  private enum Tag: UInt64 {
    case output = 1, input, interrupt, abort, clearHalt, cancel, setInterface
  }
  private enum Request {
    case transfer(UInt8, offset: UInt32, length: UInt32, Tag)
    case control(UsbSetup, Tag)
    case clearHalt(UInt8)
    case cancel(UInt8)
    case setInterface(UInt8)
  }
  /// Requests the ring had no room for, in order.
  private var outbox: [Request] = []
  private var outboxHead = 0

  // MARK: The command with the reader

  private struct Flight {
    var slot: Int
    var sequence: UInt8
    /// The command only asks what is in the slot.
    var housekeeping = false
    /// The command is PC_to_RDR_Abort.
    var abort = false
    /// The command is a PIN entry, waited for as long as its user is slow.
    var pin = false
    var extensions = 0
    var strays = 0
  }
  private var flight: Flight?
  /// The wire step running on a character-level reader: the protocol's
  /// characters the command with the reader is carrying. Set while one
  /// command's characters are being exchanged; the answer the step ends
  /// with is handed to the protocol's own handling as one message.
  private var pump: UsbCcidCharacterExchange?
  private var outputOnBus = false
  private var inputOnBus = false
  private var interruptOnBus = false
  /// Bytes of the reader's message that arrived so far.
  private var incoming: [UInt8] = []
  /// Endpoints whose halt is being cleared.
  private var recovering: Set<UInt8> = []
  private var selecting = false
  private var sequence: UInt8 = 0
  private var failures = 0
  private var interruptFailures = 0
  /// Slots are asked in turn, since the reader has no interrupt endpoint
  /// or its endpoint failed.
  private var polls: Bool
  private var pollArmed = false
  private var deadlineWanted = false
  private var cursor = 0

  /// The abort of the command with the reader (CCID 1.1 section 5.3.1):
  /// the class request, then the bulk message with the same number.
  private struct Abort {
    var slot: Int
    var sequence: UInt8
    var requested = false
  }
  private var abort: Abort?

  // MARK: The slots

  private enum Stage: Equatable {
    case powerOn
    case pps
    case parameters(asked: Bool)
    case fieldSize
    case powerOff
    case apdu
    case t0
    case t1
    case t1Aborted
    case resync
  }
  private struct Command {
    var kind: UsbCcidMessage.Kind
    var specific: (UInt8, UInt8, UInt8) = (0, 0, 0)
    var data: [UInt8] = []
  }
  /// The operation of a slot.
  private struct Work {
    var activity: SmartCardActivity
    var stage: Stage
    /// The next command for the reader, until it is sent.
    var pending: Command?
    /// What the operation ends with after the card's power is taken.
    var outcome: SmartCardFailure?
    // Power on.
    var voltages: [UInt8] = []
    var atr: [UInt8] = []
    var answer: SmartCardAnswerToReset?
    // Protocol negotiation: the selection offered to the card and the
    // protocol and speed it puts in force when the card takes it.
    var ppsRequest: [UInt8] = []
    var ppsProtocol: SmartCardProtocol = .t0
    var ppsSpeed: UInt8 = 0x11
    // Exchange.
    var apdu: [UInt8] = []
    /// The exchange is a PIN entry: its pieces go in Secure messages.
    var secure = false
    var command: SmartCardCommand?
    /// Bytes of the APDU the card has.
    var sent = 0
    /// Bytes of it in the block or piece under way.
    var piece = 0
    var acknowledged = true
    var sentSequence: UInt8 = 0
    var received: [UInt8] = []
    var repeated = false
    var rounds = 0
    var retries = 0
    var lastBlock: [UInt8] = []
  }
  /// What T=1 keeps between exchanges.
  private struct Link {
    var sendSequence: UInt8 = 0
    var receiveSequence: UInt8 = 0
    var fieldSize = 32
    var crc = false
  }
  private struct Slot {
    var known = false
    var presence = SmartCardPresence.empty
    var insertions: UInt64 = 0
    var failure: SmartCardFailure?
    var response: [UInt8]?
    var work: Work?
    var needsStatus = true
    /// The card the operation was for left the slot.
    var swapped = false
    var cancelWanted = false
    var link = Link()
  }
  private var slots: [Slot]

  /// Whether any slot has an operation under way.
  public var isOperating: Bool { slots.contains { $0.work != nil } }
  /// Whether a command is with the reader.
  public var isBusy: Bool { flight != nil || outputOnBus || inputOnBus }

  /// `client` and `region` are the driver's ends of a `UsbDevice` session
  /// whose scope holds the function's interface, the region at least
  /// `regionBytes(function:configuration:)` long. Nil for a configuration
  /// that does not fit the function.
  public init?(
    function: UsbCcidFunction, configuration: UsbCcidConfiguration = UsbCcidConfiguration(),
    client: consuming UsbDeviceRingClient, region: UsbTransferRegion
  ) {
    let layout = Layout(function, configuration)
    guard layout.message > UsbCcidMessage.headerBytes + 4,
      configuration.responseBytes >= 2, configuration.responseMilliseconds >= 1,
      configuration.pollMilliseconds >= 1, configuration.retryLimit >= 1,
      configuration.failureLimit >= 1, configuration.extensionLimit >= 0, function.slots <= 256,
      region.count >= layout.interrupt + layout.interruptBytes
    else { return nil }
    self.function = function
    self.configuration = configuration
    self.client = client
    self.region = region
    self.layout = layout
    messageBytes = layout.message
    polls = function.interruptIn == nil
    slots = .init(repeating: Slot(), count: function.slots)
  }

  /// Most bytes of data one message carries.
  private var dataBytes: Int { messageBytes - UsbCcidMessage.headerBytes }

  // MARK: Entry points

  /// Begins bringing the function up; `ready` follows from `service()`.
  public func start() -> UsbCcidService {
    var result = UsbCcidService()
    guard state == .idle else { return result }
    state = .starting
    if function.setting != 0 {
      selecting = true
      outbox.append(.setInterface(function.setting))
    }
    listen()
    advance(&result)
    finish(&result)
    return result
  }

  /// One turn: takes what the USB host completed and goes on from it.
  public func service() -> UsbCcidService {
    var result = UsbCcidService()
    guard state != .idle else { return result }
    flush(&result)
    while state != .failed, state != .removed {
      let (completion, step) = client.next()
      guard let completion else {
        if step != .wait { fail(.hardware(0, "the USB host's ring is broken"), &result) }
        break
      }
      handle(completion, &result)
    }
    advance(&result)
    finish(&result)
    return result
  }

  /// The time `UsbCcidService.wait` asked for has passed.
  public func deadlinePassed() -> UsbCcidService {
    var result = UsbCcidService()
    guard state == .starting || state == .ready else { return result }
    pollArmed = false
    if flight != nil {
      // The reader has the command and says nothing.
      if inputOnBus { outbox.append(.cancel(function.bulkIn.address)) }
      if outputOnBus { outbox.append(.cancel(function.bulkOut.address)) }
      lose(.transport, &result)
    } else if polls {
      for index in slots.indices where slots[index].known { slots[index].needsStatus = true }
    }
    advance(&result)
    finish(&result)
    return result
  }

  /// The device left the bus (its node is removed). A session with
  /// nothing on the bus is not told otherwise.
  public func deviceLeft() -> UsbCcidService {
    var result = UsbCcidService()
    guard state != .idle else { return result }
    fail(.deviceRemoved, &result)
    return result
  }

  /// Takes the function's transfers off the bus, as before the device is
  /// suspended. False, and nothing changes, while a slot has an operation
  /// under way.
  public func suspend(_ result: inout UsbCcidService) -> Bool {
    guard state == .ready, !isOperating, flight == nil else { return false }
    state = .suspended
    if let interrupt = function.interruptIn, interruptOnBus {
      outbox.append(.cancel(interrupt.address))
    }
    flush(&result)
    return true
  }

  /// Puts the transfers back after the device resumed and asks what is in
  /// the slots: a card may have lost its power or left meanwhile.
  public func resume() -> UsbCcidService {
    var result = UsbCcidService()
    guard state == .suspended else { return result }
    state = .ready
    for index in slots.indices { slots[index].needsStatus = true }
    pollArmed = false
    listen()
    advance(&result)
    finish(&result)
    return result
  }

  // MARK: SmartCard

  public func slotState(_ slot: UInt8) -> Result<SmartCardSlotState, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    case .idle, .starting: return .failure(.invalidRequest("the reader is not ready"))
    case .ready, .suspended: break
    }
    guard Int(slot) < slots.count else { return .failure(.invalidRequest("the reader has no such slot")) }
    let entry = slots[Int(slot)]
    return .success(
      SmartCardSlotState(
        presence: entry.presence, activity: entry.work?.activity ?? .idle,
        insertions: entry.insertions, failure: entry.failure,
        responseWaiting: entry.response != nil))
  }

  /// The slot when an operation may begin on it.
  private func free(_ slot: UInt8) -> Result<Int, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    case .idle, .starting: return .failure(.invalidRequest("the reader is not ready"))
    case .suspended: return .failure(.invalidRequest("the reader is suspended"))
    case .ready: break
    }
    guard Int(slot) < slots.count else { return .failure(.invalidRequest("the reader has no such slot")) }
    guard slots[Int(slot)].work == nil else {
      return .failure(.invalidRequest("the slot has an operation under way"))
    }
    return .success(Int(slot))
  }

  private func begin(_ index: Int, _ work: Work, _ result: inout UsbCcidService) {
    slots[index].work = work
    slots[index].failure = nil
    slots[index].response = nil
    slots[index].swapped = false
    slots[index].cancelWanted = false
    result.notifyClient = true
    advance(&result)
    finish(&result)
  }

  public func powerOn(slot: UInt8, _ result: inout UsbCcidService) -> Result<Void, DriverError> {
    let index: Int
    switch free(slot) {
    case .failure(let error): return .failure(error)
    case .success(let free): index = free
    }
    guard slots[index].presence != .empty else {
      return .failure(.invalidRequest("the slot is empty"))
    }
    var work = Work(activity: .poweringOn, stage: .powerOn)
    // A reader that chooses the voltage is told so; any other is given
    // the lowest first, which harms no card.
    work.voltages = function.selectsVoltage ? [0] : function.voltages
    work.pending = Command(kind: .powerOn, specific: (work.voltages.removeFirst(), 0, 0))
    begin(index, work, &result)
    return .success(())
  }

  public func powerOff(slot: UInt8, _ result: inout UsbCcidService) -> Result<Void, DriverError> {
    let index: Int
    switch free(slot) {
    case .failure(let error): return .failure(error)
    case .success(let free): index = free
    }
    guard slots[index].presence != .empty else {
      return .failure(.invalidRequest("the slot is empty"))
    }
    var work = Work(activity: .poweringOff, stage: .powerOff)
    work.pending = Command(kind: .powerOff)
    begin(index, work, &result)
    return .success(())
  }

  public func transmit(slot: UInt8, apdu: [UInt8], _ result: inout UsbCcidService)
    -> Result<Void, DriverError>
  {
    let index: Int
    switch free(slot) {
    case .failure(let error): return .failure(error)
    case .success(let free): index = free
    }
    guard case .powered(_, let link) = slots[index].presence else {
      return .failure(.invalidRequest("the slot has no powered card"))
    }
    guard let command = SmartCardCommand(apdu) else {
      return .failure(.invalidRequest("the bytes are no command APDU"))
    }
    var work = Work(activity: .exchanging, stage: .apdu)
    work.apdu = apdu
    work.command = command
    switch function.level {
    case .shortAPDU:
      guard !command.extended, apdu.count <= dataBytes else {
        return .failure(.unsupported("the reader takes no APDU that long"))
      }
      sendPiece(&work)
    case .extendedAPDU:
      sendPiece(&work)
    case .character, .tpdu:
      switch link {
      case .t0:
        // T=0 has one length byte each way; longer APDUs need the card's
        // ENVELOPE command, which is the client's to use.
        guard !command.extended, 5 + command.data.count <= dataBytes else {
          return .failure(.unsupported("T=0 carries no APDU that long"))
        }
        work.stage = .t0
        var unit = command.header
        if command.data.isEmpty {
          unit.append(UInt8(truncatingIfNeeded: command.expected ?? 0))
        } else {
          unit.append(UInt8(command.data.count))
          unit += command.data
        }
        work.pending = Command(kind: .transferBlock, data: unit)
      case .t1:
        work.stage = .t1
        sendInformation(&work, &slots[index].link)
      }
    }
    begin(index, work, &result)
    return .success(())
  }


  // MARK: PIN entry

  /// The bmFormatString, bmPINBlockString and bmPINLengthFormat bytes of
  /// a PIN data structure; nil when the formatting cannot be carried.
  private static func formattingBytes(_ formatting: SmartCardPINFormatting) -> [UInt8]? {
    guard formatting.position <= 15, formatting.blockBytes <= 15, formatting.lengthBits <= 15,
      formatting.lengthPosition <= 15
    else { return nil }
    let format: UInt8
    switch formatting.format {
    case .binary: format = 0
    case .bcd: format = 1
    case .ascii: format = 2
    }
    let formatByte =
      (formatting.positionInBytes ? 0x80 : 0) | UInt8(formatting.position << 3)
      | (formatting.rightJustified ? 4 : 0) | format
    let blockString = UInt8(formatting.lengthBits << 4) | UInt8(formatting.blockBytes)
    let lengthFormat =
      (formatting.lengthPositionInBytes ? 0x10 : 0) | UInt8(formatting.lengthPosition)
    return [formatByte, blockString, lengthFormat]
  }

  /// The messages of a PIN data structure: bNumberMessage, wLangId and
  /// the message indices; nil when the indices do not fit the operation.
  private static func messageBytes(_ messages: SmartCardPINMessages, language: UInt16, limit: Int)
    -> [UInt8]?
  {
    let languageBytes = [UInt8(language & 0xff), UInt8(language >> 8 & 0xff)]
    switch messages {
    case .none: return [0] + languageBytes + [0]
    case .default: return [0xff] + languageBytes + [0]
    case .indices(let indices):
      guard !indices.isEmpty, indices.count <= limit else { return nil }
      // bMsgIndex1 is always there; the second and third are present
      // when bNumberMessage reaches them (CCID 1.1 section 6.1.11.7).
      return [UInt8(indices.count)] + languageBytes + indices
    }
  }

  /// The abData of PC_to_RDR_Secure for `operation` (CCID 1.1 section
  /// 6.1.11.1); nil when the operation is not one the structure carries.
  static func secureData(_ operation: SmartCardPINOperation) -> [UInt8]? {
    switch operation {
    case .verify(let verification):
      guard SmartCardCommand(verification.apdu) != nil,
        verification.minimumDigits <= verification.maximumDigits,
        let formatting = formattingBytes(verification.formatting),
        let messages = messageBytes(verification.messages, language: verification.language, limit: 1)
      else { return nil }
      // bPINOperation 0, then the PIN verification data structure. The
      // digit limits are a little-endian word of (minimum << 8) |
      // maximum: the most digits go on the wire first.
      return [0, verification.timeoutSeconds] + formatting
        + [verification.maximumDigits, verification.minimumDigits, verification.validation.rawValue]
        + messages + [0, 0, 0] + verification.apdu
    case .modify(let modification):
      guard SmartCardCommand(modification.apdu) != nil,
        modification.minimumDigits <= modification.maximumDigits,
        let formatting = formattingBytes(modification.formatting),
        let messages = messageBytes(modification.messages, language: modification.language, limit: 3)
      else { return nil }
      let confirm: UInt8 =
        (modification.confirmation ? 1 : 0) | (modification.currentPIN ? 2 : 0)
      return [1, modification.timeoutSeconds] + formatting
        + [modification.insertionOffsetOld, modification.insertionOffsetNew]
        + [modification.maximumDigits, modification.minimumDigits, confirm,
          modification.validation.rawValue]
        + messages + [0, 0, 0] + modification.apdu
    }
  }

  /// Begins a PIN entry on the reader's keypad. The exchange is the
  /// slot's operation like a `transmit`: the response APDU is taken
  /// with `takeResponse` and `cancel` gives the entry up.
  public func enterPIN(slot: UInt8, operation: SmartCardPINOperation, _ result: inout UsbCcidService)
    -> Result<Void, DriverError>
  {
    let index: Int
    switch free(slot) {
    case .failure(let error): return .failure(error)
    case .success(let free): index = free
    }
    guard case .powered = slots[index].presence else {
      return .failure(.invalidRequest("the slot has no powered card"))
    }
    switch operation {
    case .verify:
      guard function.pinVerification else {
        return .failure(.unsupported("the reader has no PIN verification"))
      }
    case .modify:
      guard function.pinModification else {
        return .failure(.unsupported("the reader has no PIN modification"))
      }
    }
    guard let data = Self.secureData(operation) else {
      return .failure(.invalidRequest("the operation is not one the reader carries"))
    }
    var work = Work(activity: .exchanging, stage: .apdu)
    work.secure = true
    work.apdu = data
    switch function.level {
    case .extendedAPDU:
      sendPiece(&work)
    case .shortAPDU, .tpdu:
      // Readers below the extended level take the whole structure in
      // one message: their level parameter is always zero.
      guard data.count <= dataBytes else {
        return .failure(.unsupported("the reader takes no PIN structure that long"))
      }
      sendPiece(&work)
    case .character:
      return .failure(.unsupported("the reader carries no protocol"))
    }
    begin(index, work, &result)
    return .success(())
  }

  public func takeResponse(slot: UInt8) -> Result<[UInt8]?, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    case .idle, .starting: return .failure(.invalidRequest("the reader is not ready"))
    case .ready, .suspended: break
    }
    guard Int(slot) < slots.count else { return .failure(.invalidRequest("the reader has no such slot")) }
    let response = slots[Int(slot)].response
    slots[Int(slot)].response = nil
    return .success(response)
  }

  public func cancel(slot: UInt8, _ result: inout UsbCcidService) -> Result<Void, DriverError> {
    switch state {
    case .removed: return .failure(.deviceRemoved)
    case .failed: return .failure(.deviceNotResponding)
    case .ready: break
    default: return .failure(.invalidRequest("the reader is not ready"))
    }
    let index = Int(slot)
    guard index < slots.count else { return .failure(.invalidRequest("the reader has no such slot")) }
    guard let work = slots[index].work, work.activity == .exchanging else {
      return .failure(.invalidRequest("no exchange is under way"))
    }
    guard !slots[index].cancelWanted, work.stage != .powerOff else { return .success(()) }
    slots[index].cancelWanted = true
    if let flight, flight.slot == index, !flight.abort {
      // The reader has a command for the card: it is told to drop it.
      if abort == nil {
        let number = sequence
        sequence &+= 1
        abort = Abort(slot: index, sequence: number)
        outbox.append(
          .control(
            UsbSetup(
              requestType: 0x21, request: 1, value: UInt16(number) << 8 | UInt16(slot),
              index: UInt16(function.interface)), .abort))
      }
    } else if flight?.slot != index {
      // Nothing of the exchange is with the reader.
      slots[index].cancelWanted = false
      endWithoutPower(index, .cancelled)
    }
    advance(&result)
    finish(&result)
    return .success(())
  }

  // MARK: The ring

  private func flush(_ result: inout UsbCcidService) {
    guard state != .failed, state != .removed else { return }
    while outboxHead < outbox.count {
      let step: RingStep
      switch outbox[outboxHead] {
      case .transfer(let endpoint, let offset, let length, let tag):
        step = client.transfer(endpoint: endpoint, offset: offset, length: length, tag: tag.rawValue)
      case .control(let setup, let tag):
        step = client.control(setup, tag: tag.rawValue)
      case .clearHalt(let endpoint):
        step = client.clearHalt(
          endpoint: endpoint, tag: Tag.clearHalt.rawValue | UInt64(endpoint) << 8)
      case .cancel(let endpoint):
        step = client.cancel(endpoint: endpoint, tag: Tag.cancel.rawValue)
      case .setInterface(let alternate):
        step = client.setInterface(
          function.interface, alternate: alternate, tag: Tag.setInterface.rawValue)
      }
      switch step {
      case .transferred(let notify):
        outboxHead += 1
        result.notifyHost = result.notifyHost || notify
      case .wait:
        return
      default:
        fail(.hardware(0, "the USB host's ring is broken"), &result)
        return
      }
    }
    outbox.removeAll(keepingCapacity: true)
    outboxHead = 0
  }

  /// What every entry point ends with: requests leave, and the caller is
  /// told when to call again.
  private func finish(_ result: inout UsbCcidService) {
    flush(&result)
    guard state == .starting || state == .ready else { return }
    if flight != nil {
      if deadlineWanted {
        deadlineWanted = false
        pollArmed = false
        result.wait =
          flight?.pin == true ? configuration.pinMilliseconds : configuration.responseMilliseconds
      }
    } else if polls, state == .ready, !pollArmed {
      pollArmed = true
      result.wait = configuration.pollMilliseconds
    }
  }

  private func fail(_ error: DriverError, _ result: inout UsbCcidService) {
    guard state != .failed, state != .removed else { return }
    let removed = error == .deviceRemoved
    state = removed ? .removed : .failed
    result.events.append(removed ? .removed : .failed(error))
    for index in slots.indices where slots[index].work != nil {
      slots[index].work = nil
      slots[index].failure = removed ? .cardRemoved : .transport
    }
    flight = nil
    abort = nil
    pump = nil
    outbox = []
    outboxHead = 0
    result.notifyClient = true
  }

  /// Keeps a transfer waiting for what the reader tells by itself.
  private func listen() {
    guard let interrupt = function.interruptIn, !interruptOnBus, !polls,
      !recovering.contains(interrupt.address), state == .starting || state == .ready
    else { return }
    interruptOnBus = true
    outbox.append(
      .transfer(
        interrupt.address, offset: UInt32(layout.interrupt),
        length: UInt32(layout.interruptBytes), .interrupt))
  }

  private func receive() {
    inputOnBus = true
    outbox.append(
      .transfer(
        function.bulkIn.address, offset: UInt32(layout.input), length: UInt32(layout.inputBytes),
        .input))
  }

  /// Sends a command to the reader. The bus is free.
  private func send(
    _ command: Command, slot: Int, housekeeping: Bool = false, abort: UInt8? = nil,
    pin: Bool = false
  ) -> Bool
  {
    let number = abort ?? sequence
    if abort == nil { sequence &+= 1 }
    var data = command.data
    if function.level == .character, command.kind == .transferBlock, pump == nil {
      // The reader knows no protocol: the block's bytes are the
      // characters of the wire step the host runs, and only the first
      // of them go with this command. The step's stage says how the
      // answer's characters are counted: a selection is its echo, a
      // T=1 block is framed, and anything else is a T=0 command.
      let framing: UsbCcidCharacterFraming
      switch slots[slot].work?.stage {
      case .pps: framing = .fixed(data.count)
      case .fieldSize, .t1, .t1Aborted, .resync:
        framing = .block(check: slots[slot].link.crc ? 2 : 1)
      default: framing = .t0
      }
      var active = UsbCcidCharacterExchange(framing, bytes: data)
      data = active.takeOutgoing()
      pump = active
    }
    let message = UsbCcidMessage(
      kind: command.kind.rawValue, slot: UInt8(slot), sequence: number,
      specific: command.specific, data: data)
    let bytes = message.bytes
    guard bytes.count <= messageBytes, region.write(offset: 0, bytes) else { return false }
    outputOnBus = true
    outbox.append(
      .transfer(function.bulkOut.address, offset: 0, length: UInt32(bytes.count), .output))
    if !inputOnBus {
      incoming.removeAll(keepingCapacity: true)
      receive()
    }
    flight = Flight(
      slot: slot, sequence: number, housekeeping: housekeeping, abort: abort != nil, pin: pin)
    deadlineWanted = true
    return true
  }

  /// Gives the reader its next command, when it has none.
  private func advance(_ result: inout UsbCcidService) {
    guard state == .starting || state == .ready, !selecting else { return }
    if state == .starting, slots.allSatisfy(\.known) {
      state = .ready
      result.events.append(.ready)
      result.notifyClient = true
    }
    listen()
    guard !outputOnBus, recovering.isEmpty else { return }
    if let wanted = abort, wanted.requested {
      // The class request was taken: the bulk message that ends the
      // abort follows, and the reader answers that one on the transfer
      // that waited for the command's answer.
      abort = nil
      if flight?.slot == wanted.slot, flight?.abort == false {
        if !send(Command(kind: .abort), slot: wanted.slot, abort: wanted.sequence) {
          fail(.hardware(0, "the transfer region is too small"), &result)
        }
        return
      }
    }
    guard flight == nil, !inputOnBus else { return }
    for offset in 0..<slots.count {
      let index = (cursor + offset) % slots.count
      if let command = slots[index].work?.pending {
        let pin = slots[index].work?.secure == true
        slots[index].work?.pending = nil
        cursor = (index + 1) % slots.count
        if !send(command, slot: index, pin: pin) {
          fail(.hardware(0, "the transfer region is too small"), &result)
        }
        return
      }
    }
    for offset in 0..<slots.count {
      let index = (cursor + offset) % slots.count
      if slots[index].needsStatus, slots[index].work == nil {
        cursor = (index + 1) % slots.count
        if !send(Command(kind: .getSlotStatus), slot: index, housekeeping: true) {
          fail(.hardware(0, "the transfer region is too small"), &result)
        }
        return
      }
    }
  }

  // MARK: Completions

  private func handle(_ completion: UsbRingCompletion, _ result: inout UsbCcidService) {
    guard completion.operation != UsbRingOperation.wokeUp.rawValue else { return }
    if completion.status == .deviceRemoved {
      fail(.deviceRemoved, &result)
      return
    }
    guard let tag = Tag(rawValue: completion.tag & 0xff) else { return }
    switch tag {
    case .setInterface:
      selecting = false
      if completion.status != .completed { fail(.deviceNotResponding, &result) }
    case .cancel:
      break
    case .clearHalt:
      let endpoint = UInt8(completion.tag >> 8 & 0xff)
      recovering.remove(endpoint)
      if completion.status != .completed { fail(.deviceNotResponding, &result) }
    case .abort:
      guard abort != nil else { return }
      if completion.status == .completed {
        abort?.requested = true
      } else {
        // The reader has no abort: the exchange ends with the command
        // that is with it.
        abort = nil
      }
    case .output:
      outputOnBus = false
      if completion.status != .completed { troubled(function.bulkOut.address, completion, &result) }
    case .input:
      inputOnBus = false
      guard completion.status == .completed else {
        troubled(function.bulkIn.address, completion, &result)
        return
      }
      let count = min(Int(completion.transferred), layout.inputBytes)
      if count > 0, let bytes = region.read(offset: UInt32(layout.input), count: count) {
        incoming += bytes
      }
      guard flight != nil else {
        if count > 0 { counters.strays += 1 }
        incoming.removeAll(keepingCapacity: true)
        return
      }
      guard let length = UsbCcidMessage.length(of: incoming), incoming.count >= length else {
        // The message goes on in the next transfer.
        if incoming.count > layout.inputBytes + messageBytes { lose(.transport, &result) } else { receive() }
        return
      }
      let message = UsbCcidMessage(Array(incoming[..<length]))
      incoming.removeAll(keepingCapacity: true)
      if let message { answered(message, &result) } else { lose(.transport, &result) }
    case .interrupt:
      interruptOnBus = false
      notified(completion, &result)
    }
  }

  /// A bulk transfer failed.
  private func troubled(
    _ endpoint: UInt8, _ completion: UsbRingCompletion, _ result: inout UsbCcidService
  ) {
    if completion.status == .cancelled { return }
    if completion.status == .stalled, recovering.insert(endpoint).inserted {
      outbox.append(.clearHalt(endpoint))
    }
    // The other half of the command comes off the bus too.
    if endpoint == function.bulkOut.address, inputOnBus {
      outbox.append(.cancel(function.bulkIn.address))
    }
    lose(.transport, &result)
  }

  /// The command with the reader is given up.
  private func lose(_ failure: SmartCardFailure, _ result: inout UsbCcidService) {
    guard let lost = flight else { return }
    flight = nil
    abort = nil
    incoming.removeAll(keepingCapacity: true)
    if pump != nil, let work = slots[lost.slot].work, work.stage == .pps {
      // A card that answers no protocol selection has refused it, as
      // it may. On a reader of single characters nothing tells the two
      // apart — the reader carries the characters and cannot say the
      // card is mute — so the silence is taken as the refusal a reader
      // of protocol units would report, and the card is spoken to as
      // its reset left it.
      pump = nil
      let refusal = UsbCcidMessage(
        kind: UsbCcidMessage.Kind.dataBlock.rawValue, slot: UInt8(lost.slot),
        sequence: lost.sequence, specific: (0x40, 0xfe, 0))
      step(lost.slot, work, refusal, &result)
      return
    }
    pump = nil
    counters.commandsLost += 1
    failures += 1
    if failures >= configuration.failureLimit {
      fail(.deviceNotResponding, &result)
      return
    }
    if !lost.housekeeping, slots[lost.slot].work != nil { end(lost.slot, failure, &result) }
  }

  private func notified(_ completion: UsbRingCompletion, _ result: inout UsbCcidService) {
    guard let interrupt = function.interruptIn else { return }
    switch completion.status {
    case .completed:
      interruptFailures = 0
      let count = min(Int(completion.transferred), layout.interruptBytes)
      if count > 0, let bytes = region.read(offset: UInt32(layout.interrupt), count: count),
        let notification = UsbCcidNotification(bytes, slots: slots.count)
      {
        apply(notification, &result)
      }
    case .cancelled:
      return
    case .stalled:
      if recovering.insert(interrupt.address).inserted {
        outbox.append(.clearHalt(interrupt.address))
      }
      fallthrough
    default:
      interruptFailures += 1
      if interruptFailures >= configuration.failureLimit {
        // The reader is asked instead of listened to.
        polls = true
        for index in slots.indices { slots[index].needsStatus = true }
      }
    }
  }

  private func apply(_ notification: UsbCcidNotification, _ result: inout UsbCcidService) {
    switch notification {
    case .slotChange(let states):
      for (index, state) in states.enumerated() where slots[index].known {
        if !state.present {
          guard slots[index].presence != .empty else { continue }
          slots[index].presence = .empty
        } else if state.changed || slots[index].presence == .empty {
          // A card arrived, in an empty slot or in another's place. A
          // reader that calls a card changed that only sat there makes
          // it count as a new one, which costs its client a reset.
          slots[index].presence = .present
          slots[index].insertions += 1
        } else {
          continue
        }
        if slots[index].work != nil { slots[index].swapped = true }
        result.notifyClient = true
      }
    case .hardwareError(let slot, _):
      counters.hardwareErrors += 1
      // The reader took the card's power (an overcurrent).
      guard Int(slot) < slots.count, case .powered = slots[Int(slot)].presence else { return }
      slots[Int(slot)].presence = .present
      result.notifyClient = true
    }
  }

  /// What a reader's answer says of the slot's content.
  private func noteCard(_ index: Int, status: UInt8, _ result: inout UsbCcidService) {
    let before = slots[index].presence
    if !slots[index].known {
      slots[index].known = true
      slots[index].presence = status == 2 ? .empty : .present
      if status != 2 { slots[index].insertions += 1 }
      result.notifyClient = true
      return
    }
    switch status {
    case 2:
      slots[index].presence = .empty
    case 1:
      if before == .empty { slots[index].insertions += 1 }
      slots[index].presence = .present
    default:
      if before == .empty {
        slots[index].insertions += 1
        slots[index].presence = .present
      }
    }
    if slots[index].presence != before { result.notifyClient = true }
  }

  /// Why the reader did not do what the message answers; nil when it did.
  private func refusal(_ message: UsbCcidMessage) -> SmartCardFailure? {
    guard message.commandStatus != 0 else { return nil }
    if message.cardStatus == 2 { return .cardRemoved }
    switch message.error {
    case 0xfe: return .cardMute
    case 0xfd, 0xfc, 0xf8, 0xf7, 0xf4: return .cardProtocol
    case 0xf0: return .pinTimeout
    case 0xef: return .pinCancelled
    case 0xf6, 0xf5, 0x00: return .unsupported
    case 0xff: return .cancelled
    default: return .reader(code: message.error)
    }
  }

  /// The reader sent a whole message while a command was with it.
  private func answered(_ message: UsbCcidMessage, _ result: inout UsbCcidService) {
    guard var current = flight else { return }
    guard Int(message.slot) == current.slot, message.sequence == current.sequence else {
      // An answer to a command given up before.
      counters.strays += 1
      current.strays += 1
      flight = current
      if current.strays > 8 { lose(.transport, &result) } else { receive() }
      return
    }
    if message.commandStatus == 2 {
      // The card asked for more time; the answer follows.
      current.extensions += 1
      flight = current
      if current.extensions > configuration.extensionLimit {
        outbox.append(.cancel(function.bulkOut.address))
        lose(.cardMute, &result)
      } else {
        deadlineWanted = true
        receive()
      }
      return
    }
    flight = nil
    failures = 0
    counters.commands += 1
    let index = current.slot
    noteCard(index, status: message.cardStatus, &result)
    if current.housekeeping {
      slots[index].needsStatus = false
      return
    }
    guard let work = slots[index].work else { return }
    if current.abort {
      // The reader dropped the command; what the card did with it is
      // not known.
      slots[index].cancelWanted = false
      endWithoutPower(index, .cancelled)
      return
    }
    if work.stage != .powerOff {
      if slots[index].swapped || slots[index].presence == .empty {
        end(index, .cardRemoved, &result)
        return
      }
      if slots[index].cancelWanted {
        slots[index].cancelWanted = false
        endWithoutPower(index, .cancelled)
        return
      }
    }
    if pump != nil {
      continueCharacters(index, work, message, &result)
      return
    }
    step(index, work, message, &result)
  }

  /// One answer of a wire step on a character-level reader. The step's
  /// characters collect until the protocol's unit is whole — the T=0
  /// command's answer, the T=1 block, the selection's echo — which the
  /// protocol's own handling then takes as one message, as a reader
  /// that knows the protocol would have sent it. A command the reader
  /// failed ends the wire step with the failure, which the same
  /// handling takes as a failed block or command.
  private func continueCharacters(
    _ index: Int, _ work: Work, _ message: UsbCcidMessage, _ result: inout UsbCcidService
  ) {
    guard var active = pump else { return }
    if message.commandStatus != 0
      || message.kind != UsbCcidMessage.Kind.dataBlock.rawValue
    {
      pump = nil
      step(index, work, message, &result)
      return
    }
    active.accept(message.data)
    switch active.phase {
    case .broken:
      // The card spoke out of turn or against the protocol's rules.
      // T=0 has no error recovery to try, and a T=1 frame whose length
      // cannot be trusted leaves nothing to resynchronize against: the
      // exchange ends, the card keeps its power as for every answer
      // the protocol cannot use.
      pump = nil
      slots[index].work = work
      end(index, .cardProtocol, &result)
    case .done:
      pump = nil
      var whole = message
      whole.data = active.response
      step(index, work, whole, &result)
    default:
      // The step goes on: the next characters leave with the next
      // command, or the card's are clocked out with an empty one. What
      // leaves is drained before the pump keeps the state, or its half
      // duplex would count what was sent as still on the wire.
      let outgoing = active.takeOutgoing()
      pump = active
      slots[index].work = work
      if !send(Command(kind: .transferBlock, data: outgoing), slot: index) {
        fail(.hardware(0, "the transfer region is too small"), &result)
      }
    }
  }

  // MARK: Ending an operation

  private func end(_ index: Int, _ failure: SmartCardFailure?, _ result: inout UsbCcidService) {
    let swapped = slots[index].swapped
    let wasPowerOff = slots[index].work?.activity == .poweringOff
    slots[index].work = nil
    pump = nil
    slots[index].swapped = false
    slots[index].cancelWanted = false
    slots[index].failure = swapped && !wasPowerOff ? .cardRemoved : failure
    if slots[index].failure != nil { slots[index].response = nil }
    result.notifyClient = true
  }

  /// Takes the card's power and ends the operation with `failure`.
  private func endWithoutPower(_ index: Int, _ failure: SmartCardFailure) {
    pump = nil
    slots[index].work?.stage = .powerOff
    slots[index].work?.outcome = failure
    slots[index].work?.pending = Command(kind: .powerOff)
  }

  private func complete(_ index: Int, _ response: [UInt8], _ result: inout UsbCcidService) {
    guard response.count >= 2 else {
      end(index, .cardProtocol, &result)
      return
    }
    slots[index].response = response
    end(index, nil, &result)
  }

  // MARK: Steps

  /// What follows the choice of the card's protocol and speed. A reader
  /// that carries the protocol is put on them; a pipe of single
  /// characters has nothing to set, and the host speaks what was chosen
  /// itself, first telling a T=1 card how much it may take in one
  /// block, as a reader that does not negotiate the size would.
  private func selected(
    _ index: Int, _ work: Work, link: SmartCardProtocol, speed: UInt8,
    _ result: inout UsbCcidService
  ) {
    var work = work
    guard let answer = work.answer else { return }
    guard function.level == .character else {
      work.stage = .parameters(asked: false)
      work.pending = parametersCommand(answer, link: link, speed: speed)
      slots[index].work = work
      return
    }
    slots[index].link = Link(
      fieldSize: max(1, min(Int(answer.informationFieldSize), dataBytes - 5)),
      crc: answer.usesCRC)
    if link == .t1 {
      let wanted = min(function.maxIFSD, dataBytes - 5)
      if wanted > 32 {
        work.stage = .fieldSize
        work.retries = 0
        work.lastBlock = SmartCardBlock(.supervisory(1, response: false), [UInt8(wanted)])
          .bytes(crc: answer.usesCRC)
        work.pending = Command(kind: .transferBlock, data: work.lastBlock)
        slots[index].work = work
        return
      }
    }
    slots[index].presence = .powered(atr: work.atr, protocol: link)
    end(index, nil, &result)
  }

  /// The SetParameters command that puts the reader on the protocol and
  /// speed the card is spoken to with.
  private func parametersCommand(
    _ answer: SmartCardAnswerToReset, link: SmartCardProtocol, speed: UInt8
  ) -> Command {
    let convention: UInt8 = answer.inverseConvention ? 2 : 0
    var data: [UInt8]
    switch link {
    case .t0:
      data = [speed, convention, answer.guardTime, answer.waitingInteger, 0]
    case .t1:
      data = [
        speed, 0x10 | convention | (answer.usesCRC ? 1 : 0), answer.guardTime,
        answer.waitingIntegers, 0, answer.informationFieldSize, 0,
      ]
    }
    return Command(kind: .setParameters, specific: (link.rawValue, 0, 0), data: data)
  }

  private func step(
    _ index: Int, _ work: Work, _ message: UsbCcidMessage, _ result: inout UsbCcidService
  ) {
    var work = work
    let failure = refusal(message)
    let kind = UsbCcidMessage.Kind(rawValue: message.kind)
    switch work.stage {
    case .powerOn:
      if let failure {
        // A card that answers nothing at one voltage may at the next.
        if failure != .cardRemoved, !work.voltages.isEmpty {
          work.pending = Command(kind: .powerOn, specific: (work.voltages.removeFirst(), 0, 0))
          slots[index].work = work
        } else {
          end(index, failure, &result)
        }
        return
      }
      guard kind == .dataBlock, let answer = SmartCardAnswerToReset(message.data) else {
        slots[index].work = work
        endWithoutPower(index, .cardProtocol)
        return
      }
      work.atr = message.data
      work.answer = answer
      if function.level == .character {
        // The reader carries nothing of the card's protocol: there is
        // nothing to ask of it or set on it. What the reset left in
        // force — or what the card then takes — is spoken by the host
        // itself, character by character.
        guard let initial = answer.initialProtocol, function.protocols.contains(initial) else {
          slots[index].work = work
          endWithoutPower(index, .unsupported)
          return
        }
        if answer.specificMode == nil {
          var proposed = initial
          if answer.offered.contains(.t1), function.protocols.contains(.t1) { proposed = .t1 }
          if proposed != initial || answer.speed != 0x11 {
            var request: [UInt8] = [0xff, proposed.rawValue]
            if answer.speed != 0x11 {
              request[1] |= 0x10
              request.append(answer.speed)
            }
            request.append(request.reduce(0, ^))
            work.stage = .pps
            work.ppsRequest = request
            work.ppsProtocol = proposed
            work.ppsSpeed = answer.speed
            work.pending = Command(kind: .transferBlock, data: request)
            slots[index].work = work
            return
          }
        }
        selected(index, work, link: initial, speed: 0x11, &result)
        return
      }
      if function.level != .tpdu || function.configuresParameters || function.negotiatesParameters {
        // The reader set itself to the card; it says to what.
        work.stage = .parameters(asked: true)
        work.pending = Command(kind: .getParameters)
        slots[index].work = work
        return
      }
      guard let initial = answer.initialProtocol, function.protocols.contains(initial) else {
        slots[index].work = work
        endWithoutPower(index, .unsupported)
        return
      }
      // Protocol and speed are the ones in force after the reset: the
      // first protocol offered at the default speed, or what a card in
      // specific mode names.
      let speed = answer.specificMode.map { $0 & 0x10 == 0 } == true ? answer.speed : 0x11
      if answer.specificMode == nil {
        // A card in negotiable mode takes one protocol and parameters
        // selection (ISO/IEC 7816-3 section 9): T=1 where the card
        // offers it and the reader speaks it, at the fastest speed the
        // card's TA1 names, when either improves on what the reset left
        // in force. The reader carries the exchange's characters as it
        // does the protocol's own.
        var proposed = initial
        if answer.offered.contains(.t1), function.protocols.contains(.t1) { proposed = .t1 }
        if proposed != initial || answer.speed != 0x11 {
          var request: [UInt8] = [0xff, proposed.rawValue]
          if answer.speed != 0x11 {
            request[1] |= 0x10
            request.append(answer.speed)
          }
          request.append(request.reduce(0, ^))
          work.stage = .pps
          work.ppsRequest = request
          work.ppsProtocol = proposed
          work.ppsSpeed = answer.speed
          work.pending = Command(kind: .transferBlock, data: request)
          slots[index].work = work
          return
        }
      }
      selected(index, work, link: initial, speed: speed, &result)

    case .pps:
      guard let answer = work.answer else { return }
      if failure == .cardRemoved {
        end(index, failure, &result)
        return
      }
      // The card took the offer when it answered with the request's
      // echo. Any other outcome — the card is mute, the reader could
      // not carry the exchange, the echo is not the request — leaves
      // the card as the reset left it, and it is spoken to with that.
      let agreed = failure == nil && kind == .dataBlock && message.data == work.ppsRequest
      guard let initial = answer.initialProtocol, function.protocols.contains(initial) else {
        slots[index].work = work
        endWithoutPower(index, .unsupported)
        return
      }
      selected(
        index, work, link: agreed ? work.ppsProtocol : initial,
        speed: agreed ? work.ppsSpeed : 0x11, &result)

    case .parameters(let asked):
      guard let answer = work.answer else { return }
      var link: SmartCardProtocol?
      var fieldSize = Int(answer.informationFieldSize)
      var crc = answer.usesCRC
      if failure == nil, kind == .parameters {
        link = SmartCardProtocol(rawValue: message.specific.2)
        if link == .t1, message.data.count >= 7 {
          crc = message.data[1] & 1 != 0
          if (1...254).contains(message.data[5]) { fieldSize = Int(message.data[5]) }
        }
      } else if asked {
        // A reader that does not tell is taken to have done what the
        // answer to reset says without negotiation.
        link = answer.initialProtocol
      }
      guard let link, function.protocols.contains(link) else {
        slots[index].work = work
        endWithoutPower(index, failure ?? .unsupported)
        return
      }
      // A block and its frame fit one message.
      slots[index].link = Link(fieldSize: max(1, min(fieldSize, dataBytes - 5)), crc: crc)
      let wanted = min(function.maxIFSD, dataBytes - 5)
      if function.level == .tpdu, link == .t1, !function.negotiatesIFSD, wanted > 32 {
        work.stage = .fieldSize
        work.retries = 0
        work.lastBlock = SmartCardBlock(.supervisory(1, response: false), [UInt8(wanted)])
          .bytes(crc: crc)
        work.pending = Command(kind: .transferBlock, data: work.lastBlock)
        slots[index].work = work
        return
      }
      slots[index].presence = .powered(atr: work.atr, protocol: link)
      end(index, nil, &result)

    case .fieldSize:
      let crc = slots[index].link.crc
      if failure == nil, kind == .dataBlock, let block = SmartCardBlock(message.data, crc: crc),
        block.kind == .supervisory(1, response: true), block.information.count == 1
      {
        slots[index].presence = .powered(atr: work.atr, protocol: .t1)
        end(index, nil, &result)
        return
      }
      if failure == .cardRemoved {
        end(index, failure, &result)
        return
      }
      work.retries += 1
      counters.blockRetries += 1
      slots[index].work = work
      if work.retries >= configuration.retryLimit {
        // A card that does not answer the first block of its protocol
        // is not spoken to (ISO/IEC 7816-3 section 11.6.2.3).
        endWithoutPower(index, .cardMute)
      } else {
        slots[index].work?.pending = Command(kind: .transferBlock, data: work.lastBlock)
      }

    case .powerOff:
      if slots[index].presence != .empty { slots[index].presence = .present }
      end(index, work.outcome ?? failure, &result)

    case .apdu:
      if let failure {
        end(index, failure, &result)
        return
      }
      guard kind == .dataBlock else {
        end(index, .transport, &result)
        return
      }
      work.sent += work.piece
      work.piece = 0
      if work.sent < work.apdu.count {
        // The reader took a piece and waits for the next.
        guard message.specific.2 == 0x10, message.data.isEmpty else {
          end(index, .transport, &result)
          return
        }
        sendPiece(&work)
        slots[index].work = work
        return
      }
      work.received += message.data
      guard work.received.count <= configuration.responseBytes else {
        slots[index].work = work
        endWithoutPower(index, .cardProtocol)
        return
      }
      switch message.specific.2 {
      case 1 where function.level == .extendedAPDU, 3 where function.level == .extendedAPDU:
        // The response goes on: an empty block asks for the next piece.
        work.pending = Command(
          kind: work.secure ? .secure : .transferBlock, specific: (0, 0x10, 0))
        slots[index].work = work
      case 0, 2:
        complete(index, work.received, &result)
      default:
        end(index, .transport, &result)
      }

    case .t0:
      if let failure {
        end(index, failure, &result)
        return
      }
      guard kind == .dataBlock, message.data.count >= 2, let command = work.command else {
        end(index, .cardProtocol, &result)
        return
      }
      let first = message.data[message.data.count - 2]
      let second = message.data[message.data.count - 1]
      work.received += message.data.dropLast(2)
      guard work.received.count <= configuration.responseBytes else {
        slots[index].work = work
        endWithoutPower(index, .cardProtocol)
        return
      }
      let header = command.header
      if first == 0x6c, command.data.isEmpty, command.expected != nil, !work.repeated,
        work.received.isEmpty
      {
        // The card names the length it has: the command again with it.
        work.repeated = true
        work.pending = Command(kind: .transferBlock, data: header + [second])
        slots[index].work = work
        return
      }
      if first == 0x61, let expected = command.expected, work.received.count < expected,
        work.rounds < 1024
      {
        // The card has more: GET RESPONSE fetches it, in the command's
        // class, no more than the client asked for.
        let offered = second == 0 ? 256 : Int(second)
        let wanted = min(offered, expected - work.received.count)
        work.rounds += 1
        work.pending = Command(
          kind: .transferBlock,
          data: [header[0], 0xc0, 0, 0, UInt8(truncatingIfNeeded: wanted)])
        slots[index].work = work
        return
      }
      complete(index, work.received + [first, second], &result)

    case .t1:
      var link = slots[index].link
      defer { slots[index].link = link }
      if let failure {
        // A block the reader did not get whole is asked for again.
        switch failure {
        case .cardMute: repeatBlock(index, &work, link, error: 2)
        case .cardProtocol: repeatBlock(index, &work, link, error: 1)
        default: end(index, failure, &result)
        }
        return
      }
      guard kind == .dataBlock, let block = SmartCardBlock(message.data, crc: link.crc) else {
        repeatBlock(index, &work, link, error: 1)
        return
      }
      let more = work.sent + work.piece < work.apdu.count
      switch block.kind {
      case .information(let number, let follows):
        guard number == link.receiveSequence, !(more && !work.acknowledged) else {
          repeatBlock(index, &work, link, error: 2)
          return
        }
        work.retries = 0
        if !work.acknowledged {
          work.acknowledged = true
          work.sent += work.piece
          work.piece = 0
        }
        link.receiveSequence ^= 1
        work.received += block.information
        guard work.received.count <= configuration.responseBytes else {
          slots[index].work = work
          endWithoutPower(index, .cardProtocol)
          return
        }
        if follows {
          work.lastBlock = SmartCardBlock(.ready(sequence: link.receiveSequence, error: 0))
            .bytes(crc: link.crc)
          work.pending = Command(kind: .transferBlock, data: work.lastBlock)
          slots[index].work = work
        } else {
          complete(index, work.received, &result)
        }
      case .ready(let number, _):
        if !work.acknowledged, more, number != work.sentSequence {
          // The card has the block and wants the next.
          work.retries = 0
          work.sent += work.piece
          work.piece = 0
          sendInformation(&work, &link)
          slots[index].work = work
        } else if work.acknowledged || number == work.sentSequence {
          // The card wants what was sent last once more.
          work.retries += 1
          counters.blockRetries += 1
          if work.retries > configuration.retryLimit {
            resynchronize(index, &work, link)
          } else {
            work.pending = Command(kind: .transferBlock, data: work.lastBlock)
            slots[index].work = work
          }
        } else {
          repeatBlock(index, &work, link, error: 2)
        }
      case .supervisory(3, response: false) where block.information.count == 1:
        // The card asks for more time; the reader is told how much.
        let reply = SmartCardBlock(.supervisory(3, response: true), block.information)
        work.pending = Command(
          kind: .transferBlock, specific: (block.information[0], 0, 0),
          data: reply.bytes(crc: link.crc))
        slots[index].work = work
      case .supervisory(1, response: false)
      where block.information.count == 1 && (1...254).contains(block.information[0]):
        // The card changes how much it takes in one block.
        link.fieldSize = max(1, min(Int(block.information[0]), dataBytes - 5))
        let reply = SmartCardBlock(.supervisory(1, response: true), block.information)
        work.pending = Command(kind: .transferBlock, data: reply.bytes(crc: link.crc))
        slots[index].work = work
      case .supervisory(2, response: false):
        // The card gives the exchange up.
        let reply = SmartCardBlock(.supervisory(2, response: true), block.information)
        work.stage = .t1Aborted
        work.pending = Command(kind: .transferBlock, data: reply.bytes(crc: link.crc))
        slots[index].work = work
      default:
        repeatBlock(index, &work, link, error: 2)
      }

    case .t1Aborted:
      // Whatever the card says after its abort, the exchange is over and
      // the numbering starts anew with the card's reset.
      slots[index].work = work
      endWithoutPower(index, .cardProtocol)

    case .resync:
      let crc = slots[index].link.crc
      if failure == nil, kind == .dataBlock, let block = SmartCardBlock(message.data, crc: crc),
        block.kind == .supervisory(0, response: true)
      {
        // Both sides count from zero again; the APDU is not sent anew,
        // since the card may have carried it out.
        slots[index].link.sendSequence = 0
        slots[index].link.receiveSequence = 0
        end(index, .cardProtocol, &result)
        return
      }
      if failure == .cardRemoved {
        end(index, failure, &result)
        return
      }
      work.retries += 1
      slots[index].work = work
      if work.retries >= configuration.retryLimit {
        endWithoutPower(index, .cardMute)
      } else {
        slots[index].work?.pending = Command(kind: .transferBlock, data: work.lastBlock)
      }
    }
  }

  /// The next piece of the APDU for a reader that takes APDUs.
  private func sendPiece(_ work: inout Work) {
    let left = work.apdu.count - work.sent
    let count = min(left, dataBytes)
    // wLevelParameter: 0 the whole APDU, 1 its beginning, 2 its end,
    // 3 a piece between.
    let level: UInt8
    switch (work.sent == 0, count == left) {
    case (true, true): level = 0
    case (true, false): level = 1
    case (false, true): level = 2
    case (false, false): level = 3
    }
    work.piece = count
    work.pending = Command(
      kind: work.secure ? .secure : .transferBlock, specific: (0, level, 0),
      data: Array(work.apdu[work.sent..<work.sent + count]))
  }

  /// The next information block of the APDU.
  private func sendInformation(_ work: inout Work, _ link: inout Link) {
    let left = work.apdu.count - work.sent
    let count = min(left, link.fieldSize)
    let block = SmartCardBlock(
      .information(sequence: link.sendSequence, more: count < left),
      Array(work.apdu[work.sent..<work.sent + count]))
    work.sentSequence = link.sendSequence
    link.sendSequence ^= 1
    work.piece = count
    work.acknowledged = false
    work.lastBlock = block.bytes(crc: link.crc)
    work.pending = Command(kind: .transferBlock, data: work.lastBlock)
  }

  /// Tells the card that its block did not arrive as a block (ISO/IEC
  /// 7816-3 section 11.6.2.3, rule 7); after too many, resynchronizes.
  private func repeatBlock(_ index: Int, _ work: inout Work, _ link: Link, error: UInt8) {
    work.retries += 1
    counters.blockRetries += 1
    if work.retries > configuration.retryLimit {
      resynchronize(index, &work, link)
      return
    }
    let block = SmartCardBlock(.ready(sequence: link.receiveSequence, error: error))
    work.pending = Command(kind: .transferBlock, data: block.bytes(crc: link.crc))
    slots[index].work = work
  }

  private func resynchronize(_ index: Int, _ work: inout Work, _ link: Link) {
    work.stage = .resync
    work.retries = 0
    work.lastBlock = SmartCardBlock(.supervisory(0, response: false)).bytes(crc: link.crc)
    work.pending = Command(kind: .transferBlock, data: work.lastBlock)
    slots[index].work = work
  }
}
