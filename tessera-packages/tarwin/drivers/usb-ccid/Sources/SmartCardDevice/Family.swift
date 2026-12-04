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

  public init(vendor: UInt32, product: UInt32, slots: UInt8, extendedLengths: Bool) {
    self.vendor = vendor
    self.product = product
    self.slots = slots
    self.extendedLengths = extendedLengths
  }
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
  /// The response to the last `transmit`, once; nil when there is none.
  func takeResponse(slot: UInt8) -> Result<[UInt8]?, DriverError>
  /// Gives up the exchange under way. Whether the card carried the
  /// command out is not known, so the card is left without power.
  func cancel(slot: UInt8) -> Result<Void, DriverError>
}

public enum SmartCardFamily: DeviceKitFamilyType {
  public static let familyName = "SmartCard"
  public typealias Implementation = any SmartCardReaderEndpoint
  public typealias Client = any SmartCardReaderEndpoint
}
