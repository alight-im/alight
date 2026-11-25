import FuzzCore
import TVMM

/// Malformed-input harness for tvmm's virtual TPM (Tarwin sections 24.2 and
/// 25.2, decision VM-023): `VirtualTPM`, which executes the guest's command
/// buffers, and `VirtualTPMFIFO`, the locality-zero TIS window the guest
/// writes them through. The guest is hostile and the TPM is what measured
/// boot, the protected slot object and the anti-rollback counter of a VM
/// rest on, so a command the guest invents must never move a PCR anywhere
/// but forward, read or write an index without its authorization, or get
/// bytes the host's entropy service did not supply.
///
/// The harness is the guest and the host's entropy service. Every command
/// goes to a `VirtualTPM` whose response is judged by `TpmReference`, a
/// model written from the TPM 2.0 Library specification, and after every
/// command the whole guest-visible state is read from a copy of the device
/// and held to the model. In the transport mode the same commands also go
/// through a `VirtualTPMFIFO` register by register, judged by a model of
/// the FIFO interface's states (PC Client Platform TPM Profile, FIFO
/// interface): what comes out of the window is what the judged TPM answered.
///
/// Input layout: byte 0 shapes the machine, then a script of operations,
/// one byte each (operation in the low four bits, a defect in the high
/// four) followed by its fields.
public enum TvmmTpmFuzz: FuzzTarget {
  public static let name = "tvmm-tpm"
  public static let surface = "tvmm-hostile-guest-tpm"
  public static let maximumInputBytes = 192
  public static let failureVocabulary = [
    "sound-configuration-refused", "response-malformed", "sound-command-refused",
    "malformed-command-performed", "startup-without-reset", "resume-without-saved-state",
    "command-before-startup", "locality-pcr-extended", "pcr-extended-with-password",
    "random-without-entropy", "nv-read-unauthorized", "nv-write-unauthorized",
    "locked-index-read", "unwritten-index-read", "locked-index-written", "nv-range-exceeded",
    "nv-buffer-limit-exceeded", "nv-write-rule-broken", "unsupported-command-performed",
    "unsupported-command-other-error", "advertised-command-missing",
    "unadvertised-command-performed", "entropy-taken-without-cause", "success-tag-differs",
    "response-differs", "pcr-read-malformed", "pcr-read-beyond-digest-list",
    "pcr-read-selection-differs", "pcr-value-differs", "pcr-counter-differs",
    "random-longer-than-asked", "random-beyond-digest", "random-short",
    "random-not-from-entropy", "capability-malformed", "capability-beyond-count",
    "capability-unordered", "capability-more-data-differs", "pcr-state-differs",
    "nv-public-differs", "nv-state-differs", "fifo-access-differs", "fifo-status-differs",
    "fifo-command-not-executed", "fifo-incomplete-command-executed",
    "fifo-aborted-bytes-kept", "fifo-response-differs", "fifo-command-bytes-lost",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    guard let session = TpmSession(shape: bytes.u8()) else {
      var refused = FuzzEvaluation(outcome: "refused")
      refused.fail("sound-configuration-refused")
      return refused
    }
    var operations = 0
    while bytes.remaining > 0, operations < 64, !session.lost {
      operations += 1
      session.step(&bytes)
    }
    return session.evaluation
  }
}

/// The host's entropy service: a stream both TPMs of a session are given
/// alike, which the script can make fail, run short or run long.
final class TpmEntropy: VirtualTPMEntropySource {
  /// 0 sound, 1 nothing, 2 a byte short, 3 a byte long.
  let fault: UInt8
  var requests: [Int] = []
  var bytes: [UInt8] = []
  private var state: UInt32 = 0x9e37_79b9

  init(fault: UInt8) { self.fault = fault }

  func randomBytes(_ count: Int) -> [UInt8]? {
    requests.append(count)
    if fault == 1 { return nil }
    let length = max(0, fault == 2 ? count - 1 : fault == 3 ? count + 1 : count)
    var out: [UInt8] = []
    out.reserveCapacity(length)
    for _ in 0..<length {
      state = state &* 1_664_525 &+ 1_013_904_223
      out.append(UInt8(truncatingIfNeeded: state >> 24))
    }
    bytes += out
    return out
  }
}

/// The FIFO interface as the guest may rely on it.
struct TpmTransportModel {
  enum Phase { case idle, ready, completion }
  var active = false
  var phase = Phase.idle
  var input: [UInt8] = []
  /// The response being read; nil when the device answered a command the
  /// model could not hold to anything (its size field was not a size).
  var output: [UInt8]?
  var outputAt = 0
  /// The guest aborted a command part way; none of its bytes may be part
  /// of the next.
  var aborted = false

  var declared: Int? {
    guard input.count >= 10 else { return nil }
    return Int(tpmField(input, 2, 4) ?? 0)
  }
  var complete: Bool {
    guard let declared else { return false }
    return declared >= 10 && declared <= 4096 && input.count == declared
  }
  /// The header's size is one no command has.
  var unsized: Bool {
    guard let declared else { return false }
    return declared < 10 || declared > 4096
  }
  mutating func drop() {
    phase = .idle
    input = []
    output = nil
    outputAt = 0
  }
}

final class TpmSession {
  static let slotIndex: UInt32 = 0x0150_5401
  static let counterIndex: UInt32 = 0x0150_5402
  /// The indexes a command can name: the six of the machine, one that does
  /// not exist and the owner hierarchy.
  static let handles: [UInt32] = [
    slotIndex, counterIndex, 0x0100_0010, 0x0100_0011, 0x0100_0012, 0x0100_0013, 0x0100_0099,
    0x4000_0001,
  ]
  static let sizes: [UInt16] = [0, 1, 8, 16, 32, 1024, 1025, 2048]
  static let offsets: [UInt16] = [0, 1, 8, 15, 16, 1024, 2047, 0xffff]
  static let capabilities: [UInt32] = [0, 2, 5, 6, 1, 3, 0x100, 0xffff_ffff]
  static let properties: [UInt32] = [0, 0xb, 0x100, 0x11f, 0x12f, 0x134, 0x182, 0xffff_ffff]
  static let counts: [UInt32] = [0, 1, 2, 8, 64, 0x7fff_ffff, 0x8000_0000, 0xffff_ffff]
  static let registers: [UInt16] = [
    0x00, 0x01, 0x08, 0x14, 0x18, 0x19, 0x1a, 0x1b, 0x24, 0x25, 0xf00, 0xf04, 0xfff, 0x1000,
    0x1018, 0xffff,
  ]

  var tpm: VirtualTPM
  var fifo: VirtualTPMFIFO?
  let entropy: TpmEntropy
  var model: TpmReference
  var transport = TpmTransportModel()
  var evaluation = FuzzEvaluation(outcome: "ran")
  /// How a built command goes through the window: 0 whole, 1 without GO,
  /// 2 with half the response read, 3 with none read, 4 without asking for
  /// commandReady, 5 without asking for the locality, 6 ending with
  /// commandReady, 7 ending with the locality given up.
  var delivery: UInt8 = 0
  /// The window left what the model can follow; the session ends.
  var lost = false

  /// Shape: bit 0 the transport mode, bits 1 and 2 the entropy fault, bit
  /// 3 a platform authorization, bit 4 an authorization on the slot
  /// object, bit 5 the platform index already written.
  init?(shape: UInt8) {
    let platform: [UInt8] = shape & 8 != 0 ? Array("plat".utf8) : []
    typealias I = TpmIndexModel
    let created = I.platformCreate | I.noDa
    let indexes = [
      // The protected slot object and the anti-rollback counter as
      // decisions BO-012 and BO-054 provision them.
      TpmIndexModel(
        handle: Self.slotIndex, attributes: 0x6204_1004,
        data: (0..<16).map { UInt8($0) &* 7 &+ 1 },
        authorization: shape & 16 != 0 ? Array("slot".utf8) : []),
      TpmIndexModel(
        handle: Self.counterIndex,
        attributes: created | I.written | I.authRead | I.ppWrite | I.counter,
        data: [0, 0, 0, 0, 0, 0, 0, 41], authorization: []),
      // Read and written by the platform alone; never written unless the
      // shape says so.
      TpmIndexModel(
        handle: 0x0100_0010,
        attributes: I.ppRead | I.ppWrite | (shape & 32 != 0 ? I.written : 0),
        data: [UInt8](repeating: 0xff, count: 32), authorization: Array("secret".utf8)),
      // Larger than one buffer.
      TpmIndexModel(
        handle: 0x0100_0011, attributes: I.authRead | I.authWrite | I.written,
        data: (0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ $0 >> 8) },
        authorization: Array("k".utf8)),
      TpmIndexModel(
        handle: 0x0100_0012, attributes: I.authRead | I.authWrite | I.written | I.readLocked,
        data: [8, 7, 6, 5, 4, 3, 2, 1], authorization: []),
      TpmIndexModel(
        handle: 0x0100_0013, attributes: I.authRead | I.authWrite | I.written | I.writeLocked,
        data: [1, 2, 3, 4, 5, 6, 7, 8], authorization: []),
    ]
    func device(_ entropy: TpmEntropy) -> VirtualTPM? {
      var provisioned: [VirtualTPMNVIndex] = []
      for index in indexes {
        guard
          let made = VirtualTPMNVIndex(
            index: index.handle, attributes: index.attributes, data: index.data,
            authorization: index.authorization)
        else { return nil }
        provisioned.append(made)
      }
      return VirtualTPM(entropy: entropy, platformAuthorization: platform, indexes: provisioned)
    }
    let fault = (shape >> 1) & 3
    entropy = TpmEntropy(fault: fault)
    guard let tpm = device(entropy) else { return nil }
    self.tpm = tpm
    if shape & 1 != 0 {
      guard let behind = device(TpmEntropy(fault: fault)) else { return nil }
      fifo = VirtualTPMFIFO(tpm: behind)
      evaluation.edge("mode:window")
    }
    model = TpmReference(indexes: indexes, platformAuthorization: platform)
    var started = tpm
    _ = started.execute(TpmCommand.startup(0).bytes)
    model.learn { command in
      var copy = started
      return copy.execute(command)
    }
  }

  // MARK: Commands

  /// Runs one command on the judged TPM.
  @discardableResult
  func execute(_ command: [UInt8]) -> [UInt8] {
    let requests = entropy.requests.count
    let supplied = entropy.bytes.count
    let response = tpm.execute(command)
    let use = TpmEntropyUse(
      faulty: entropy.fault != 0, requests: Array(entropy.requests[requests...]),
      bytes: Array(entropy.bytes[supplied...]))
    let device = tpm
    let probe: ([UInt8]) -> [UInt8] = { command in
      var copy = device
      return copy.execute(command)
    }
    model.judge(command, response, entropy: use, probe: probe, &evaluation)
    let asked = entropy.requests.count
    model.audit(probe, &evaluation)
    // Looking at the device costs the host nothing.
    evaluation.require(entropy.requests.count == asked, "entropy-taken-without-cause")
    return response
  }

  /// Sends a command the way the session's mode has it.
  func send(_ command: [UInt8]) {
    guard fifo != nil else {
      execute(command)
      return
    }
    if !transport.active, delivery != 5 { write(0x00, 0x02) }
    if delivery != 4 {
      // As a driver does: ask for commandReady until the TPM shows it.
      write(0x18, 0x40)
      if !lost, transport.phase != .ready { write(0x18, 0x40) }
    }
    for (index, byte) in command.enumerated() where !lost {
      write(0x24, byte, check: index == command.count - 1)
    }
    guard delivery != 1, !lost else { return }
    write(0x18, 0x20)
    guard transport.phase == .completion, let output = transport.output, !lost else { return }
    let wanted = delivery == 2 ? output.count / 2 : delivery == 3 ? 0 : output.count
    for _ in 0..<wanted where !lost { read(0x24) }
    if !lost { status() }
    if delivery == 6, !lost { write(0x18, 0x40) }
    if delivery == 7, !lost { write(0x00, 0x20) }
  }

  /// A defect put into a command built in parts.
  func spoil(_ command: inout TpmCommand, _ defect: UInt8) {
    switch defect {
    case 1:
      if command.parameters.isEmpty {
        if !command.handles.isEmpty { command.handles.removeLast() }
      } else {
        command.parameters.removeLast()
      }
    case 2: command.parameters.append(0)
    case 3: command.sizeSkew = 1
    case 4: command.tag = command.tag == TpmCode.sessions ? TpmCode.noSessions : TpmCode.sessions
    case 5: command.tag = 0x00c4
    case 6: reauthorize(&command) { TpmCommand.session($0 + [0x78]) }
    case 7: reauthorize(&command) { TpmCommand.session($0, nonce: [1, 2]) }
    case 8: reauthorize(&command) { TpmCommand.session($0, attributes: 0x21) }
    case 9: reauthorize(&command) { TpmCommand.session($0) + TpmCommand.session([]) }
    case 10: if command.authorization != nil { command.authorizationSize = 0x1000 }
    case 11: reauthorize(&command) { TpmCommand.session($0 + [0]) }
    case 12: reauthorize(&command) { TpmCommand.session($0, handle: 0x0200_0000) }
    case 13:
      if command.handles.count == 2 {
        command.handles[0] =
          command.handles[0] == TpmCode.platform ? command.handles[1] : TpmCode.platform
      }
    case 14:
      if let authorization = command.authorization {
        command.authorizationSize = UInt32(authorization.count - 1)
      }
    case 15: reauthorize(&command) { _ in TpmCommand.session(Array("secret".utf8)) }
    default: break
    }
  }

  private func reauthorize(_ command: inout TpmCommand, _ make: ([UInt8]) -> [UInt8]) {
    guard let authorization = command.authorization, authorization.count >= 9 else { return }
    command.authorization = make(Array(authorization[9...]))
  }

  /// Who the command says it is and with what password. Mode 0: whoever
  /// may (the index's own authorization where the index takes one, else
  /// the platform's); 1: the platform; 2: the index with no password; 3:
  /// the owner.
  private func credentials(_ handle: UInt32, mode: UInt8, write: Bool) -> (UInt32, [UInt8]) {
    let index = model.indexes.first { $0.handle == handle }
    switch mode {
    case 0:
      if let index, !index.has(write ? TpmIndexModel.authWrite : TpmIndexModel.authRead) {
        return (TpmCode.platform, model.platformAuthorization)
      }
      return (handle, index?.authorization ?? [])
    case 1: return (TpmCode.platform, model.platformAuthorization)
    case 2: return (handle, [])
    default: return (0x4000_0001, [])
    }
  }

  func step(_ bytes: inout FuzzBytes) {
    let head = bytes.u8()
    let defect = head >> 4
    var command: TpmCommand
    switch head & 15 {
    case 0:
      // Bytes as they are; the defect's low bit makes the size field true.
      let length = Int(bytes.u8() & 63)
      var raw = bytes.take(length)
      if defect & 1 != 0, raw.count >= 6 {
        for index in 0..<4 { raw[2 + index] = index == 3 ? UInt8(raw.count) : 0 }
      }
      send(raw)
      return
    case 1: command = .startup([0, 1, 2, 0x100][Int(bytes.u8() & 3)])
    case 2: command = .shutdown([0, 1, 2, 0x100][Int(bytes.u8() & 3)])
    case 3: command = .selfTest([0, 1, 2, 255][Int(bytes.u8() & 3)])
    case 4:
      let pcr = UInt32(bytes.u8() & 31)
      let form = bytes.u8()
      let digest = (0..<32).map { UInt8(truncatingIfNeeded: $0) &+ (form >> 2) }
      switch form & 3 {
      case 0: command = .extend(pcr, digests: [(TpmCode.sha256, digest)])
      case 1: command = .extend(pcr, digests: [])
      case 2: command = .extend(pcr, digests: [(TpmCode.sha256, digest), (TpmCode.sha256, digest)])
      default: command = .extend(pcr, digests: [(0x0004, Array(digest[..<20]))])
      }
    case 5:
      let form = bytes.u8()
      let select = bytes.take(3)
      switch form & 3 {
      case 0: command = .pcrRead(select)
      case 1: command = .pcrRead([], count: 0)
      case 2: command = .pcrRead(select, algorithm: 0x000c)
      default: command = .pcrRead(select + [form >> 2])
      }
    case 6: command = .random(bytes.u16())
    case 7:
      let which = bytes.u8()
      let from = bytes.u8()
      command = .capability(
        Self.capabilities[Int(which & 7)], Self.properties[Int(from & 7)] &+ UInt32(from >> 3),
        Self.counts[Int(which >> 3 & 7)])
    case 8: command = .nvReadPublic(Self.handles[Int(bytes.u8() & 7)])
    case 9:
      let who = bytes.u8()
      let range = bytes.u8()
      let handle = Self.handles[Int(who & 7)]
      let (authority, password) = credentials(handle, mode: who >> 3 & 3, write: false)
      command = .nvRead(
        handle, authority: authority, password: password, size: Self.sizes[Int(range & 7)],
        offset: Self.offsets[Int(range >> 3 & 7)])
    case 10:
      let who = bytes.u8()
      let range = bytes.u8()
      let fill = bytes.u8()
      let handle = Self.handles[Int(who & 7)]
      let (authority, password) = credentials(handle, mode: who >> 3 & 3, write: true)
      let size = Int(Self.sizes[Int(range & 7)])
      command = .nvWrite(
        handle, authority: authority, password: password,
        data: (0..<size).map { UInt8(truncatingIfNeeded: $0) ^ fill },
        offset: Self.offsets[Int(range >> 3 & 7)])
    case 11:
      let who = bytes.u8()
      let handle = Self.handles[Int(who & 7)]
      let (authority, password) = credentials(handle, mode: who >> 3 & 3, write: true)
      command = .nvIncrement(handle, authority: authority, password: password)
    case 12:
      // One access to the window.
      let what = bytes.u8()
      guard fifo != nil else { return }
      switch what & 7 {
      case 0: write(0x00, 0x02)
      case 1: write(0x00, 0x20)
      case 2: write(0x18, 0x40)
      case 3: write(0x18, 0x20)
      case 4: status()
      case 5: for _ in 0...(what >> 3) where !lost { read(0x24) }
      case 6: write(Self.registers[Int(what >> 3 & 15)], bytes.u8())
      default:
        fifo?.detachTransport()
        transport.active = false
        transport.drop()
        transport.aborted = false
        evaluation.edge("window:detached")
      }
      return
    case 13:
      // Bytes into the window, however far the command has come.
      let data = bytes.take(Int(defect))
      guard fifo != nil else { return }
      for (index, byte) in data.enumerated() where !lost {
        write(0x24, byte, check: index == data.count - 1)
      }
      return
    case 14:
      let register = Self.registers[Int(bytes.u8() & 15)]
      guard fifo != nil else { return }
      read(register)
      return
    default:
      delivery = defect & 7
      return
    }
    spoil(&command, defect)
    send(command.bytes)
  }

  // MARK: The window

  private func stale(_ failure: String) {
    evaluation.fail(transport.aborted ? "fifo-aborted-bytes-kept" : failure)
    lost = true
  }

  /// The status register against the model's state (the valid, commandReady,
  /// dataAvail and Expect bits and the burst count); returns the register.
  @discardableResult
  func status() -> UInt32 {
    guard var window = fifo else { return 0 }
    var value: UInt32 = 0
    for index in 0..<3 { value |= UInt32(window.readByte(0x18 + UInt16(index))) << (8 * UInt32(index)) }
    let access = window.readByte(0x00)
    fifo = window
    evaluation.require(
      access & 0x80 != 0 && (access & 0x20 != 0) == transport.active, "fifo-access-differs")
    guard transport.active, !lost else { return value }
    let ready = value & 0x40 != 0
    let available = value & 0x10 != 0
    let expecting = value & 0x08 != 0
    var sound = value & 0x80 != 0
    switch transport.phase {
    case .idle:
      sound = sound && !ready && !available
    case .ready:
      sound = sound && !available
      if transport.input.isEmpty {
        sound = sound && ready
      } else if !transport.unsized {
        if sound, transport.complete, expecting, !transport.aborted {
          // Every byte of the command was written and the TPM still waits.
          evaluation.fail("fifo-command-bytes-lost")
          lost = true
          return value
        }
        sound = sound && expecting == !transport.complete
        if !transport.complete { sound = sound && value >> 8 & 0xffff != 0 }
      }
    case .completion:
      if let output = transport.output {
        sound = sound && available == (transport.outputAt < output.count) && !ready
        if available { sound = sound && value >> 8 & 0xffff != 0 }
      }
    }
    if !sound { stale("fifo-status-differs") }
    return value
  }

  func read(_ register: UInt16) {
    guard var window = fifo else { return }
    let value = window.readByte(register)
    fifo = window
    if register == 0x24, transport.active, transport.phase == .completion {
      if let output = transport.output {
        if transport.outputAt < output.count {
          if value != output[transport.outputAt] { stale("fifo-response-differs") }
          transport.outputAt += 1
          // A response that is the command's, to its end: nothing of an
          // aborted command was in it.
          if transport.outputAt == output.count { transport.aborted = false }
          evaluation.edge(transport.outputAt == output.count ? "window:read-all" : "window:read")
        }
      } else if status() & 0x10 == 0 {
        transport.output = []
      }
      return
    }
    // Reading anything else changes nothing.
    status()
  }

  func write(_ register: UInt16, _ value: UInt8, check: Bool = true) {
    guard var window = fifo else { return }
    // The session's copy is let go while the device is written, so the
    // bytes it holds are not copied for every byte added.
    fifo = nil
    window.writeByte(register, value)
    fifo = window
    switch register {
    case 0x00:
      if value & 0x20 != 0, transport.active {
        if transport.phase != .idle { evaluation.edge("window:relinquished-busy") }
        transport.active = false
        transport.drop()
        transport.aborted = false
      }
      if value & 0x02 != 0 {
        if value & 0x20 != 0 {
          // Giving the locality up and asking for it in one write: the
          // device says which it did.
          var look = window
          transport.active = look.readByte(0x00) & 0x20 != 0
        } else {
          transport.active = true
        }
      }
    case 0x18:
      guard transport.active else { break }
      if value & 0x40 != 0 {
        switch transport.phase {
        case .idle:
          transport.phase = .ready
        case .ready where transport.input.isEmpty:
          break
        default:
          // commandReady while a command is being received or answered
          // aborts it; the TPM goes idle or straight to ready.
          if transport.phase == .ready {
            transport.aborted = true
            evaluation.edge("window:aborted-reception")
          } else {
            transport.aborted = false
            evaluation.edge("window:aborted-completion")
          }
          transport.drop()
          var look = window
          if look.readByte(0x18) & 0x40 != 0 { transport.phase = .ready }
        }
      }
      if value & 0x20 != 0, transport.phase == .ready {
        var look = window
        let answered = look.readByte(0x18) & 0x10 != 0
        if transport.complete {
          let response = execute(transport.input)
          transport.drop()
          transport.phase = .completion
          transport.output = response
          if !answered { stale("fifo-command-not-executed") }
          evaluation.edge("window:executed")
        } else if answered {
          if transport.unsized {
            transport.drop()
            transport.phase = .completion
            evaluation.edge("window:unsized-answered")
          } else {
            stale("fifo-incomplete-command-executed")
          }
        } else {
          evaluation.edge("window:go-ignored")
        }
      }
    case 0x24:
      if transport.active, transport.phase == .ready, !transport.complete,
        transport.input.count < 4096
      {
        transport.input.append(value)
      }
    default:
      break
    }
    if check, !lost { status() }
  }
}
