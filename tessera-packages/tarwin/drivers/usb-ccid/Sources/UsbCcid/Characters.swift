// The card protocols spoken character by character, for readers of the
// character exchange level: the reader clocks out what the host gives it
// and hands back what the card answered, knowing no protocol itself, so
// the procedure bytes of T=0 and the framing of T=1 are the host's work
// here (ISO/IEC 7816-3 sections 10 and 11). One `UsbCcidCharacterExchange`
// is one step of the protocol: for T=0 one command and the answer it
// assembles, for T=1 one block and the block that answers it, for a
// protocol parameter selection the offer and its echo.
//
// The driver runs the exchange as a pump: `takeOutgoing` hands the
// characters the next reader command carries — empty when the host only
// clocks the card's answer out — and the answer's characters are fed
// back with `accept`. Because the reader answers a command only after
// clocking its characters out, whatever the card says always belongs to
// the phase the host reached when those characters left, and the half
// duplex of the card's contact is kept without any further bookkeeping.

/// How the exchange's characters are counted.
public enum UsbCcidCharacterFraming: Equatable, Sendable {
  /// T=0: procedure bytes steer the transfer; the answer's length is
  /// what they say it is as the characters arrive.
  case t0
  /// T=1: a block whose third byte counts its information field; the
  /// frame ends in `check` bytes of redundancy.
  case block(check: Int)
  /// A fixed number of characters: a protocol parameter selection is
  /// answered with its own echo.
  case fixed(Int)
}

public struct UsbCcidCharacterExchange: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    /// The header is being clocked out; the next card character is a
    /// procedure byte.
    case procedure
    /// Data characters of the command are being clocked out.
    case sendingData
    /// The card is sending data characters.
    case receivingData
    /// The next character is the first status byte.
    case statusOne
    /// The next character is the second status byte.
    case statusTwo
    /// T=1 and selection: response characters are being collected.
    case receiving
    /// The response is whole.
    case done
    /// A character broke the protocol's rules.
    case broken
  }

  public let framing: UsbCcidCharacterFraming
  public private(set) var phase: Phase
  /// Characters of the answer assembled so far: for T=0 the data the
  /// card sent and the status bytes, the procedure bytes left out.
  public private(set) var response: [UInt8] = []
  /// Host characters not yet put on the wire, in order.
  private var outgoing: [UInt8]
  /// The command's data bytes, which wait for the procedure byte that
  /// allows them on the wire.
  private var held: [UInt8] = []
  /// The command's INS, which the procedure byte echoes or complements,
  /// and its P3, which counts what the card sends.
  private let ins: UInt8
  private let p3: UInt8
  /// T=0 data characters still to come from the card in this run of
  /// the transfer, and in the transfer as a whole: a procedure byte
  /// ends one run, never the transfer, whose count is the command's
  /// P3 however many runs it is taken in.
  private var remaining = 0
  private var receptionLeft = 0
  /// What P3 counted, set when the transfer's first procedure byte
  /// arrives.
  private var dataLeft = 0
  /// Whether the transfer is byte at a time under the complement
  /// procedure byte.
  private var single = false
  /// The first status byte once it is in.
  private var status: UInt8 = 0
  /// NULL procedure bytes the card has spun with in this step.
  private var nulls = 0
  /// Data the command carries, which decides who transmits once the
  /// procedure byte gives the turn.
  private let commandSendsData: Bool

  /// One protocol step at the characters. `bytes` is what the host
  /// sends: for `.t0` the whole command (header, length byte and any
  /// data), of which only the five header bytes go on the wire first;
  /// for `.block` the whole block; for `.fixed` the whole offer.
  public init(_ framing: UsbCcidCharacterFraming, bytes: [UInt8]) {
    self.framing = framing
    ins = bytes.count >= 2 ? bytes[1] : 0
    switch framing {
    case .t0:
      p3 = bytes.count >= 5 ? bytes[4] : 0
      commandSendsData = bytes.count > 5
      outgoing = Array(bytes.prefix(5))
      held = Array(bytes.dropFirst(5))
      phase = .procedure
    case .block, .fixed:
      p3 = 0
      commandSendsData = false
      outgoing = bytes
      phase = .receiving
    }
  }

  /// Whether the step is over, one way or the other.
  public var finished: Bool { phase == .done || phase == .broken }

  /// The characters the next reader command carries, empty when the
  /// host sends nothing and the reader only clocks the card's answer
  /// out.
  public mutating func takeOutgoing() -> [UInt8] {
    let bytes = outgoing
    outgoing = []
    return bytes
  }

  /// Feeds the characters of one answer from the reader. Characters
  /// the card sends while the host still holds the wire break the
  /// protocol, as does a procedure byte the rules do not name.
  public mutating func accept(_ characters: [UInt8]) {
    for byte in characters {
      if finished { return }
      accept(byte)
      if finished { return }
    }
  }

  private mutating func accept(_ byte: UInt8) {
    // The wire is half duplex: while characters of the host's are still
    // leaving, the card's turn has not begun and anything arriving is
    // noise on the contact. Once they are gone the answer's characters
    // belong to the phase the host is in, the reader having answered
    // only after clocking out what it was given.
    guard outgoing.isEmpty else {
      phase = .broken
      return
    }
    if phase == .sendingData {
      // The command's data has all left. A byte-at-a-time transfer
      // waits for the next procedure byte after each; a whole one goes
      // on to the status, which NULL bytes may still precede.
      phase = single ? .procedure : .statusOne
    }
    switch phase {
    case .procedure:
      if byte == 0x60 {
        // NULL: the card asks for nothing but time. A card that asks
        // forever is not one the exchange can wait for: nothing in the
        // protocol ends its turn, so a run of them beyond any patience
        // the command could need is the card broken, not busy.
        nulls += 1
        if nulls > 1024 { phase = .broken }
        return
      }
      if byte == ins || byte == ins ^ 0xff {
        single = byte == ins ^ 0xff
        if commandSendsData {
          guard !held.isEmpty else {
            phase = .broken
            return
          }
          if single {
            outgoing = [held.removeFirst()]
          } else {
            outgoing = held
            held = []
          }
          phase = .sendingData
        } else {
          if receptionLeft == 0, dataLeft == 0 {
            // The first procedure byte of the transfer: P3 counts what
            // the card sends in all, zero meaning 256.
            dataLeft = p3 == 0 ? 256 : Int(p3)
            receptionLeft = dataLeft
          }
          remaining = single ? 1 : receptionLeft
          if remaining == 0 {
            // The transfer is empty or already done; the status
            // follows.
            phase = .statusOne
          } else {
            phase = .receivingData
          }
        }
        return
      }
      if byte & 0xf0 == 0x60 || byte & 0xf0 == 0x90 {
        // A first status byte, ending the transfer before any data:
        // the card refused, names the length it has or says how much
        // more there is. INS bytes of 0x6x and 0x9x are no command's
        // (ISO/IEC 7816-4), so the byte cannot be an echo.
        status = byte
        phase = .statusTwo
        return
      }
      phase = .broken
    case .sendingData:
      // The card keeps silent while the host's data leaves; a
      // character here can only mean the wire is broken.
      phase = .broken
    case .receivingData:
      response.append(byte)
      remaining -= 1
      receptionLeft -= 1
      guard remaining == 0 else { return }
      if receptionLeft > 0 {
        // The run is over, not the transfer: the next procedure byte
        // says how it goes on.
        phase = .procedure
      } else {
        phase = .statusOne
      }
    case .statusOne:
      if byte == 0x60 {
        // NULL buys the card time before its status, as before the
        // transfer, with the same bound.
        nulls += 1
        if nulls > 1024 { phase = .broken }
        return
      }
      status = byte
      phase = .statusTwo
    case .statusTwo:
      response += [status, byte]
      phase = .done
    case .receiving:
      response.append(byte)
      switch framing {
      case .block(let check):
        guard response.count >= 3 else { return }
        if response.count == 3 + Int(response[2]) + check { phase = .done }
      case .fixed(let count):
        if response.count == count { phase = .done }
      case .t0:
        phase = .broken
      }
    case .done, .broken:
      return
    }
  }
}
