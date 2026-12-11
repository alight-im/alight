# WiFiDriver

The Wi-Fi station driver decision core (Tarwin.md sections 4.2 and 21.4).

`WiFiDriver` implements everything a WPA2, WPA3-personal or
enhanced-open (OWE) station decides: scan evidence and aging, candidate
selection, open-system and dragonfly authentication, association, the
complete four-way handshake of the RSN key hierarchy and 802.11w
broadcast management-frame protection with exact proof discipline. The hardware-facing boundary is the
`WiFiHardware` protocol; the composition-facing binding applies the
machine's actions in their contract order.

## What is implemented

- 802.11 management frame encoding and decoding for the station's exact
  forms (authentication, association, probe, beacon, deauthentication,
  disassociation) plus the three-address non-QoS data-frame shape carrying
  EAPOL key material and connected network traffic.
  Nonzero protocol versions, both-DS frames and truncated frames are
  malformed; frames outside the implemented forms are dropped as
  unimplemented rather than interpreted.
- Information element walking with exact consumption of the frame body,
  fail-closed duplicate and overrun detection, strict RSN parsing in the
  specification's big-endian suite-selector byte order (CCMP pairwise and
  group, PSK key management, MFPC/MFPR admission, zero-count PMKID
  structure without cached keys and explicit management-cipher evidence)
  and byte-exact composition of the station's own RSN element with MFPC
  advertised.
- The WPA2 cryptographic construction end to end: PBKDF2-HMAC-SHA-1
  passphrase expansion, PRF-512 pairwise key derivation, AES-128-CMAC
  message integrity over byte-exact EAPOL frames and RFC 3394 key
  unwrap for the group key. AES is implemented from the field
  arithmetic, so no table can carry a transcription error, and every
  primitive is parity-tested against its specification document's
  published vectors.
- The MLME state machine: scan across the configured channel list with
  per-channel dwell and active probes sent from a fresh randomized
  locally-administered individual address per scan attempt. The scan tune
  action carries that address to hardware, which must admit its unicast
  probe responses while scanning; operational tuning explicitly withdraws
  the scan address before authentication. Without fresh entropy scanning
  is passive only rather than identifying the station. Candidate selection
  is deterministic (strongest signal, BSSID byte order as tie-break).
  Authentication and association attempts are bounded before the four-way
  handshake. Handshake messages
  are validated for exact shape, strictly advancing replay evidence and
  CMAC proof before anything is believed; noise is discarded and the
  stage deadline is the failure boundary, so hostile input can neither
  install a wrong key nor attribute a wrong failure. Keys are installed
  after message 3 verifies and before message 4 is emitted, so no
  unprotected data frame can leak and no protected frame can arrive
  before its key exists.
- The scan table: bounded capacity, exact lifetime aging, wholesale
  replacement of refreshed evidence and refusal of malformed frames.
  Channel evidence is band-qualified across 2.4, 5 and 6 GHz; in 2.4 GHz
  a DS-parameters element must corroborate the hardware's channel rather
  than being allowed to move evidence across frequencies, and frames
  reported on any other channel cannot enter an attempt. Supported-rate
  evidence is mandatory and strictly parsed; a network remains evidence
  even when its BSS basic-rate set is incompatible, but it is never a
  candidate unless the station implements every mandatory rate. Encoded
  BSS membership selectors in the same wire bytes are admission
  requirements, never rates: unsupported PHY/feature selectors refuse
  candidacy, and an SAE hash-to-element-only selector refuses this
  driver's hunting-and-pecking WPA3 implementation while leaving WPA2-PSK
  unaffected. Because 6 GHz requires hash-to-element even without that
  selector, WPA3 scan evidence there is likewise never a candidate until
  the derivation exists. A network is a candidate only when its own published policy
  admits the
  station's configuration: WPA2-PSK with CCMP pairwise and group. When
  protected management frames are required, the network must also
  advertise capability and BIP-CMAC-128; Open, WEP, TKIP-only and
  unknown-management-cipher networks are never candidates. Association
  responses are parsed as fixed fields plus an exact element list: their
  own mandatory rate evidence must admit the station. Ordinary non-FT
  responses correctly carry no RSN element; when one is present it may
  only carry the scan evidence's same semantic security policy. A
  contradictory or malformed answer is noise, never a downgrade path.
  WMM Parameter evidence is parsed with the same exactness: when scan
  and association-response evidence agree the association uses QoS data
  frames, the station advertises the WMM Information element in its
  request, and contradictory answers never associate. Legacy networks
  keep non-QoS data.
- Regulatory-domain evidence (`Regulatory.swift`): exact band/channel
  geometry, non-overlapping regional rules, active versus passive scan
  admission, prohibition without affirmative evidence and transmit-power
  ceilings carried into the hardware tune action. Scanning passively is
  scanning: prohibited channels are skipped, passive-only channels are
  not actively probed, and a candidate found before the final scan
  channel is explicitly tuned back before authentication traffic.
- Strict parsing of Country and Power Constraint elements: channel/power
  subbands expand through the exact band rasters with monotonic,
  non-overlapping coverage; power is signed; operating-class triplets,
  environment bytes and zero padding are validated rather than skipped.
  Scan records carry the resulting observation with the announcement.
  `powerConstrained(by:)` lets composition apply same-region evidence
  only downward against the authoritative system domain, and the MLME
  applies the same narrowing to operational tunes for the selected
  network; network bytes cannot widen permission, scanning behavior or
  transmit power, and a conflicting country is never silently preferred.
- Software CCMP for raw radios (`SoftwareCCMP.swift`): RFC 3610 CCM in
  the exact 802.11 parameterisation, masked-header AAD and nonce
  construction parity-checked against the independent Linux mac80211
  rules, correct split packet-number endianness, group/pairwise key
  selection, monotonic transmit packet numbers and fixed-width replay
  windows. The adapter is below the MLME, so unprotected scan and
  handshake traffic remains protocol traffic while protected input is
  delivered only after MIC proof and replay admission. Unicast robust
  teardown is filtered when management protection is installed.
- 802.11w validation of robust teardown frames: BIP-CMAC-128 MMIE
  shape, little-endian IPN replay discipline, header flag masking and
  truncated AES-CMAC proof for group-addressed deauthentication and
  disassociation; connected unicast teardown is believed only with the
  hardware-authenticated Protected Frame evidence when an IGTK exists.
  The IGTK installs and rotates beside the GTK.
- Connected link-quality evidence (`LinkQuality.swift`): the scan sample
  whose candidate evidence was consumed seeds the report, frames whose
  transmitter address is the associated BSSID on its channel refresh exact
  latest signal and composition-clock evidence, beacon signal is kept as a distinct
  baseline and teardown erases the report rather than leaving stale quality
  evidence. Foreign-BSS input never contributes.
- Legacy power-save protocol machinery (`PowerSave.swift`): wireless-service
  commands emit exact unprotected Null or QoS Null transition frames with
  the Power Management bit, later network data repeats the same bit, strict
  Traffic Indication Map evidence is keyed to the association ID, group
  buffering is reported only at the DTIM boundary, and buffered unicast
  retrieval is serial PS-Poll controlled by the access point's More Data
  bit. TIM bitmap-offset behavior is parity-tested against the independent
  Linux mac80211 arithmetic. Radio receiver sleep and beacon wake scheduling
  remain hardware/composition policy; this layer owns the wire contract that
  makes those transitions meaningful.
- The hardware contract and composition binding (`Hardware.swift`).
- The connected-station network interface (`Network.swift`): Tarwin's
  network ring contract on one queue, exact Ethernet to 802.11 LLC/SNAP
  translation in both directions, source-address enforcement, EAPOL
  separation, multicast filtering, contiguous and scatter transmit memory,
  bounded posted-buffer holding and byte-exact completion ownership.
  `WiFiStationInterfaceComposition` feeds each radio indication to both
  disjoint consumers and raises or lowers the interface only on the MLME's
  exact connected/key-clearing/failure actions. A real composition creates
  one `WiFiSequenceNumbers` and passes it to both the MLME and the
  interface, because non-QoS management and data frames share one 802.11
  sequence-number space.

## WPA3 personal (SAE)

`SAE.swift` implements the dragonfly exchange of WPA3 personal over ECC
group 19 (NIST P-256). Two password-element derivations exist and scan
evidence chooses between them, because the wire never carries the
choice: hash-to-element (`HashToElement.swift`) when the BSS membership
selector requires it, the band is 6 GHz or the network's extended RSN
capabilities offer it in transition mode, hunting-and-pecking only
without that evidence. Element 244 is exact singleton security evidence:
bits 0...3 of its first octet encode the capability-field length minus
one, bit 5 is the H2E capability, bytes after that encoded field are
forward-extension space, and a length running beyond the element or a
duplicate element refuses the announcement rather than letting a network
make the derivation ambiguous. The station's SAE association request
carries the one-octet element with its own H2E bit as exact security
capability evidence after the scan-driven derivation choice; WPA2
associations omit it because they carry no nonzero extended RSN
capability. H2E seeds the password under the SSID through HKDF, expands
two 48-octet candidates under the exact "SAE Hash to Element" labels,
reduces them modulo the prime as whole strings and maps each through
the simplified Shallue-van de Woestijne construction at Z = -10 with
the specification's sign discipline, adding the two images; it is
parity-tested against an independently computed reference. The
hunting-and-pecking form keeps its exact KDF/seed construction and
oddness discipline,
commit generation and validation (scalar strictly inside (1, r), element
coordinates canonical and on curve before any secret exists), the
shared-secret derivation with point-at-infinity rejection, KCK/PMK/PMKID
derivation through the specification's exact HKDF-extract and KDF
constructions, and the confirm proof in both directions. `P256.swift`
carries the prime-field and curve arithmetic itself: exact 256-bit
limbed arithmetic, bitwise long-division reduction correct for any
modulus shape, Jacobian scalar multiplication with one inversion at the
affine conversion. The MLME runs the exchange inside authentication
frames (algorithm 3): commit, anti-clogging token echo, confirm, then
association carrying the SAE key management selector and the exchange's
PMKID exactly as the specification requires. SAE candidates require
CCMP everywhere with management frame protection capability and
BIP-CMAC-128, because unprotected teardown defeats the exchange's whole
purpose; a WPA3 station never weakens itself into WPA2, and a WPA2
station is never a candidate for an SAE-only network. The exchange is
parity-tested against an independent big-integer reference
implementation written from the construction semantics (password
element, commit wire form, shared secret, KCK, PMK, PMKID and both
confirm proofs), and the full path is behaviorally tested against a
scripted access point: connection under the SAE pairwise master key,
wrong-password confirm failure, invalid scalar and off-curve element
rejection, refusal status and policy mismatch evidence.

## Enhanced open (OWE)

`OWE.swift` implements the opportunistic wireless encryption exchange of
RFC 8110 over ECC group 19 (NIST P-256), the mandatory interoperability
group: open-system authentication unchanged, then the Diffie-Hellman
exchange inside the association frames themselves. The client's key
share travels in the RFC 6090 compact representation — the x coordinate
alone — inside the extension element 255/32 with the little-endian
group. Peer key validation is exact before any secret exists: canonical
coordinate below the prime, curve right side a quadratic residue, point
at infinity rejected. Derivation is the RFC's exact construction —
HKDF-extract with the concatenated client key, access-point key and
group as salt over the shared x coordinate, HKDF-expand under the
"OWE Key Generation" label — and the PMKID is the leftmost sixteen
octets of SHA-256 over the two keys in the same order, parity-tested
against an independently computed reference vector. The four-way
handshake then runs unchanged because group 19's hash is SHA-256, the
same widths as the existing CCMP hierarchy. Failure boundaries follow
the RFC's own distinction: a response without a key share is discarded
(the driver never performs PMK caching), while a present key that fails
validation — wrong group, non-canonical or non-residue coordinate —
fails the association exactly and immediately. OWE is a distinct scan
policy, never a downgrade in either direction: candidates require CCMP
everywhere with management-protection capability and BIP-CMAC-128, the
SAE hash-to-element constraints do not apply because no password element
exists, and 6 GHz enhanced open is admitted rather than excluded.

## What is not yet implemented

- A specific radio: no hardware family binding exists yet. The contract
  is written so one binding (an ath9k-class or iwlwifi-class chipset, or
  the USB dongles the USB host driver already serves) supplies tuning,
  transmission and key installation without changing any decision.
- A specific hardware cryptography binding. `SoftwareCCMP.swift` now
  implements the complete CCMP construction in the driver for radios that
  expose a raw physical data plane: RFC 3610 AES-CCM-128 with the 802.11
  thirteen-octet nonce, masked-header AAD, split packet-number encoding,
  key identifiers, encapsulation/decapsulation and fixed-width replay
  windows. `WiFiSoftwareCCMPRadio` adapts that implementation to the same
  `WiFiHardware` contract without changing the MLME or network interface,
  so a radio with silicon CCM can still use the hardware-cryptography
  binding while a raw radio uses software CCMP. Broadcast robust
  management frames cannot use CCMP, so the adapter validates their BIP
  MMIE as the radio boundary requires and the decision core repeats the
  proof as defence in depth.
- Roaming, Wi-Fi 6/6E/7 multi-link operation, enterprise authentication
  and wake-on-wireless beyond the generic interface's wake
  pattern representation. Radio sleep scheduling is likewise absent until a
  hardware binding exists; the MLME and network path implement the legacy
  power-save wire protocol beneath it. Registration with DeviceKit is
  present as the `NetworkInterface` endpoint shape, but no radio-family
  node driver can publish it until a first hardware binding exists.

## Tests

`WiFiDriverTests` covers the published specification vectors of every
cryptographic primitive (including RFC 3610 AES-CCM for CCMP), frame and
element round trips and malformed-input refusal, software-CCMP wire
construction, proof-before-delivery, key rotation and fixed-window replay
behavior, network-ring translation/ownership/filtering behavior, scan-table
behavior including capacity and aging at scale, and
the full handshake against a scripted access point whose half is computed
independently through the same constructions: message shape, replay
discipline, tampered-proof discard with deadline failure, key installation
ordering, required-IGTK admission and the connected-state teardown on
deauthentication. BIP uses the published IEEE Std 802.11-2012 M.9.1
broadcast-deauthentication vector, independently checked through OpenSSL,
plus tamper, replay, wrong-key and header-masking behavior; connected
unicast teardown tests prove plaintext is noise once an IGTK exists while
hardware-authenticated protected evidence is honored. Regulatory tests
cover band-qualified frequencies and scan admission, strict mandatory
rate evidence and basic-rate admission, strict Country and Power
Constraint parsing, signed subband power, exact scan-record exposure,
same-channel operational retuning, power-only narrowing and bounded repeat
behavior. Suite-selector byte order and IGTK KDE shape are byte-exact
parity tests against the specification and hostap fixture forms.
