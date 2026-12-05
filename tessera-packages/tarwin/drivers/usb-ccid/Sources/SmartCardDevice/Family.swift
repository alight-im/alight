// The `SmartCard` family (DeviceKit.md section 14.4): smart-card readers,
// for the security service. A driver registers one endpoint on the node of
// a reader; the reader's slots are numbered from zero. What is sent to a
// card, and which cards are trusted, is the security service's; the
// endpoint carries command and response APDUs (ISO/IEC 7816-4) and says
// which card is there.

import TarwinDeviceKit

/// The transmission protocol the card and the reader speak (ISO/IEC
/// 7816-3). The client sends APDUs either way.
public enum SmartCardProtocol: UInt8, Equatable, Sendable {
  case t0 = 0
  case t1 = 1
}

/// What is in a slot.
public enum SmartCardPresence: Equatable, Sendable {
  case empty
  /// A card without power: it answers nothing until `powerOn`.
  case present
  /// A card that answered its reset with `atr` and takes APDUs.
  case powered(atr: [UInt8], protocol: SmartCardProtocol)
}

/// Why an operation on a slot ended without what was asked.
public enum SmartCardFailure: Equatable, Sendable {
  /// The card left the slot, or another one took its place.
  case cardRemoved
  /// The card did not answer.
  case cardMute
  /// The card answered against the rules of its protocol.
  case cardProtocol
  /// Neither reader nor driver can do this with this card.
  case unsupported
  /// The reader refused, with its own code for why (for USB readers the
  /// bError of CCID 1.1 section 6.2.6).
  case reader(code: UInt8)
  /// The reader did not carry the command as its bus says it must.
  case transport
  /// `cancel` ended the exchange. The card is without power.
  case cancelled
  /// Nobody finished entering the PIN before the reader's own timeout.
  case pinTimeout
  /// The user cancelled the PIN entry on the reader.
  case pinCancelled
}

public enum SmartCardActivity: Equatable, Sendable {
  case idle
  case poweringOn
  case poweringOff
  /// An APDU is with the card and its response has not arrived.
  case exchanging
}

public struct SmartCardSlotState: Equatable, Sendable {
  public var presence: SmartCardPresence
  public var activity: SmartCardActivity
  /// How many cards were put into the slot since the endpoint was
  /// registered. A client that remembers the number knows whether the
  /// card it spoke to is still the one there.
  public var insertions: UInt64
  /// How the last operation ended when it failed; nil after one that did
  /// what was asked and before the first.
  public var failure: SmartCardFailure?
  /// A response APDU waits for `takeResponse`.
  public var responseWaiting: Bool

  public init(
    presence: SmartCardPresence, activity: SmartCardActivity = .idle, insertions: UInt64 = 0,
    failure: SmartCardFailure? = nil, responseWaiting: Bool = false
  ) {
    self.presence = presence
    self.activity = activity
    self.insertions = insertions
    self.failure = failure
    self.responseWaiting = responseWaiting
  }
}

/// What a reader is, fixed from the moment it is registered.
public struct SmartCardReaderDescription: Equatable, Sendable {
  /// The reader as its bus names it.
  public var vendor: UInt32
  public var product: UInt32
  public var slots: UInt8
  /// Whether command and response APDUs may have the extended lengths of
  /// ISO/IEC 7816-4 (more than 255 bytes of command data, more than 256
  /// of response), when the card's protocol carries them.
  public var extendedLengths: Bool
  /// The reader has a keypad on which a PIN is entered for verification
  /// (`enterPIN` with `.verify`): the PIN never reaches the host.
  public var pinVerification: Bool
  /// The reader's keypad carries PIN modification (`enterPIN` with
  /// `.modify`).
  public var pinModification: Bool

  public init(
    vendor: UInt32, product: UInt32, slots: UInt8, extendedLengths: Bool,
    pinVerification: Bool = false, pinModification: Bool = false
  ) {
    self.vendor = vendor
    self.product = product
    self.slots = slots
    self.extendedLengths = extendedLengths
    self.pinVerification = pinVerification
    self.pinModification = pinModification
  }
}

// MARK: PIN entry on the reader

/// How the reader turns the entered digits into PIN bytes.
public enum SmartCardPINFormat: Equatable, Sendable {
  /// One digit in one byte, as its value.
  case binary
  /// Two digits in one byte, packed from the high nibble.
  case bcd
  /// One digit in one byte, as its ASCII character.
  case ascii
}

/// What ends a PIN entry on the reader.
public struct SmartCardPINValidation: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  /// Entering the most digits allowed finishes the entry.
  public static let maxSizeReached = SmartCardPINValidation(rawValue: 1)
  /// A validation key on the keypad finishes it.
  public static let validationKey = SmartCardPINValidation(rawValue: 2)
  /// The reader's timeout finishing it is accepted as an entry.
  public static let timeout = SmartCardPINValidation(rawValue: 4)
}

/// What the reader shows on its own display while the PIN is entered.
public enum SmartCardPINMessages: Equatable, Sendable {
  /// Nothing is shown.
  case none
  /// The reader's own default messages.
  case `default`
  /// Messages of the reader's table, by index: one for a verification,
  /// up to three for a modification (current PIN, new PIN, confirmation).
  case indices([UInt8])
}

/// How the PIN is laid out in the command APDU, and how the entry is
/// validated. The positions and sizes are those of the PIN data
/// structures smart card readers take (the bmFormatString,
/// bmPINBlockString and bmPINLengthFormat of CCID 1.1, in semantic form).
public struct SmartCardPINFormatting: Equatable, Sendable {
  public var format = SmartCardPINFormat.bcd
  /// Where the PIN block begins in the data that follows the command's
  /// Lc, in system units of `positionInBytes`; at most fifteen.
  public var position = 0
  /// Positions count in bytes; in bits when false.
  public var positionInBytes = true
  /// The digits are right-justified in their block; left when false.
  /// What the digits do not cover keeps the bytes the APDU was sent with
  /// (the padding).
  public var rightJustified = false
  /// Bytes of the PIN block; at most fifteen.
  public var blockBytes = 0
  /// Bits of the PIN length inserted in the APDU (at most fifteen), or
  /// zero when the length is not inserted. The inserted value is the
  /// count of digits entered.
  public var lengthBits = 0
  /// Where the PIN length is inserted, in system units of
  /// `lengthPositionInBytes` from the PIN's insertion offset (the start
  /// of the command's data for a verification).
  public var lengthPosition = 0
  public var lengthPositionInBytes = false
  public init() {}
}

/// A PIN verification on the reader's keypad. `apdu` is the VERIFY
/// command APDU with the padding in place of the PIN; the reader prompts
/// for the PIN, formats it into the command as `formatting` says and
/// sends it to the card. The response APDU is taken with `takeResponse`
/// as after a `transmit`.
public struct SmartCardPINVerification: Equatable, Sendable {
  public var apdu: [UInt8] = []
  public var formatting = SmartCardPINFormatting()
  /// The fewest and the most digits the user has to enter.
  public var minimumDigits: UInt8 = 4
  public var maximumDigits: UInt8 = 8
  public var validation: SmartCardPINValidation = [.maxSizeReached, .validationKey]
  public var messages: SmartCardPINMessages = .default
  /// The language of the reader's messages, as a USB LANGID.
  public var language: UInt16 = 0x0409
  /// Seconds the reader waits for the entry; zero is its own default.
  public var timeoutSeconds: UInt8 = 0
  public init() {}
}

/// A PIN modification on the reader's keypad (ISO/IEC 7816 CHANGE
/// REFERENCE DATA or RESET RETRY COUNTER, INS 0x24). `apdu` carries both
/// PIN blocks with their padding: the current PIN's block begins
/// `insertionOffsetOld` bytes into the data after Lc, the new one's
/// `insertionOffsetNew`. `confirmation` asks for the new PIN twice and
/// `currentPIN` has the user enter the current PIN; one that is not
/// entered is left as the padding, as the cards that take only the new
/// PIN want it.
public struct SmartCardPINModification: Equatable, Sendable {
  public var apdu: [UInt8] = []
  public var formatting = SmartCardPINFormatting()
  public var insertionOffsetOld: UInt8 = 0
  public var insertionOffsetNew: UInt8 = 0
  public var minimumDigits: UInt8 = 4
  public var maximumDigits: UInt8 = 8
  /// The user enters the new PIN twice.
  public var confirmation = false
  /// The user enters the current PIN; without it the command carries the
  /// new PIN only.
  public var currentPIN = true
  public var validation: SmartCardPINValidation = [.maxSizeReached, .validationKey]
  public var messages: SmartCardPINMessages = .default
  public var language: UInt16 = 0x0409
  public var timeoutSeconds: UInt8 = 0
  public init() {}
}

public enum SmartCardPINOperation: Equatable, Sendable {
  case verify(SmartCardPINVerification)
  case modify(SmartCardPINModification)
}

/// One reader as the security service holds it. Nothing here waits for the
/// card: a call says what is to happen and `state` says how far it is; the
/// driver tells its client when a slot's state moved. A slot does one
/// thing at a time: a call made while its activity is not `idle` is
/// refused, except `cancel`.
public protocol SmartCardReaderEndpoint: Sendable {
  var description: SmartCardReaderDescription { get }
  func state(slot: UInt8) -> Result<SmartCardSlotState, DriverError>
  /// Gives the card power and resets it; a card that has power is reset.
  /// The slot becomes `powered` with the card's answer, or stays without
  /// power and says why in `failure`.
  func powerOn(slot: UInt8) -> Result<Void, DriverError>
  func powerOff(slot: UInt8) -> Result<Void, DriverError>
  /// Sends a command APDU to the powered card. Its response APDU (data
  /// and the two status bytes) is taken with `takeResponse` once the
  /// activity is `idle` again; a response not taken is dropped.
  func transmit(slot: UInt8, apdu: [UInt8]) -> Result<Void, DriverError>
  /// The response to the last `transmit` or `enterPIN`, once; nil when
  /// there is none.
  func takeResponse(slot: UInt8) -> Result<[UInt8]?, DriverError>
  /// Has the user enter a PIN on the reader's own keypad and sends the
  /// command it formats to the card; the PIN never reaches the host.
  /// The exchange is an `exchanging` activity like `transmit`: its
  /// response APDU is taken with `takeResponse` and `cancel` gives it
  /// up. Refused when the description does not carry the operation.
  func enterPIN(slot: UInt8, operation: SmartCardPINOperation) -> Result<Void, DriverError>
  /// Gives up the exchange under way. Whether the card carried the
  /// command out is not known, so the card is left without power.
  func cancel(slot: UInt8) -> Result<Void, DriverError>
}

public enum SmartCardFamily: DeviceKitFamilyType {
  public static let familyName = "SmartCard"
  public typealias Implementation = any SmartCardReaderEndpoint
  public typealias Client = any SmartCardReaderEndpoint
}
