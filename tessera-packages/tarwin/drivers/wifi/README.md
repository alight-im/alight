# WiFiDriver

The Wi-Fi station driver decision core (Tarwin.md sections 4.2 and 21.4).

`WiFiDriver` implements everything a WPA2 personal station decides:
scan evidence and aging, candidate selection, open-system authentication,
association, the complete four-way handshake of the RSN key hierarchy
and 802.11w broadcast management-frame protection with exact proof
discipline. The hardware-facing boundary is the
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
  per-channel dwell, deterministic candidate selection (strongest
  signal, BSSID byte order as tie-break), bounded authentication and
  association attempts, then the four-way handshake. Handshake messages
  are validated for exact shape, strictly advancing replay evidence and
  CMAC proof before anything is believed; noise is discarded and the
  stage deadline is the failure boundary, so hostile input can neither
  install a wrong key nor attribute a wrong failure. Keys are installed
  after message 3 verifies and before message 4 is emitted, so no
  unprotected data frame can leak and no protected frame can arrive
  before its key exists.
- The scan table: bounded capacity, exact lifetime aging, wholesale
  replacement of refreshed evidence and refusal of malformed frames.
  A network is a candidate only when its own published policy admits
  the station's configuration: WPA2-PSK with CCMP pairwise and group.
  When protected management frames are required, the network must also
  advertise capability and BIP-CMAC-128; Open, WEP, TKIP-only and
  unknown-management-cipher networks are never candidates.
- 802.11w BIP-CMAC-128 validation of group-addressed deauthentication
  and disassociation frames: exact MMIE shape, little-endian IPN replay
  discipline, header flag masking, truncated AES-CMAC proof and
  installation/rotation of the IGTK beside the GTK.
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
group 19 (NIST P-256): the hunting-and-pecking password element
derivation with exact KDF/seed construction and oddness discipline,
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

## What is not yet implemented

- The 5 GHz and 6 GHz bands and their regulatory-domain evidence.
- A specific radio: no hardware family binding exists yet. The contract
  is written so one binding (an ath9k-class or iwlwifi-class chipset, or
  the USB dongles the USB host driver already serves) supplies tuning,
  transmission and key installation without changing any decision.
- CCMP encryption of data traffic and unicast robust management frames
  itself; the hardware contract installs keys into the radio, which is
  where those ciphers belong for every chipset family with hardware
  cryptography. Broadcast robust management frames cannot use CCMP, so
  their BIP MMIE validation is implemented in the decision core.
- Roaming and power-save beyond the hardware contract. Registration with
  DeviceKit is present as the `NetworkInterface` endpoint shape, but no
  radio-family node driver can publish it until a first hardware binding
  exists.

## Tests

`WiFiDriverTests` covers the published specification vectors of every
cryptographic primitive, frame and element round trips and malformed-input
refusal, network-ring translation/ownership/filtering behavior, scan-table
behavior including capacity and aging at scale, and
the full handshake against a scripted access point whose half is computed
independently through the same constructions: message shape, replay
discipline, tampered-proof discard with deadline failure, key installation
ordering, required-IGTK admission and the connected-state teardown on
deauthentication. BIP uses the published IEEE Std 802.11-2012 M.9.1
broadcast-deauthentication vector, independently checked through OpenSSL,
plus tamper, replay, wrong-key and header-masking behavior. Suite-selector
byte order and IGTK KDE shape are byte-exact parity tests against the
specification and hostap fixture forms.
