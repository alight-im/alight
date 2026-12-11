/// The station MLME: scan, authentication, association and the WPA2 or
/// WPA3-personal key establishment as one explicit state machine.
///
/// Every transition is a pure decision over the current state, one input
/// and the composition's clock. The machine emits exact actions for the
/// hardware contract; it never touches the medium itself. Timeouts are
/// part of the machine, not of wall-clock hope: the composition advances
/// time by delivering the clock, and the machine declares expiry. No
/// state accepts a frame addressed to another station, a frame for the
/// wrong BSSID, or a frame whose proof does not cover its bytes.
public struct WiFiMLME {
  /// The hardware contract the machine drives. Transmit takes a complete
  /// frame body-ready headerless form: the hardware owns the physical
  /// convergence procedure, the frame check sequence and the airtime
  /// rules; the driver owns everything above the MAC header it composes.
  public enum Action: Equatable {
    /// Transmit these exact frame bytes.
    case transmit([UInt8])
    /// Tune to the operational channel of the selected network before
    /// association traffic. Scanning can end on a different channel, so
    /// authentication never relies on incidental radio state.
    case tune(WiFiChannel, maximumTransmitPowerdBm: Int?)
    /// Begin listening on one channel for scan evidence. The power ceiling
    /// is the regulatory evidence applying to that channel and must be
    /// enforced for any probe the machine emits beside the tune action.
    /// `scanAddress` is the randomized individual address the radio must
    /// accept while scanning when active probes are possible; nil means no
    /// randomized-address evidence exists and scanning is passive only.
    case scanChannel(
      WiFiChannel, maximumTransmitPowerdBm: Int?, dwellNs: UInt64, scanAddress: [UInt8]?)
    /// Install the pairwise temporal key and group key with the hardware;
    /// the exact moment is after message 3 verifies and before message 4
    /// is emitted, so no unprotected data can leak and no protected frame
    /// can arrive before its key exists.
    case installKeys(
      pairwise: [UInt8], group: [UInt8], groupIdentifier: UInt8,
      integrity: WiFiKeys.IntegrityKey?)
    /// The station is connected and the network interface may come up.
    case connected(associationID: UInt16)
    /// The attempt is over without a connection; the payload is the
    /// machine-readable reason.
    case failed(Failure)
    /// Replace only the group key, on a validated group key handshake
    /// rotation while connected.
    case installGroupKey(key: [UInt8], identifier: UInt8, integrity: WiFiKeys.IntegrityKey?)
    /// All keys are cleared, on teardown or deauthentication.
    case clearKeys
    /// The station's power-management mode edge. The preceding exact null
    /// transition frame is the access-point-visible evidence; this action
    /// tells station composition that subsequently emitted data frames must
    /// carry the same Power Management bit. It does not itself schedule
    /// radio sleep, which remains hardware/composition policy.
    case powerSave(Bool)
  }

  /// Machine-readable failure evidence.
  public enum Failure: Equatable {
    /// No candidate network was found within the scan budget.
    case scanEmpty
    /// Authentication was refused or unanswered.
    case authenticationRejected
    /// Association was refused or unanswered.
    case associationRejected
    /// The handshake's proof failed: bad MIC, replay violation, malformed
    /// key frame, timeout or wrong message shape.
    case handshakeFailed
    /// The network's own policy contradicts the configuration.
    case policyMismatch
    /// The peer tore down the link, with the reason code it gave.
    case tornDown(UInt16)
  }

  public enum State: Equatable {
    case idle
    /// Scanning each configured channel in order.
    case scanning(channelIndex: Int)
    case authenticating(attempt: Int)
    case associating(attempt: Int)
    /// Waiting for handshake message 1 or 3; the stage counts exactly the
    /// messages the machine has validated.
    case handshake(stage: Int)
    case connected(associationID: UInt16)
    case failed(Failure)
  }

  public private(set) var state: State = .idle
  public private(set) var table: WiFiScanTable

  /// The configured network identity and credential.
  public let ssid: [UInt8]
  /// The station's credential: either the derived WPA2 pairwise master
  /// key, or the WPA3 passphrase feeding the dragonfly exchange. SAE
  /// passwords never derive a PMK at rest: the pairwise master key of a
  /// WPA3 association exists only after the exchange proves both sides.
  enum Credential: Equatable {
    case psk(pmk: [UInt8])
    case sae(password: [UInt8])
    /// Opportunistic wireless encryption: no credential exists at all,
    /// which is exactly the point — the pairwise master key is a fresh
    /// Diffie-Hellman product of each association, so nothing at rest
    /// can ever decrypt anything.
    case owe
  }
  let credential: Credential
  /// The selection policy the credential implies, so scan evidence is
  /// never admitted under the wrong key management.
  var selectionPolicy: WiFiScanTable.SelectionPolicy {
    switch credential {
    case .psk: return .wpa2PSK
    case .sae: return .wpa3SAE
    case .owe: return .owe
    }
  }
  /// The station's own hardware address.
  public let station: [UInt8]

  /// Band-qualified primary channels scanned in configuration order.
  /// Integer literals in source remain the historical 2.4 GHz spelling;
  /// runtime values carry their band explicitly so channel 1 in 2.4 GHz can
  /// never be confused with channel 1 in 6 GHz.
  public let channels: [WiFiChannel]
  /// The composition's regulatory-domain evidence. Scan admission, probe
  /// behavior and transmit-power ceilings all come from these rules; a
  /// channel without affirmative evidence is never scanned.
  public let regulatoryDomain: WiFiRegulatoryDomain
  private struct ScanEntry: Equatable {
    let channel: WiFiChannel
    let decision: WiFiRegulatoryDecision
  }
  /// The channels of this scan attempt after regulatory filtering, frozen
  /// at scan start so evidence arriving during one attempt cannot change
  /// the machine's ordering underneath it.
  private var scanEntries: [ScanEntry] = []
  /// The randomized locally-administered individual address of the
  /// current scan attempt, or nil when fresh entropy was unavailable and
  /// active probing is therefore impossible. It is redrawn at every scan
  /// start and never used for authentication, association or data.
  private var scanAddress: [UInt8]?
  /// The channel the machine has most recently instructed hardware to use.
  /// Association traffic tunes explicitly when this differs from the
  /// candidate's channel rather than relying on the final scan position.
  private var tunedChannel: WiFiChannel?
  /// The power ceiling of the most recent tune action. A separate validity
  /// bit is needed because nil is itself a valid ceiling value (no tighter
  /// ceiling than hardware capability); scanning and association must still
  /// retune when network regulatory evidence lowers that value on the same
  /// channel.
  private var tunedPowerIsSet = false
  private var tunedMaximumTransmitPowerdBm: Int?

  /// Hardware entropy for the handshake's supplicant nonce. The nonce is
  /// random per handshake; deriving it from handshake-visible material
  /// would let a replayed message 1 reproduce it. A composition without
  /// entropy never reaches the handshake because no nonce can be drawn.
  private let entropy: () -> [UInt8]?
  /// The non-QoS sequence-number space shared with the network data path
  /// when a composition supplies one. Nil selects the machine's legacy
  /// private counter, used only by tests and offline machine construction.
  private let sharedSequenceNumbers: WiFiSequenceNumbers?

  /// The in-progress SAE exchange of one authentication attempt,
  /// present only for WPA3 credentials while `state` is authenticating.
  /// A fresh exchange per attempt is the correct lifecycle: the dragonfly
  /// protocol instance is bound to one commit exchange and retransmission
  /// of stale commit state across attempts is never valid evidence.
  private var sae: WiFiSAE?

  /// The in-progress OWE Diffie-Hellman exchange of one association
  /// attempt, present only for OWE credentials from authentication
  /// onward. The same lifecycle discipline as the dragonfly exchange
  /// applies: one exchange object per attempt, so a retransmitted
  /// association request repeats the byte-identical share and a new
  /// attempt never carries a stale key pair.
  private var owe: WiFiOWE?

  /// Whether the successful association response negotiated the WMM/QoS
  /// data form. EAPOL and ordinary network data use QoS data only on this
  /// exact evidence; legacy networks keep the non-QoS form. The value is
  /// reset with every association's key state.
  public private(set) var associationUsesQoS = false

  /// Link-quality evidence of the connected association, seeded from the
  /// scan observation being joined and updated only by frames whose
  /// transmitter address is the associated BSSID on its channel. Nil before
  /// connection and after teardown; absence is exact evidence, never a
  /// zero-dBm placeholder.
  public private(set) var linkQuality: WiFiLinkQuality?

  /// Whether this station has told the access point it is in power-save
  /// mode. This is protocol state, not a claim that the radio is presently
  /// asleep: hardware composition owns the actual receiver power schedule.
  public private(set) var powerSaveActive = false
  /// Whether the most recent exact TIM evidence reported buffered
  /// group-addressed traffic. It is refreshed only by beacons of the
  /// associated BSSID on the association channel and clears with teardown.
  public private(set) var powerSaveGroupBuffered = false
  /// Whether a PS-Poll retrieval is outstanding. While true a repeated TIM
  /// bit cannot emit duplicate polls; the More Data bit of retrieved traffic
  /// is the boundary that either emits the next poll or ends retrieval.
  public private(set) var powerSaveRetrievalOutstanding = false

  // Handshake state, present only while `state` is in handshake.
  private var target: WiFiScanTable.Record?
  private var anonce: [UInt8]?
  private var snonce: [UInt8]?
  private var keys: WiFiKeys.PairwiseKeys?
  private var lastReplyCounter: UInt64 = 0
  private var replayStarted = false
  private var associationID: UInt16 = 0
  private var deadlineNs: UInt64 = 0
  /// The installed key material of the connected association, retained so
  /// the group key handshake can rotate the group key after connection.
  /// Cleared on every teardown path through `clearSessionKeys`.
  private var sessionKCK: [UInt8]?
  private var sessionKEK: [UInt8]?
  private var groupReplayCounter: UInt64 = 0
  private var groupReplayStarted = false
  /// The integrity key and greatest accepted BIP packet number of the
  /// connected association. Broadcast robust management frames are never
  /// believed before both exist.
  private var sessionIntegrityKey: WiFiKeys.IntegrityKey?
  private var integrityPacketNumber: UInt64 = 0

  /// Per-stage response timeout. The machine is clock-driven; these are
  /// the exact budgets each stage gets before it counts one attempt.
  public static let dwellNs: UInt64 = 120_000_000
  public static let responseTimeoutNs: UInt64 = 250_000_000
  public static let handshakeTimeoutNs: UInt64 = 1_000_000_000
  public static let maximumAttempts = 3

  /// Begin a station for one WPA2-PSK network. The pairwise master key is
  /// derived once at construction; the passphrase itself never persists
  /// in the driver beyond it. A composition with a network data path must
  /// pass their shared `WiFiSequenceNumbers`; the nil default is a private
  /// counter for offline or association-only use.
  public init?(
    station: [UInt8], ssid: [UInt8], passphrase: [UInt8], channels: [WiFiChannel]? = nil,
    entropy: @escaping () -> [UInt8]?, sequenceNumbers: WiFiSequenceNumbers? = nil,
    regulatoryDomain: WiFiRegulatoryDomain = .conservativeWorldwide
  ) {
    guard station.count == 6, (1...32).contains(ssid.count),
      let pmk = WiFiCrypto.pairwiseMasterKey(passphrase: passphrase, ssid: ssid)
    else { return nil }
    self.station = station
    self.ssid = ssid
    credential = .psk(pmk: pmk)
    self.channels = channels ?? WiFiChannel.band2GHzChannels(1...13)
    self.regulatoryDomain = regulatoryDomain
    self.entropy = entropy
    sharedSequenceNumbers = sequenceNumbers
    self.table = WiFiScanTable()
  }

  /// Begin a station for one WPA3 personal (SAE) network. The passphrase
  /// is retained for the dragonfly exchange because it is the exchange's
  /// input, not a key: nothing derivable from it alone can ever decrypt
  /// or authenticate anything, which is precisely what WPA3 promises.
  /// The password has no length contract beyond non-emptiness; the
  /// PBKDF2 passphrase bounds are a WPA2 artifact.
  public init?(
    station: [UInt8], ssid: [UInt8], saePassword: [UInt8], channels: [WiFiChannel]? = nil,
    entropy: @escaping () -> [UInt8]?, sequenceNumbers: WiFiSequenceNumbers? = nil,
    regulatoryDomain: WiFiRegulatoryDomain = .conservativeWorldwide
  ) {
    guard station.count == 6, (1...32).contains(ssid.count), !saePassword.isEmpty
    else { return nil }
    self.station = station
    self.ssid = ssid
    credential = .sae(password: saePassword)
    self.channels = channels ?? WiFiChannel.band2GHzChannels(1...13)
    self.regulatoryDomain = regulatoryDomain
    self.entropy = entropy
    sharedSequenceNumbers = sequenceNumbers
    self.table = WiFiScanTable()
  }

  /// Begin a station for one enhanced-open (OWE) network. There is no
  /// secret of any kind: the network admits anyone, and the association's
  /// confidentiality comes entirely from the per-association
  /// Diffie-Hellman exchange of RFC 8110. Scan evidence still decides
  /// candidacy — only a network advertising the OWE key management is a
  /// candidate, never a plaintext open network, because joining open
  /// would silently strip the protection the configuration asked for.
  public init?(
    station: [UInt8], ssid: [UInt8], owe channels: [WiFiChannel]? = nil,
    entropy: @escaping () -> [UInt8]?, sequenceNumbers: WiFiSequenceNumbers? = nil,
    regulatoryDomain: WiFiRegulatoryDomain = .conservativeWorldwide
  ) {
    guard station.count == 6, (1...32).contains(ssid.count) else { return nil }
    self.station = station
    self.ssid = ssid
    credential = .owe
    self.channels = channels ?? WiFiChannel.band2GHzChannels(1...13)
    self.regulatoryDomain = regulatoryDomain
    self.entropy = entropy
    sharedSequenceNumbers = sequenceNumbers
    self.table = WiFiScanTable()
  }

  private var sequenceCounter: UInt16 = 0
  private mutating func nextSequence() -> UInt16 {
    if let sharedSequenceNumbers { return sharedSequenceNumbers.next() }
    sequenceCounter = (sequenceCounter + 1) % 4096
    return sequenceCounter
  }

  /// The events the machine consumes.
  public enum Input {
    /// Begin or restart the whole attempt.
    case start(atNs: UInt64)
    /// The composition's clock advanced; deadlines are re-evaluated.
    case tick(atNs: UInt64)
    /// One complete frame arrived, already FCS-validated by hardware. The
    /// channel is band-qualified because hardware reported it and is never
    /// inferred from frame bytes.
    case frame([UInt8], signal: Int, channel: WiFiChannel, atNs: UInt64)
    /// Wireless-service power-management command. True asks the machine to
    /// enter legacy power-save mode and false asks it to return to active
    /// mode. The command is meaningful only while connected; outside an
    /// association there is no access point whose power state can change.
    case powerSave(Bool, atNs: UInt64)
  }

  /// Feed one input; returns the actions the hardware contract and the
  /// composition must perform, in order.
  public mutating func advance(_ input: Input) -> [Action] {
    switch input {
    case .start(let atNs):
      return start(atNs: atNs)
    case .tick(let atNs):
      return tick(atNs: atNs)
    case .frame(let bytes, let signal, let channel, let atNs):
      return frame(bytes, signal: signal, channel: channel, atNs: atNs)
    case .powerSave(let active, atNs: _):
      return setPowerSave(active)
    }
  }

  /// Compose the directed probe request for the configured network, or
  /// nil when composition is impossible. The broadcast-probe form is the
  /// same body with the wildcard SSID; this driver probes directed
  /// because the network it serves is known by name, and a probe the
  /// network answers is stronger evidence than a passive dwell alone.
  /// Active probes use the scan attempt's randomized locally-administered
  /// address, never the station address whose continuity would make the
  /// scan trackable. Without fresh entropy the correct behavior is passive
  /// scanning, not a privacy-losing probe.
  private mutating func probeRequest() -> [UInt8]? {
    guard let scanAddress, let body = WiFiFrames.probeRequestBody(ssid: ssid) else { return nil }
    return WiFiFrames.encode(
      kind: .probeRequest, receiver: WiFiFrames.broadcast, transmitter: scanAddress,
      bssid: WiFiFrames.broadcast, sequence: nextSequence(), body: body)
  }

  /// Draw the scan attempt's randomized individual address. The local
  /// bit is set and the group bit cleared exactly; the station address is
  /// never used even in the vanishingly unlikely event that the random
  /// bits reproduce it. Nil means the entropy source supplied no fresh
  /// evidence, in which case scanning remains passive.
  private func randomizedScanAddress() -> [UInt8]? {
    guard let random = entropy(), random.count >= 6 else { return nil }
    var address = Array(random.prefix(6))
    address[0] = (address[0] & 0xfe) | 0x02
    if address == station { address[address.count - 1] ^= 1 }
    return address
  }

  /// Enter one admitted scan channel: tune the radio and emit the directed
  /// probe only when the regulatory evidence permits initiating scan
  /// transmissions. Passive scanning still gathers beacons and probe
  /// responses, so lack of active-scan permission is never a reason to
  /// treat the channel as absent.
  private mutating func enterChannel(_ index: Int, atNs: UInt64) -> [Action] {
    let entry = scanEntries[index]
    state = .scanning(channelIndex: index)
    deadlineNs = atNs &+ WiFiMLME.dwellNs
    tunedChannel = entry.channel
    tunedPowerIsSet = true
    tunedMaximumTransmitPowerdBm = entry.decision.maximumTransmitPowerdBm
    var actions: [Action] = [
      .scanChannel(
        entry.channel, maximumTransmitPowerdBm: entry.decision.maximumTransmitPowerdBm,
        dwellNs: WiFiMLME.dwellNs, scanAddress: scanAddress),
    ]
    if entry.decision.use.probesActively, let probe = probeRequest() {
      actions.append(.transmit(probe))
    }
    return actions
  }

  private mutating func start(atNs: UInt64) -> [Action] {
    table = WiFiScanTable()
    scanAddress = randomizedScanAddress()
    target = nil
    sae = nil
    associationUsesQoS = false
    linkQuality = nil
    tunedChannel = nil
    tunedPowerIsSet = false
    tunedMaximumTransmitPowerdBm = nil
    scanEntries = channels.compactMap { channel in
      let decision = regulatoryDomain.decision(for: channel)
      return decision.use.scannable ? ScanEntry(channel: channel, decision: decision) : nil
    }
    guard !scanEntries.isEmpty else {
      state = .failed(.scanEmpty)
      return [.failed(.scanEmpty)]
    }
    return enterChannel(0, atNs: atNs)
  }

  private mutating func tick(atNs: UInt64) -> [Action] {
    table.expire(atNs: atNs)
    switch state {
    case .scanning(let index):
      guard atNs >= deadlineNs else { return [] }
      let next = index + 1
      if next < scanEntries.count {
        return enterChannel(next, atNs: atNs)
      }
      guard let record = table.candidate(ssid: ssid, atNs: atNs, policy: selectionPolicy) else {
        // A network heard by name that no candidate rule admits is a
        // policy contradiction, not absence: the failure evidence must
        // distinguish them because their operator responses differ.
        let failure: Failure = table.hasNetwork(ssid: ssid, atNs: atNs) ? .policyMismatch : .scanEmpty
        state = .failed(failure)
        return [.failed(failure)]
      }
      return beginAuthentication(record, atNs: atNs)
    case .authenticating(let attempt):
      guard atNs >= deadlineNs else { return [] }
      if attempt + 1 < WiFiMLME.maximumAttempts, let record = target {
        return beginAuthentication(record, atNs: atNs, attempt: attempt + 1)
      }
      state = .failed(.authenticationRejected)
      return [.failed(.authenticationRejected)]
    case .associating(let attempt):
      guard atNs >= deadlineNs else { return [] }
      if attempt + 1 < WiFiMLME.maximumAttempts, let record = target {
        return beginAssociation(record, atNs: atNs, attempt: attempt + 1)
      }
      state = .failed(.associationRejected)
      return [.failed(.associationRejected)]
    case .handshake:
      guard atNs >= deadlineNs else { return [] }
      clearSessionKeys()
      state = .failed(.handshakeFailed)
      return [.clearKeys, .failed(.handshakeFailed)]
    default:
      return []
    }
  }

  /// Actions needed before transmitting operational traffic on `channel`.
  /// Scanning may finish on a later channel than the selected candidate;
  /// without this explicit transition authentication would be emitted on
  /// whatever frequency the scan happened to end on.
  private mutating func operationalTuneActions(
    for channel: WiFiChannel, observation: WiFiRegulatoryObservation?
  ) -> [Action] {
    let power = regulatoryDomain.powerCeiling(for: channel, constrainedBy: observation)
    guard tunedChannel != channel || !tunedPowerIsSet
      || tunedMaximumTransmitPowerdBm != power
    else { return [] }
    tunedChannel = channel
    tunedPowerIsSet = true
    tunedMaximumTransmitPowerdBm = power
    return [.tune(channel, maximumTransmitPowerdBm: power)]
  }

  private mutating func beginAuthentication(
    _ record: WiFiScanTable.Record, atNs: UInt64, attempt: Int = 0
  ) -> [Action] {
    target = record
    associationUsesQoS = false
    state = .authenticating(attempt: attempt)
    deadlineNs = atNs &+ WiFiMLME.responseTimeoutNs
    switch credential {
    case .psk, .owe:
      sae = nil
      // OWE authenticates open-system exactly as WPA2 does: the
      // exchange itself lives inside the association request and
      // response. A fresh exchange object per attempt is the correct
      // lifecycle — the key pair is drawn lazily when the association
      // request is composed and never leaves one attempt.
      if case .owe = credential { owe = WiFiOWE() }
      guard
        let frame = WiFiFrames.encode(
          kind: .authentication, receiver: record.bssid, transmitter: station,
          bssid: record.bssid, sequence: nextSequence(),
          body: WiFiFrames.encodeAuthentication(algorithm: 0, sequence: 1, status: 0))
      else {
        state = .failed(.authenticationRejected)
        return [.failed(.authenticationRejected)]
      }
      return operationalTuneActions(for: record.channel, observation: record.regulatory)
        + [.transmit(frame)]
    case .sae(let password):
      // The password-element derivation is invisible on the wire — the
      // peer derives by its own evidence and the exchange simply fails
      // on disagreement — so the choice must come from exact scan
      // evidence rather than negotiation. Hash-to-element is mandatory
      // when the BSS membership selector requires it and everywhere in
      // 6 GHz. On legacy bands its offline-dictionary resistance is also
      // used when the network's extended RSN capabilities offer it in
      // transition mode; only without either evidence is
      // hunting-and-pecking the interoperable baseline.
      let useH2E = record.channel.band == .band6GHz
        || record.rates.membershipSelectors.contains(
          WiFiElements.WiFiBSSMembershipSelector.saeHashToElementOnly)
        || record.saeHashToElementCapable
      let exchangeOrNil: WiFiSAE? =
        useH2E
        ? WiFiSAE(h2ePassword: password, ssid: ssid)
        : WiFiSAE(password: password, address1: station, address2: record.bssid)
      guard var exchange = exchangeOrNil,
        let commit = exchange.composeCommit(entropy: entropy)
      else {
        state = .failed(.authenticationRejected)
        return [.failed(.authenticationRejected)]
      }
      sae = exchange
      guard
        let frame = WiFiFrames.encode(
          kind: .authentication, receiver: record.bssid, transmitter: station,
          bssid: record.bssid, sequence: nextSequence(),
          body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + commit)
      else {
        state = .failed(.authenticationRejected)
        return [.failed(.authenticationRejected)]
      }
      return operationalTuneActions(for: record.channel, observation: record.regulatory)
        + [.transmit(frame)]
    }
  }

  /// One SAE authentication frame while authenticating: a commit answer
  /// (sequence one) or a confirm answer (sequence two). The same discard
  /// discipline as the handshake applies: anything failing shape, status
  /// or proof is noise, and the stage deadline is the failure boundary,
  /// so hostile input can neither install a wrong key nor attribute a
  /// wrong failure. The confirm moves the machine into association only
  /// when the dragonfly exchange itself reached `confirmed`.
  private mutating func saeAuthenticationFrame(
    _ authentication: WiFiFrames.Authentication, body: [UInt8], record: WiFiScanTable.Record,
    attempt: Int, atNs: UInt64
  ) -> [Action] {
    guard var exchange = sae else { return [] }
    defer { sae = exchange }
    // A definite nonzero status is the network's refusal; for SAE there
    // is no retryable refusal shape the driver implements, so refusal is
    // failure of the attempt exactly as in open system.
    if authentication.status != 0 {
      state = .failed(.authenticationRejected)
      return [.failed(.authenticationRejected)]
    }
    let payload = body.count > 6 ? Array(body[6...]) : []
    switch authentication.sequence {
    case 1:
      switch exchange.acceptPeerCommit(payload) {
      case .keysDerived:
        guard let confirm = exchange.composeConfirm(),
          let frame = WiFiFrames.encode(
            kind: .authentication, receiver: record.bssid, transmitter: station,
            bssid: record.bssid, sequence: nextSequence(),
            body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 2, status: 0) + confirm)
        else { return [] }
        deadlineNs = atNs &+ WiFiMLME.responseTimeoutNs
        return [.transmit(frame)]
      case .echoToken:
        // Re-send the commit echoing the anti-clogging token. The
        // exchange object retains its scalar state, so the re-sent
        // commit is byte-exact apart from the echoed token.
        guard let commit = exchange.composeCommit(entropy: entropy),
          let frame = WiFiFrames.encode(
            kind: .authentication, receiver: record.bssid, transmitter: station,
            bssid: record.bssid, sequence: nextSequence(),
            body: WiFiFrames.encodeAuthentication(algorithm: 3, sequence: 1, status: 0) + commit)
        else { return [] }
        deadlineNs = atNs &+ WiFiMLME.responseTimeoutNs
        return [.transmit(frame)]
      case .rejected:
        return []
      }
    case 2:
      guard exchange.acceptPeerConfirm(payload), exchange.state == .confirmed else { return [] }
      return beginAssociation(record, atNs: atNs, attempt: attempt)
    default:
      return []
    }
  }

  private mutating func beginAssociation(
    _ record: WiFiScanTable.Record, atNs: UInt64, attempt: Int = 0
  ) -> [Action] {
    state = .associating(attempt: attempt)
    deadlineNs = atNs &+ WiFiMLME.responseTimeoutNs
    let keyManagement: WiFiElements.KeyManagement
    var pmkid: [UInt8]?
    var dhParameter: [UInt8]?
    switch credential {
    case .psk: keyManagement = .psk
    case .sae:
      keyManagement = .sae
      pmkid = sae?.pmkid
    case .owe:
      keyManagement = .owe
      // The request carries the station's public key share as one DH
      // Parameter element. `composeKeyShare` draws the pair once per
      // exchange object, so a retransmitted request is byte-identical;
      // an entropy source that never yields a valid scalar fails the
      // association rather than emitting anything guessable.
      guard var exchange = owe,
        let share = exchange.composeKeyShare(entropy: entropy),
        let element = WiFiElements.composeDHParameter(group: WiFiOWE.group, publicKey: share)
      else {
        state = .failed(.associationRejected)
        return [.failed(.associationRejected)]
      }
      owe = exchange
      dhParameter = element
    }
    guard let body = WiFiFrames.associationRequestBody(
      ssid: ssid, keyManagement: keyManagement, pmkid: pmkid, wmm: record.hasWMM,
      dhParameter: dhParameter),
      let frame = WiFiFrames.encode(
        kind: .associationRequest, receiver: record.bssid, transmitter: station,
        bssid: record.bssid, sequence: nextSequence(), body: body)
    else {
      state = .failed(.associationRejected)
      return [.failed(.associationRejected)]
    }
    return [.transmit(frame)]
  }

  /// Apply one wireless-service power-management command. The transition
  /// frame is emitted even though it is unprotected null data: that is the
  /// legacy power-save contract, and carrying no payload means forgery can
  /// deny service but cannot expose or corrupt network data. The machine
  /// emits no duplicate transition when the requested state is already in
  /// force.
  private mutating func setPowerSave(_ active: Bool) -> [Action] {
    guard case .connected = state, let record = target, powerSaveActive != active else { return [] }
    guard
      let frame = WiFiPowerSave.composePowerModeTransition(
        enteringPowerSave: active, usesQoS: associationUsesQoS,
        associationID: associationID, bssid: record.bssid, station: station,
        sequence: nextSequence())
    else { return [] }
    powerSaveActive = active
    powerSaveGroupBuffered = false
    powerSaveRetrievalOutstanding = false
    return [.transmit(frame), .powerSave(active)]
  }

  /// Power-save evidence of one beacon or retrieved data frame in the
  /// connected state. TIM interpretation is keyed to this association's
  /// AID and never to station order or traffic volume. Retrieval uses
  /// PS-Poll serially: one outstanding poll, the next only when the access
  /// point's More Data evidence says another buffered frame exists.
  private mutating func powerSaveEvidence(
    _ decoded: WiFiFrames.Frame, record: WiFiScanTable.Record
  ) -> [Action] {
    guard powerSaveActive else { return [] }
    if decoded.kind == .beacon, decoded.transmitter == record.bssid,
      let tim = WiFiPowerSave.trafficIndicationMap(beaconBody: decoded.body)
    {
      powerSaveGroupBuffered = tim.groupTrafficBuffered
      let unicastBuffered = tim.buffersUnicast(associationID: associationID)
      if !unicastBuffered {
        powerSaveRetrievalOutstanding = false
        return []
      }
      guard !powerSaveRetrievalOutstanding,
        let poll = WiFiPowerSave.composePSPoll(
          associationID: associationID, bssid: record.bssid, station: station)
      else { return [] }
      powerSaveRetrievalOutstanding = true
      return [.transmit(poll)]
    }
    if powerSaveRetrievalOutstanding, [.data, .qosData].contains(decoded.kind),
      decoded.fromDS, decoded.protectedFrame,
      decoded.transmitter == record.bssid, decoded.receiver == station
    {
      guard decoded.moreData else {
        powerSaveRetrievalOutstanding = false
        return []
      }
      guard
        let poll = WiFiPowerSave.composePSPoll(
          associationID: associationID, bssid: record.bssid, station: station)
      else { return [] }
      return [.transmit(poll)]
    }
    return []
  }

  private mutating func frame(
    _ bytes: [UInt8], signal: Int, channel: WiFiChannel, atNs: UInt64
  ) -> [Action] {
    let decoded: WiFiFrames.Frame
    do {
      decoded = try WiFiFrames.decode(bytes)
    } catch {
      return []
    }
    // A deauthentication or disassociation from the target network ends
    // any in-progress attempt with its exact reason. Unicast robust
    // management protection is the hardware contract's CCMP boundary;
    // group-addressed robust frames cannot use CCMP and are validated
    // here through BIP before their reason is believed.
    if [.deauthentication, .disassociation].contains(decoded.kind),
      let record = target, channel == record.channel, decoded.transmitter == record.bssid
    {
      var authenticated = false
      if decoded.receiver == station, WiFiFrames.decodeReason(decoded.body) != nil {
        // Once PMF key material exists, a unicast robust teardown is
        // credible only after the hardware has authenticated its CCMP
        // protection. The hardware contract preserves the Protected Frame
        // bit as that evidence; accepting plaintext here would let any
        // spoofed frame tear down a protected association even though the
        // peer cannot know the pairwise key.
        let connectedWithManagementProtection: Bool
        if case .connected = state { connectedWithManagementProtection = sessionIntegrityKey != nil }
        else { connectedWithManagementProtection = false }
        authenticated = !connectedWithManagementProtection || decoded.protectedFrame
      } else if WiFiManagementProtection.isGroupAddressedRobustTeardown(decoded),
        managementProtectionActive(record), let integrity = sessionIntegrityKey,
        let packetNumber = WiFiManagementProtection.validate(
          frame: bytes, integrityKey: integrity, lastPacketNumber: integrityPacketNumber)
      {
        integrityPacketNumber = packetNumber
        authenticated = true
      }
      if authenticated, let reason = WiFiFrames.decodeReason(decoded.body) {
        switch state {
        case .authenticating, .associating, .handshake, .connected:
          clearSessionKeys()
          state = .failed(.tornDown(reason))
          return [.clearKeys, .failed(.tornDown(reason))]
        default:
          return []
        }
      }
    }
    // Connected link quality is transmitter-address evidence, never a
    // security proof of origin. A frame carrying the associated BSSID on
    // the association channel is relevant to the wireless
    // service's quality report even when the protocol machine will discard
    // it as noise for state-machine purposes. Teardown above runs first,
    // so an authenticated teardown cannot also manufacture newer quality.
    if case .connected = state, let record = target, channel == record.channel,
      decoded.transmitter == record.bssid
    {
      linkQuality?.record(
        signalDbm: signal, beacon: decoded.kind == .beacon, atNs: atNs)
    }
    // Frames not addressed to this station or broadcast are never the
    // station's business. Scan evidence is the one exception, where
    // beacons and probe responses of any network feed the table.
    switch state {
    case .scanning(let index):
      // Hardware owns channel evidence. A frame reported on anything but
      // the channel the machine just tuned is stale or hostile cross-band
      // evidence and cannot refresh the scan table.
      guard scanEntries.indices.contains(index), scanEntries[index].channel == channel,
        [.beacon, .probeResponse].contains(decoded.kind),
        let announcement = WiFiFrames.decodeAnnouncement(decoded.body)
      else { return [] }
      _ = table.observe(
        bssid: decoded.transmitter, announcement: announcement, signal: signal,
        observedChannel: channel, atNs: atNs)
      return []
    case .authenticating(let attempt):
      guard let record = target, channel == record.channel, decoded.kind == .authentication,
        decoded.transmitter == record.bssid, decoded.receiver == station,
        let authentication = WiFiFrames.decodeAuthentication(decoded.body)
      else { return [] }
      if authentication.algorithm == 3 { return saeAuthenticationFrame(authentication, body: decoded.body, record: record, attempt: attempt, atNs: atNs) }
      let openSystemCredential: Bool
      switch credential {
      case .psk, .owe: openSystemCredential = true
      case .sae: openSystemCredential = false
      }
      guard openSystemCredential, authentication.algorithm == 0, authentication.sequence == 2,
        authentication.status == 0
      else {
        state = .failed(.authenticationRejected)
        return [.failed(.authenticationRejected)]
      }
      return beginAssociation(record, atNs: atNs)
    case .associating:
      guard let record = target, channel == record.channel, decoded.kind == .associationResponse,
        decoded.transmitter == record.bssid, decoded.receiver == station,
        let response = WiFiFrames.decodeAssociationResponse(decoded.body)
      else { return [] }
      guard response.status == 0 else {
        state = .failed(.associationRejected)
        return [.failed(.associationRejected)]
      }
      // A successful association response is still unauthenticated bytes
      // until the handshake, but it cannot lower the rate evidence that
      // admitted this candidate. Ordinary non-FT association responses do
      // not carry an RSN element, so absence is correct rather than a
      // downgrade. When one is present (notably fast-transition forms
      // outside this driver's implemented association kinds), malformed or
      // semantically different security evidence contradicts the scan
      // record and is noise rather than association evidence.
      guard let responseRates = WiFiElements.rateEvidence(response.elements),
        responseRates.admitsStation(
          supportedRateUnits: WiFiElements.stationSupportedRateUnits)
      else { return [] }
      switch WiFiElements.rsn(response.elements) {
      case .none: break
      case .some(.some(let responseSecurity)) where responseSecurity == record.security: break
      default: return []
      }
      let responseWMM: Bool
      switch WiFiElements.wmmParameter(response.elements) {
      case .some(.some(let value)): responseWMM = value
      case .some(.none): return []
      case .none: responseWMM = false
      }
      // WMM capability is part of the frame-form contract the association
      // will use. A legitimate response repeats the capability evidence
      // that was scanned; either direction of contradiction makes the
      // correct data-frame form unknowable, so fail closed.
      guard responseWMM == record.hasWMM else { return [] }
      // An OWE association completes only through the response's DH
      // Parameter element. Absence is noise — the bytes are
      // unauthenticated until the handshake, so a stripped element can
      // never be attributed as the network's failure, and the stage
      // deadline is the honest boundary. Ambiguous evidence (a
      // duplicated or malformed parameter) and a cryptographically
      // invalid key are worse than noise: RFC 8110 makes an invalid key
      // failure of the association outright, and contradictory
      // cryptographic evidence can never be a legitimate answer.
      if case .owe = credential {
        switch WiFiElements.dhParameter(response.elements) {
        case .none:
          return []
        case .some(.none):
          state = .failed(.associationRejected)
          return [.failed(.associationRejected)]
        case .some(.some(let share)):
          guard share.group == WiFiOWE.group, owe != nil,
            owe?.acceptPeerKey(group: share.group, publicKey: share.publicKey) == .completed
          else {
            state = .failed(.associationRejected)
            return [.failed(.associationRejected)]
          }
        }
      }
      guard response.associationID > 0,
        response.associationID <= WiFiPowerSave.maximumAssociationID
      else { return [] }
      associationUsesQoS = responseWMM
      associationID = response.associationID
      state = .handshake(stage: 0)
      deadlineNs = atNs &+ WiFiMLME.handshakeTimeoutNs
      replayStarted = false
      return []
    case .handshake(let stage):
      guard let record = target, channel == record.channel,
        [.data, .qosData].contains(decoded.kind),
        decoded.transmitter == record.bssid, decoded.receiver == station,
        let payload = WiFiFrames.eapolPayload(of: decoded.body),
        let keyFrame = WiFiKeys.parseKeyFrame(payload)
      else { return [] }
      return handshakeFrame(keyFrame: keyFrame, record: record, stage: stage, atNs: atNs)
    case .connected:
      if let record = target, channel == record.channel {
        let powerActions = powerSaveEvidence(decoded, record: record)
        if !powerActions.isEmpty { return powerActions }
      }
      // The group key handshake rotates the network's group temporal key
      // while connected. Message 1 of two is group-typed, acknowledged,
      /// MIC-proven and carries the wrapped new GTK; the supplicant
      // answers with its MIC-proven acknowledgement at the same counter.
      // Anything failing shape, replay or proof is noise, exactly as in
      // the four-way handshake: the network retransmits, and a proof
      // failure never tears the connection down on unauthenticated
      // evidence.
      if [.data, .qosData].contains(decoded.kind), let record = target, channel == record.channel,
        decoded.transmitter == record.bssid, decoded.receiver == station,
        let payload = WiFiFrames.eapolPayload(of: decoded.body),
        let keyFrame = WiFiKeys.parseKeyFrame(payload)
      {
        return groupKeyFrame(keyFrame: keyFrame, record: record)
      }
      return []
    default:
      return []
    }
  }

  /// The four-way handshake as the supplicant. Message validation is
  /// exact: expected acknowledge/install/secure bits per message, strictly
  /// monotonic replay evidence, the nonce of message 1 becoming the
  /// machine's handshake state, and MIC verification over the exact frame
  /// before anything is believed.
  private mutating func handshakeFrame(
    keyFrame: WiFiKeys.KeyFrame, record: WiFiScanTable.Record, stage: Int, atNs: UInt64
  ) -> [Action] {
    // Replay evidence: the first counter is accepted as the handshake's
    // baseline, each later message must advance it. Equality between a
    // request and its answer is the handshake's own rule (the supplicant
    /// echoes the counter), so the strict inequality is only ever applied
    // to authenticator messages.
    func replayValid() -> Bool {
      if !replayStarted { return true }
      return keyFrame.replayCounter > lastReplyCounter
    }
    if stage == 0 {
      // Message 1: pairwise, acknowledge set, MIC clear, install clear,
      // secure clear. It carries the ANonce.
      // A message that is not exactly message 1 is discarded, never
      // believed and never fatal by itself: the stage timeout is the
      // handshake's failure boundary, so noise cannot produce a wrong
      // key or a wrong failure attribution.
      guard keyFrame.pairwise, keyFrame.acknowledge, !keyFrame.micPresent, !keyFrame.install,
        keyFrame.keyData.isEmpty, replayValid()
      else { return [] }
      guard let freshSNonce = entropy(), freshSNonce.count == 32
      else { return failHandshake() }
      // The pairwise master key depends on the key management: WPA2
      // derives it from the passphrase once at construction, WPA3
      // received it from the dragonfly exchange of this exact
      // association. An association state reachable without either is
      // impossible by construction, so a missing PMK here is failure,
      // never a zero key.
      let activePMK: [UInt8]?
      switch credential {
      case .psk(let pmk): activePMK = pmk
      case .sae: activePMK = sae?.pmk
      case .owe: activePMK = owe?.pmk
      }
      guard let activePMK,
        let derived = WiFiKeys.derivePairwise(
          pmk: activePMK, authenticator: record.bssid, supplicant: station,
          anonce: keyFrame.nonce, snonce: freshSNonce)
      else { return failHandshake() }
      anonce = keyFrame.nonce
      snonce = freshSNonce
      keys = derived
      lastReplyCounter = keyFrame.replayCounter
      replayStarted = true
      // Message 2: pairwise, MIC set, acknowledge clear, the echoed
      // replay counter, the SNonce and the station's RSN element as key
      // data. The element carries the association's own key management:
      // an SAE association's proof of consistency covers the SAE
      // selector, never the PSK one.
      let messageKeyManagement: WiFiElements.KeyManagement
      switch credential {
      case .psk: messageKeyManagement = .psk
      case .sae: messageKeyManagement = .sae
      case .owe: messageKeyManagement = .owe
      }
      guard
        let reply = WiFiKeys.composeKeyFrame(
          pairwise: true, install: false, acknowledge: false, micKCK: derived.kck,
          secure: false, encryptedKeyData: false, keyLength: 16,
          replayCounter: keyFrame.replayCounter, nonce: freshSNonce,
          keyData: WiFiElements.composeRSN(
            managementProtectionCapable: true, keyManagement: messageKeyManagement)),
        let frame = WiFiFrames.encode(
          kind: associationUsesQoS ? .qosData : .data,
          receiver: record.bssid, transmitter: station, bssid: record.bssid,
          sequence: nextSequence(), toDS: true,
          body: WiFiFrames.dataBody(eapol: reply))
      else { return failHandshake() }
      state = .handshake(stage: 1)
      deadlineNs = atNs &+ WiFiMLME.handshakeTimeoutNs
      return [.transmit(frame)]
    }
    if stage == 1 {
      // Message 3: pairwise, acknowledge, install, MIC, secure and
      // encrypted key data all set; its replay counter must advance and
      // its MIC must verify under the derived KCK.
      // The same discard discipline: anything failing shape, replay or
      // cryptographic proof is noise. A wrong MIC proves nothing about
      // the handshake; the deadline does.
      guard let derived = keys, keyFrame.pairwise, keyFrame.acknowledge, keyFrame.install,
        keyFrame.secure, keyFrame.encryptedKeyData, keyFrame.micPresent, replayValid(),
        WiFiKeys.verifyMIC(keyFrame, kck: derived.kck)
      else { return [] }
      guard
        let group = WiFiKeys.unwrapGroupKeys(kek: derived.kek, encryptedKeyData: keyFrame.keyData)
      else { return [] }
      // A network whose scan evidence negotiates management frame
      // protection must supply the IGTK in the same authenticated key
      // data. Connecting without it would recreate exactly the broadcast
      // teardown vulnerability PMF exists to close.
      if managementProtectionActive(record), group.integrity == nil { return [] }
      lastReplyCounter = keyFrame.replayCounter
      // Keys are installed before message 4 is emitted, so the first
      // protected frame the network can send already has its key present.
      guard
        let reply = WiFiKeys.composeKeyFrame(
          pairwise: true, install: false, acknowledge: false, micKCK: derived.kck,
          secure: true, encryptedKeyData: false, keyLength: 16,
          replayCounter: keyFrame.replayCounter, nonce: [UInt8](repeating: 0, count: 32),
          keyData: []),
        let frame = WiFiFrames.encode(
          kind: associationUsesQoS ? .qosData : .data,
          receiver: record.bssid, transmitter: station, bssid: record.bssid,
          sequence: nextSequence(), toDS: true,
          body: WiFiFrames.dataBody(eapol: reply))
      else { return failHandshake() }
      sessionKCK = derived.kck
      sessionKEK = derived.kek
      sessionIntegrityKey = group.integrity
      integrityPacketNumber = group.integrity?.initialPacketNumber ?? 0
      groupReplayStarted = false
      state = .connected(associationID: associationID)
      linkQuality = WiFiLinkQuality(
        scanSignalDbm: record.signal, observedAtNs: record.observedAtNs)
      return [
        .installKeys(
          pairwise: derived.temporal, group: group.key, groupIdentifier: group.identifier,
          integrity: group.integrity),
        .transmit(frame),
        .connected(associationID: associationID),
      ]
    }
    return []
  }

  /// Process one group key handshake message in the connected state.
  /// The group replay counter has its own strict monotonic discipline
  /// independent of the four-way handshake's, because GTK rotation can
  /// happen at any time after connection.
  private mutating func groupKeyFrame(
    keyFrame: WiFiKeys.KeyFrame, record: WiFiScanTable.Record
  ) -> [Action] {
    guard let kck = sessionKCK, let kek = sessionKEK else { return [] }
    // Message 1 of the group handshake: group type, acknowledge, MIC,
    /// secure and encrypted key data set, install clear.
    guard !keyFrame.pairwise, keyFrame.acknowledge, keyFrame.micPresent, keyFrame.secure,
      keyFrame.encryptedKeyData, !keyFrame.install,
      WiFiKeys.verifyMIC(keyFrame, kck: kck)
    else { return [] }
    if groupReplayStarted, keyFrame.replayCounter <= groupReplayCounter { return [] }
    guard let group = WiFiKeys.unwrapGroupKeys(kek: kek, encryptedKeyData: keyFrame.keyData)
    else { return [] }
    groupReplayCounter = keyFrame.replayCounter
    if let integrity = group.integrity {
      sessionIntegrityKey = integrity
      integrityPacketNumber = integrity.initialPacketNumber
    }
    groupReplayStarted = true
    // The acknowledgement echoes the counter, is group-typed and secure
    // with its MIC, and carries no key data.
    guard
      let reply = WiFiKeys.composeKeyFrame(
        pairwise: false, install: false, acknowledge: false, micKCK: kck, secure: true,
        encryptedKeyData: false, keyLength: 16, replayCounter: keyFrame.replayCounter,
        nonce: [UInt8](repeating: 0, count: 32), keyData: []),
      let frame = WiFiFrames.encode(
        kind: associationUsesQoS ? .qosData : .data,
        receiver: record.bssid, transmitter: station, bssid: record.bssid,
        sequence: nextSequence(), toDS: true, powerManagement: powerSaveActive,
        body: WiFiFrames.dataBody(eapol: reply))
    else { return [] }
    // The new GTK replaces the old one in the hardware before the
    /// acknowledgement is emitted, so no group frame can arrive for a
    // key the hardware does not yet hold. Pairwise key material is
    // untouched; the zero pairwise byte array is never installed because
    // the hardware contract keys installation of the group component by
    // this action alone.
    return [
      .installGroupKey(key: group.key, identifier: group.identifier, integrity: group.integrity),
      .transmit(frame),
    ]
  }

  private mutating func failHandshake() -> [Action] {
    clearSessionKeys()
    state = .failed(.handshakeFailed)
    return [.clearKeys, .failed(.handshakeFailed)]
  }

  private mutating func clearSessionKeys() {
    // The exchange object holds the association's pairwise master key;
    // it is key material of the torn-down association and dies with it.
    sae = nil
    associationUsesQoS = false
    linkQuality = nil
    powerSaveActive = false
    powerSaveGroupBuffered = false
    powerSaveRetrievalOutstanding = false
    sessionKCK = nil
    sessionKEK = nil
    sessionIntegrityKey = nil
    integrityPacketNumber = 0
    groupReplayStarted = false
  }

  /// True when scan evidence says management frame protection can be
  /// negotiated with this target. The association request always
  /// advertises MFPC, so network capability (or requirement, which can
  /// never be satisfied without capability) is the deciding evidence.
  private func managementProtectionActive(_ record: WiFiScanTable.Record) -> Bool {
    guard let security = record.security else { return false }
    return security.managementProtectionCapable && security.managementCipherIsBIPCMAC
  }

}
