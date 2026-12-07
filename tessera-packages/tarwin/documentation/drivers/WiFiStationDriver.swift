import DocKit

/// Conceptual documentation for the Wi-Fi station driver's decision core:
/// how scan evidence, association and the WPA2 four-way handshake compose,
/// and why the failure boundaries sit where they do.
@DocPage(title: "Wi-Fi station driver", path: "tarwin/drivers/wifi-station")
enum WiFiStationDriver {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's networking section requires Wi-Fi association and authentication to live in the driver and its services, with the kernel seeing only interfaces. The Wi-Fi driver therefore splits along a strict line: everything physical belongs to the radio hardware, and everything that decides belongs to the driver's machine. The machine is a pure decision core over frames, time and scan evidence; a specific chipset family binds beneath it through the `WiFiHardware` contract without changing one decision.
        """#)

        DocText("Evidence before commitment").docHeading(1).tocID("evidence")

        DocText(#"""
        A scan table is the driver's only memory of the radio environment, and everything in it ages. Beacons and probe responses refresh exactly one record keyed by BSSID; a network the station can no longer hear stops being a candidate after the record's lifetime, whether or not anything ever explicitly says it went away. Selection is deterministic: among candidates whose published policy admits the configuration, the strongest signal wins and byte order of the BSSID breaks ties, so two stations holding identical evidence make the identical choice.
        """#)

        DocText("Scanning is not identification").docHeading(1).tocID("scan-privacy")

        DocText(#"""
        A directed active probe must not make the scan itself a tracking beacon. Each scan attempt draws a fresh random individual address, forces the locally-administered bit and clears the group bit, and uses that address as the probe transmitter; the permanent station address appears only when the machine commits to authentication. Scan tuning carries the randomized address across the hardware contract so the radio can admit unicast probe responses to it, and operational tuning explicitly withdraws that admission before authentication traffic. If fresh entropy is unavailable the machine scans passively rather than falling back to the permanent address: loss of active discovery is honest degradation, while a privacy-losing probe is not. Behavioral tests prove the emitted probe and scan-tune evidence carry the same randomized address, separate scan attempts draw distinct addresses, the operational retune clears the admission and missing entropy suppresses the probe rather than changing its identity.
        """#)

        DocText(#"""
        The candidate rule is the network's own policy applied to itself. Rate evidence is part of that policy before security is even considered: the Supported Rates element is mandatory scan evidence, duplicate and reserved rate bytes are malformed, and every rate marked as a BSS basic rate must be one the station implements. A network requiring an unsupported basic rate remains visible evidence — useful for distinguishing a heard but incompatible network from silence — but is never a candidate; optional network-only rates do not exclude it because the station need never use them. Wire values 120 through 127 in the same elements are BSS membership selectors rather than rates. Unsupported PHY and feature selectors refuse candidacy, and an SAE hash-to-element-only selector refuses this driver's hunting-and-pecking WPA3 implementation while leaving WPA2-PSK unaffected. Six gigahertz requires hash-to-element even without that selector, so WPA3 scan evidence there is likewise never a candidate until the derivation exists. A candidate must then publish CCMP pairwise and group ciphers with pre-shared-key management in its RSN element. When it requires protected management frames, it must also publish capability and BIP-CMAC-128, the one management cipher the driver implements. An open network with the right name is not a weaker version of the network; it is a different network, and the driver never joins it as though it were the configured one. A network demanding an unknown management cipher is refused at selection rather than joined unprotected against its stated policy. The association response is then held to the same boundary: its trailing element list must parse exactly, its own Supported Rates evidence must admit the station. Ordinary non-FT responses correctly carry no RSN element; when one is present it may only carry the scan evidence's same semantic security policy. A contradictory or malformed answer is noise rather than a downgrade path. WMM Parameter evidence follows the same boundary: the station advertises WMM Information only when scan evidence says the network is QoS-capable, the association response must repeat that exact capability, and agreement selects QoS data frames for EAPOL and network traffic. A legacy network without WMM keeps non-QoS data; contradictory evidence never associates.
        """#)

        DocText("Bands, channels and regulatory evidence").docHeading(1).tocID("regulatory")

        DocText(#"""
        A channel number alone is not evidence: channel 1 exists in both 2.4 and 6 GHz. The driver therefore carries band-qualified `WiFiChannel` values through scan configuration, hardware tuning, radio indications and scan-table records. Its frequency relations are the wireless contract's own numbering — 2.4 GHz channel 1 at 2412 MHz, 5 GHz channel 36 at 5180 MHz and 6 GHz channel 1 at 5955 MHz — and invalid primary-channel shapes are unrepresentable rather than filtered later. Hardware channel evidence is authoritative during scanning: a frame reported on a channel other than the one just tuned cannot refresh the table, and in 2.4 GHz a DS-parameters element must corroborate that hardware evidence instead of moving the network across frequencies.
        """#)

        DocText(#"""
        Regulatory policy is explicit composition evidence, not a database hidden in the driver. A `WiFiRegulatoryDomain` is a set of non-overlapping band intervals saying whether active probing is permitted, passive listening is required or the channel is prohibited, together with the transmit-power ceiling hardware must enforce. Channels without affirmative evidence are prohibited. The conservative world domain actively scans only 2.4 GHz channels 1...11, listens passively on 12 and 13, and requires explicit regional evidence before using 5 or 6 GHz. Passive scanning remains scanning: the radio tunes and dwells, but no probe is transmitted. When a candidate was heard before the scan's final channel, the machine emits an explicit operational tune back to the candidate's channel before authentication, because association traffic may not rely on incidental radio state.
        """#)

        DocText(#"""
        Network announcements can nevertheless carry regulatory facts, and those facts are parsed exactly rather than ignored or trusted. The Country element is validated as its wire union: channel/power subbands, monotonic non-overlapping channel expansion, signed power bytes, operating-class triplets with bounded coverage classes, the specification's zero padding shape and the environment byte. The Power Constraint element is one byte and subtracts from the Country ceiling. Scan records carry the resulting `WiFiRegulatoryObservation` as part of the exact announcement that supplied it; malformed or duplicated evidence rejects the announcement rather than leaving partial compliance state behind.
        """#)

        DocText(#"""
        Observation is not authority. A network-controlled Country element never widens the system domain, never makes a prohibited channel available, never turns passive scanning into active scanning and never raises a power ceiling. `powerConstrained(by:)` applies only a same-region observation and only downward: where both authorities carry a ceiling the lower one survives, and channels the announcement omits keep the system rule because one beacon is not proof that the whole regional domain lacks them. The MLME uses the same query when it tunes for association traffic, so a lower ceiling and power constraint are enforced even when scanning ended on the operational channel, while a higher advertised value changes nothing. A foreign region returns no narrowed domain at all, leaving conflict handling to composition policy. Operating-class triplets are preserved but cannot supply power because they carry no power byte; the driver does not reconstruct one from a mutable regional database. This is the boundary at which regulatory information enters the system without turning the loudest access point into location evidence.
        """#)

        DocText("Fail-closed parsing as a security boundary").docHeading(1).tocID("parsing")

        DocText(#"""
        Everything the radio delivers is hostile until parsed. Frame decoding rejects nonzero protocol versions, frames with both distribution-system bits set and any truncation; frames outside the implemented forms are dropped as unimplemented rather than interpreted by proximity. Element walking must consume a frame body exactly. RSN suite selectors are parsed in their transmitted OUI-order byte form — 00-0f-ac followed by the suite type — rather than as host-endian integers; that byte order is parity-tested because self-consistent little-endian code would silently reject every real network. The parser admits the zero-length PMKID count because it is structural padding in real elements, but no cached PMKID entries: opportunistic key caching is state outside the driver's contract and accepting it silently would make the implemented handshake mean less than it appears to.
        """#)

        DocText(#"""
        Protected management frames divide at the addressing boundary. Unicast robust management frames are protected with the pairwise cipher in the radio; the hardware contract requires that boundary to authenticate them before delivery and to preserve the Protected Frame bit as evidence. Once an IGTK exists, the MLME independently requires that evidence before believing a connected unicast teardown, so plaintext spoofing cannot bypass a radio mistake. Group-addressed deauthentication and disassociation cannot use the pairwise key, so they carry a BIP MMIE the decision core validates itself.
        """#)

        DocText("The four-way handshake's proof discipline").docHeading(1).tocID("handshake")

        DocText(#"""
        The handshake exists to prove both sides hold the pairwise master key without transmitting it. Its security rests on three disciplines the machine enforces exactly. First, replay evidence: the authenticator's counter must strictly advance across the messages the machine validates, so a recorded handshake cannot be replayed into a fresh one. Second, message integrity: AES-128-CMAC is computed over the byte-exact EAPOL frame with the MIC field zeroed, and verification happens before anything in the message is believed. Third, key-data protection: the group key is accepted only inside its RFC 3394 key wrap under the derived key-encryption key, where a single flipped bit destroys the integrity register and the whole unwrap.
        """#)

        DocText(#"""
        Equally important is what failure means. A message failing shape, replay or cryptographic proof is discarded as noise; it is never fatal by itself. The stage deadline is the handshake's only failure boundary. This ordering prevents two distinct attacks: noise cannot install a wrong key, because nothing is believed without proof; and noise cannot manufacture a wrong failure attribution either, because the machine never declares the handshake failed on the basis of input it cannot authenticate. The cost is that a real refusal takes up to one handshake timeout to surface, which is the honest price of not trusting unauthenticated evidence.
        """#)

        DocText(#"""
        Key installation ordering is part of the construction. The pairwise and group keys are installed into the hardware after message 3 verifies and before message 4 is emitted. Earlier, and the keys exist before proof; later, and the network's first protected frame could arrive before its key does. The machine emits the installation, the reply and the connection notification as one ordered action group, and the composition binding applies actions in order without resequencing.
        """#)

        DocText("Two ways to find the password element").docHeading(1).tocID("h2e")

        DocText(#"""
        WPA3's dragonfly exchange begins from a password element, and there are two standardised ways to derive it. Hunting-and-pecking loops a seeded search until the candidate lands on the curve; the iteration count depends on the password, which is timing evidence an observer can turn into offline-dictionary advantage. Hash-to-element removes the secret-dependent control flow entirely: the password is seeded under the network's SSID with HKDF, expanded into two wide candidates under the construction's exact labels, reduced modulo the field prime as whole strings and mapped onto the curve by the simplified Shallue-van de Woestijne construction, whose output is a curve point for every input. Adding the two independent images keeps the encode a random-oracle construction rather than a reversible map.
        """#)

        DocText(#"""
        The wire never carries which derivation a side used — each party derives by its own evidence and the exchange simply fails at proof time when they disagree, exactly like a wrong password. That makes the choice itself a security-critical piece of scan-evidence interpretation rather than a negotiation: hash-to-element is mandatory when the BSS membership selector 123 requires it and everywhere in 6 GHz, while legacy bands without the selector keep hunting-and-pecking, the interoperable baseline every deployed SAE network admits. Because the exchange above the element is byte-identical either way, the whole choice is one initialiser of the same decision object; behavioral tests pin both directions — a network advertising the selector connects only when the station derives by hash-to-element, and an unmarked network still connects by hunting-and-pecking.
        """#)

        DocText("Cryptographic provenance").docHeading(1).tocID("crypto")

        DocText(#"""
        The driver implements its own SHA-1, HMAC, PBKDF2, AES-128, CMAC and key wrap rather than importing a cryptographic library. This is deliberate scope, not preference: the handshake's integrity is the driver's own security contract, and the constructions involved are small, fixed-shape and fully pinned by published vectors. AES is computed from the field arithmetic at module initialisation so no table can carry a transcription error, and every primitive is parity-tested against its specification document's vectors: FIPS 180-4 and 197, RFC 2202, RFC 3394, RFC 4493 and the canonical 802.11 passphrase expansion.
        """#)

        DocText("Broadcast management frame protection").docHeading(1).tocID("bip")

        DocText(#"""
        BIP-CMAC-128 is a proof construction, not encryption. The final eighteen bytes of a group-addressed robust frame are the MMIE: element header, little-endian key identifier, little-endian forty-eight-bit packet number and the first eight bytes of AES-CMAC. The MIC input is twenty bytes of authenticated header data — frame control with Retry, Power Management and More Data masked, then the three addresses — followed by the management body and the MMIE with only its MIC bytes zeroed. The implementation follows IEEE Std 802.11-2012 annex M.9.1 exactly and is parity-tested against that published broadcast-deauthentication vector, independently recomputed through OpenSSL.
        """#)

        DocText(#"""
        The IGTK arrives in the same authenticated key-data plaintext as the GTK, in the 00-0f-ac type 9 KDE with its initial packet number. A network that negotiated management protection but omits that key never reaches the connected state. Once installed, the packet number is strict replay evidence: a valid frame must advance it, a stale or replayed frame is noise, and a bit-flipped MIC proves nothing. Only after that proof does the deauthentication or disassociation reason end the connection. The denial-of-service resistance this buys is exactly broadcast teardown resistance; it does not make management frames confidential.
        """#)

        DocText("Group key rotation").docHeading(1).tocID("gtk-rotation")

        DocText(#"""
        Networks rotate the group temporal key while stations are connected, so the group key handshake is part of the connection's steady state rather than a corner case. Its discipline is the four-way handshake's discipline applied again: strict monotonic replay evidence on a counter of its own, CMAC proof before belief, key unwrap integrity, and replacement of the group key in the hardware before the acknowledgement is emitted. A tampered or replayed rotation is noise and disturbs nothing. Teardown is a separate rule: where management protection was not negotiated, deauthentication and disassociation are unauthenticated by construction yet are also the network's only way to end a link. The machine follows the specification and ends the connection with the exact reason code, so a forged teardown can deny service but can never redirect, downgrade or corrupt the association; key material is cleared on the same action boundary. Where management protection was negotiated, robust teardown must instead carry its pairwise-CCMP or BIP proof described above.
        """#)

        DocText(#"""
        The supplicant nonce is drawn from composition-supplied hardware entropy, never derived from handshake-visible material. Deriving it from the ANonce or addresses would let a replayed message 1 reproduce the nonce and collapse the handshake's freshness. A composition without entropy simply never completes a handshake, which is again the honest direction to fail.
        """#)

        DocText("Software CCMP at the radio boundary").docHeading(1).tocID("software-ccmp")

        DocText(#"""
        CCMP is not optional merely because a particular radio lacks a CCM engine. The driver now implements it in software behind a raw-radio adapter: RFC 3610 AES-CCM-128 in the exact 802.11 parameterisation, with the thirteen-octet nonce built from priority or management evidence, transmitter address and a monotonic 48-bit packet number. The authenticated data is the masked MAC header, not the convenient header as transmitted: retry, power-management and more-data bits are removed because retransmission may legitimately change them, the protected bit is forced, sequence-number bits are masked while fragment evidence remains, and only the traffic identifier of QoS control participates. Those rules are byte-exact parity with the independent Linux mac80211 construction; a mistake there would not be a compatibility detail, it would mean proving a different frame from the one on the air.
        """#)

        DocText(#"""
        The adapter sits below the MLME rather than inside it. Key installation is local and total, unprotected scan and handshake traffic remains the protocol's unprotected traffic, and a protected frame reaches the decision core only after MIC proof, correct pairwise or group key selection and replay-window admission. Reordered frames inside the fixed sixty-four-position window may arrive once; repeats and older evidence are noise. Group-key rotation retires exactly the group window, while association teardown erases every key and window. None of this changes the MLME, the network interface or a future silicon cryptography binding: they see the same `WiFiHardware` contract either way.
        """#)

        DocText(#"""
        Management protection remains two distinct constructions. Unicast robust management frames are ordinary CCMP-protected frames and therefore benefit from the adapter's MIC and replay discipline. Group-addressed teardown cannot use the pairwise cipher and is not encrypted at all; it instead carries a BIP MMIE that the adapter validates before delivery as the hardware contract requires, while the decision core repeats the proof as defence in depth. Once management protection is installed the adapter also performs the first filter against plaintext unicast robust teardown. Neither layer substitutes for the other: the adapter is the radio boundary, and the MLME remains responsible for what teardown evidence may do to the machine.
        """#)

        DocText("The connected interface boundary").docHeading(1).tocID("network-interface")

        DocText(#"""
        Connection is not the end of the driver's responsibility; it is the point at which a network interface can exist honestly. The connected station publishes the `NetworkInterface` shape used by every Tarwin network driver: one queue's A.4 ring pair, exact epoch validation, a fixed six-byte station address, an MTU derived from the largest Ethernet frame, link state, statistics and receive-filter control. The kernel and network stack never see association, scanning or key material; those remain inside the driver composition.
        """#)

        DocText(#"""
        The data plane translates rather than tunneling blindly. An outbound Ethernet frame is copied out of client memory, its source is required to be the station's own address, EAPOL is refused because key traffic belongs to the MLME, and the remaining frame is encapsulated in the 802.11 LLC/SNAP form before one complete MAC frame is handed to the radio. In the ToDS three-address form address one is the access point, address two the station and address three the Ethernet destination. The emitted header already carries the Protected Frame bit because header evidence belongs to the driver even when the radio performs CCMP. The radio owns FCS, airtime access, retransmission, duplicate detection and encryption. Transmit completion therefore means exactly what Tarwin's network ring means: the driver has accepted or copied the memory and the client may reuse it. It is not a claim that the access point acknowledged the frame, because no Ethernet interface can honestly make that claim.
        """#)

        DocText(#"""
        Inbound decrypted data follows the inverse proof. Only protected, unfragmented FromDS data frames whose transmitter is the associated BSSID enter the network path. Address one becomes the Ethernet destination, address three the Ethernet source and the SNAP header must demultiplex to a real EtherType. EAPOL is separated even after connection so a group-key rotation cannot be mistaken for application traffic. Unicast to the station and broadcast always pass; multicast follows the interface filter exactly, with software enforcement until a hardware family supplies a native multicast filter. Frames wait only in posted network-stack buffers. If no buffer is posted they are held in a capacity-bounded oldest-first queue; once that capacity is full, excess input is dropped and counted. Bounded loss is the correct network behavior here: unbounded driver memory is not.
        """#)

        DocText(#"""
        Link quality follows the same evidence discipline. A connection begins with the scan sample whose candidate evidence it consumed rather than a fabricated neutral value. Thereafter only frames whose transmitter address is the associated BSSID on the association channel refresh the report; foreign-BSS input never does, even when louder. This is link evidence, never cryptographic proof of origin. The latest sample and the beacon baseline are distinct because beacons are the periodic measurement a wireless service can compare over time while data and management traffic may be intermittent. Both carry composition-clock timestamps and a saturating sample count, and teardown erases the report outright. Stale or zero-dBm placeholder quality would be capability evidence the radio did not supply.
        """#)

        DocText(#"""
        The endpoint wrapper exists because radio indications, ring wakeups and network-stack calls are independent events. It serializes the inner data path under one lock, so ordering, counters and ring ownership are the result of one loop even when those events arrive concurrently. The wrapper is deliberately thin: every translation, validation and ownership decision remains in the testable inner data path.


        Station composition keeps demultiplexing equally explicit. Every indication is offered first to the MLME and then to the network path; the consumers are disjoint because EAPOL and management evidence never become network payload and ordinary data is noise to the MLME. Only the machine's emitted edges change interface state: `.connected` raises it, while key clearing or terminal failure lowers it. The composition never infers link state from traffic, silence or signal strength, so an unauthenticated frame cannot manufacture a network interface transition.

        The two producers also share one sequence-number object. Non-QoS 802.11 traffic has a global counter across management and data, not one independent counter per subsystem. Independent counters would make the first post-handshake data frames collide with probe, authentication and EAPOL evidence still inside the receiver's duplicate-detection window. `WiFiSequenceNumbers` is therefore lock-protected composition state passed to both the MLME and the network path; allocation order follows the serialized station composition exactly.
        """#)


        DocText("WPA3 personal: proof of the password, not the password").docHeading(1).tocID("sae")

        DocText(#"""
        WPA2's pairwise master key is a deterministic expansion of the passphrase: anyone who records one handshake can test password guesses against it forever. WPA3 personal replaces that arrangement with simultaneous authentication of equals, a dragonfly exchange in which the passphrase only seeds a password element on the P-256 curve and the pairwise master key falls out of fresh randomness both sides contribute. The driver's exchange is symmetric by construction — the same object computes either party's half, because the protocol itself is — and everything it believes arrives through exact wire validation: the peer scalar must lie strictly inside (1, r), the peer element's coordinates must be canonical and on the curve, and the shared point at infinity is rejection rather than a key. A wrong password and an active attacker are indistinguishable by design, and both fail the same way: the confirm proof does not verify, nothing is believed, and the authentication deadline is the failure boundary.
        """#)

        DocText(#"""
        The arithmetic is the driver's own, for the same reason AES is: the exchange is the security contract. The prime field is exact 256-bit limbed arithmetic with bitwise long-division reduction — the specification of division itself, correct for any modulus shape rather than tuned to one prime — and scalar multiplication runs in Jacobian coordinates so the 256-bit ladder costs one inversion at the final affine conversion instead of one per step. Because a transcription error in any of this would produce a station that cannot prove anything, the construction is parity-tested end to end against an independent big-integer reference implementation: password element coordinates, commit wire bytes, the shared secret, the key confirmation key, the pairwise master key and its identifier, and both directions of the confirm proof.
        """#)

        DocText(#"""
        The exchange is not decoration beside the association; it is bound into it. The association request carries the SAE key management selector and the exchange's PMKID, so the access point can bind the association to the exact protocol instance that proved the password, and the handshake's message 2 carries the same SAE selector inside the proof of consistency. Candidate selection treats the policies as distinct in both directions: a WPA3 station never weakens itself into a WPA2 network, a WPA2 station is never a candidate for an SAE-only network, and an SAE network without management frame protection is refused outright, because unprotected teardown would defeat the exchange's entire purpose.
        """#)

        DocText("Power save is wire state before it is radio state").docHeading(1).tocID("power-save")

        DocText(#"""
        Legacy power saving begins as an access-point-visible protocol state, not as a hardware low-power mode. A Null function data frame — QoS Null on a WMM association — carries the Power Management bit that says which mode the station enters after that frame exchange. The driver emits that exact transition once per service command, never as repeated traffic, and afterwards every network data frame repeats the same bit because otherwise later traffic would contradict the state the access point was told. Those null transition frames are unprotected even inside an RSNA: they carry no MSDU, and the independent mac80211 construction treats the same frame as do-not-encrypt. A forged transition can deny service, but it cannot expose or rewrite payload traffic.
        """#)

        DocText(#"""
        While dozing, beacon evidence is interpreted by association rather than by noise or traffic volume. The Traffic Indication Map is strictly parsed: a zero DTIM period or a count outside the period is malformed, the group-traffic bit means buffered multicast only at the DTIM boundary, and the compressed bitmap offset is wire arithmetic rather than a convenient zero-based array index. That arithmetic is parity-tested against Linux's `bitmapControl & 0xfe` rule. When the bit for this association identifier appears, retrieval is serial PS-Poll: one sixteen-byte control frame, no duplicate while the retrieval is outstanding, the next poll only when a retrieved frame's More Data bit says another frame remains, and retrieval closed when that bit clears. Radio sleep, beacon wake timing and dynamic timeout policy stay with the hardware composition because only it knows receiver power and wake latency; what this layer guarantees is that entering, leaving and retrieving are exact protocol behavior rather than side effects of traffic.
        """#)

        DocText("What remains").docHeading(1).tocID("remaining")

        DocText(#"""
        Protected action frames beyond the teardown forms, beacon protection, operating-class regulatory power interpretation where a composition carries the normative tables, roaming, Wi-Fi 6/6E/7 multi-link operation, OWE, enterprise authentication, wake-on-wireless integration, native multicast filtering and an actual chipset binding remain open. Radio sleep scheduling joins the implemented power-save wire machine only with that binding. Hash-to-element password derivation, the remaining groups and anti-clogging token service beyond echoing are refinements of the implemented exchange rather than new machinery. Each addition is additive: the machine's states, the parsing discipline, the connected-interface boundary and the hardware contract are shaped so they arrive without disturbing what the handshake and network data path already prove.
        """#)
    }
}
