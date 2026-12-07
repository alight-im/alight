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

        DocText(#"""
        The candidate rule is the network's own policy applied to itself. A network is a candidate only when its RSN element publishes CCMP pairwise and group ciphers with pre-shared-key management. When it requires protected management frames, it must also publish capability and BIP-CMAC-128, the one management cipher the driver implements. An open network with the right name is not a weaker version of the network; it is a different network, and the driver never joins it as though it were the configured one. A network demanding an unknown management cipher is refused at selection rather than joined unprotected against its stated policy.
        """#)

        DocText("Fail-closed parsing as a security boundary").docHeading(1).tocID("parsing")

        DocText(#"""
        Everything the radio delivers is hostile until parsed. Frame decoding rejects nonzero protocol versions, frames with both distribution-system bits set and any truncation; frames outside the implemented forms are dropped as unimplemented rather than interpreted by proximity. Element walking must consume a frame body exactly. RSN suite selectors are parsed in their transmitted OUI-order byte form — 00-0f-ac followed by the suite type — rather than as host-endian integers; that byte order is parity-tested because self-consistent little-endian code would silently reject every real network. The parser admits the zero-length PMKID count because it is structural padding in real elements, but no cached PMKID entries: opportunistic key caching is state outside the driver's contract and accepting it silently would make the implemented handshake mean less than it appears to.
        """#)

        DocText(#"""
        Protected management frames divide at the addressing boundary. Unicast robust management frames are protected with the pairwise cipher in the radio; the hardware contract requires that boundary to authenticate them before delivery. Group-addressed deauthentication and disassociation cannot use the pairwise key, so they carry a BIP MMIE the decision core validates itself.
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
        Networks rotate the group temporal key while stations are connected, so the group key handshake is part of the connection's steady state rather than a corner case. Its discipline is the four-way handshake's discipline applied again: strict monotonic replay evidence on a counter of its own, CMAC proof before belief, key unwrap integrity, and replacement of the group key in the hardware before the acknowledgement is emitted. A tampered or replayed rotation is noise and disturbs nothing. Teardown is a separate rule: because WPA2 personal has no protected management frames, deauthentication and disassociation are unauthenticated by construction, yet they are also the network's only way to end a link. The machine follows the specification and ends the connection with the exact reason code, so a forged teardown can deny service but can never redirect, downgrade or corrupt the association; key material is cleared on the same action boundary.
        """#)

        DocText(#"""
        The supplicant nonce is drawn from composition-supplied hardware entropy, never derived from handshake-visible material. Deriving it from the ANonce or addresses would let a replayed message 1 reproduce the nonce and collapse the handshake's freshness. A composition without entropy simply never completes a handshake, which is again the honest direction to fail.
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

        DocText("What remains").docHeading(1).tocID("remaining")

        DocText(#"""
        Protected action frames beyond the teardown forms, beacon protection, the 5 and 6 GHz bands with their regulatory evidence, roaming, native multicast filtering and an actual chipset binding remain open. Hash-to-element password derivation, the remaining groups and anti-clogging token service beyond echoing are refinements of the implemented exchange rather than new machinery. Each addition is additive: the machine's states, the parsing discipline, the connected-interface boundary and the hardware contract are shaped so they arrive without disturbing what the handshake and network data path already prove.
        """#)
    }
}
