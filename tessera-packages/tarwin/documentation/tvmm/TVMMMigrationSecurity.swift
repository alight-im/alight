import DocKit

/// Conceptual security architecture for live-migration key provisioning and
/// the confidential byte-stream transport.
@DocPage(title: "TVMM migration security", path: "tarwin/tvmm/migration-security")
enum TVMMMigrationSecurity {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Live migration moves two kinds of authority at once. Memory and stopped-state frames move the machine's bytes, while the control plane moves the decision about which host owns the machine. TVMM keeps those meanings separate and then composes them without weakening either one: canonical migration frames are exact, TVMA envelopes authenticate the frame and its stream position, provisioned keys bind one migration attempt, and the confidential transport hides the complete envelopes from the network.
        """#)

        DocText("Attempt transcript").docHeading(1).tocID("attempt-transcript")

        DocText(#"""
        Key provisioning begins outside the migration implementation, on Tessera's already authenticated host-to-host control channel. That channel supplies a thirty-two byte exporter secret and the identities it has authenticated. TVMM does not treat a host name, address, certificate field or user-supplied string as identity evidence. The migration attempt transcript is a fixed canonical byte string containing the epoch, a digest of the machine identity, digests of the source and destination host identities and a fresh attempt nonce.
        """#)

        DocText(#"""
        The transcript is HKDF salt evidence, not metadata attached afterwards. HKDF input key material is the channel exporter; expansion labels separate migration-frame authentication from confidential transport. Changing the machine, either host, the epoch or the attempt nonce therefore changes every derived bit. The same exporter secret reused for a different attempt cannot produce the same keys, and a key cannot be transplanted into another host pair even if the migration epoch matches.
        """#)

        DocText(#"""
        Freshness is explicit because migration retries are normal. A bounded provisioning ledger admits one exact transcript digest only once. A retry after abandonment or transport loss must carry fresh attempt randomness rather than silently re-provisioning the same key. Ledger capacity exhaustion is a refusal, not eviction: deleting old freshness evidence would let an operator mistake replayed setup for a new migration.
        """#)

        DocText("Independent cryptographic duties").docHeading(1).tocID("independent-duties")

        DocText(#"""
        The TVMA layer remains the migration protocol's own authentication boundary. It binds the memory, stopped-state or control stream, direction, epoch, sequence and complete canonical inner frame before any receiver interprets it. This check still matters inside encryption: it prevents a correctly connected peer or a future composing layer from transplanting bytes between migration streams even when the network transport is honest.
        """#)

        DocText(#"""
        The confidential transport has a different duty. It protects complete plaintext records, normally whole TVMA envelopes, with ChaCha20 encryption and then authenticates the exact header and ciphertext with HMAC-SHA256. Encryption keys and transport-authentication keys are separate HKDF outputs. Source-to-destination and destination-to-source directions use independent keys, and every replacement connection number expands fresh keys. The transport never inspects migration payloads, reorders migration streams or substitutes its sequence for the migration sequence.
        """#)

        DocText("Ordering and failure").docHeading(1).tocID("ordering-failure")

        DocText(#"""
        Confidential transport input is length framed and bounded before allocation. The largest plaintext is the largest complete TVMA migration envelope. Reassembly does not scan for magic bytes; it consumes the ordered stream by length, so work remains proportional to supplied bytes rather than migration history. A partial frame at stream end is a truncation failure, never an implicit clean shutdown.
        """#)

        DocText(#"""
        A receiver authenticates header and ciphertext before releasing plaintext and then requires the exact next sequence for that direction and connection. A replay, gap, reorder, reflection toward the wrong endpoint role, tag mismatch or malformed header poisons the connection's input. Migration recovery uses a freshly keyed replacement connection and the migration control plane's positions evidence; it does not continue after ambiguous bytes on the old connection.
        """#)

        DocText(#"""
        Layering is deliberate redundancy with distinct failure meanings. A network bit flip is a confidential-transport authentication failure before plaintext exists. A validly encrypted but transplanted migration envelope can still fail TVMA authentication, stream direction, epoch or sequence. Ownership records remain impossible to invent merely by copying ciphertext because the control record is inside both authentication domains and because its commit or abort effect is tied to the migration session phase.
        """#)

        DocText("Endpoint composition").docHeading(1).tocID("endpoint-composition")

        DocText(#"""
        The monitor-facing composition is a confidential endpoint rather than a pair of loosely coupled objects. Source data-plane emission methods are the migration session's own precopy, dirty-pass and stop-and-copy operations, but every byte array their callbacks receive is already a TVMS ciphertext frame. Inbound ciphertext is authenticated and exactly ordered before any plaintext reaches the migration endpoint; only then does TVMA authentication and memory, stopped-state or control interpretation run. This ordering means a network peer cannot choose even the shape of the migration parser input. The boundary is enforced in both directions: a confidential plaintext record that splits one migration envelope, concatenates two or carries trailing bytes fails before any of it reaches migration state. Once migration plaintext itself fails, later ciphertext on that connection is poisoned too: recovery is a replacement connection, never selective continuation after an ambiguous ownership or state position.
        """#)

        DocText(#"""
        Control output is an atomic triple of decision record, plaintext TVMA envelope and ciphertext. Constructing the triple inside the composition prevents a monitor from committing one ownership decision locally while sending another on the wire. Taking the ciphertext consumes the connection sequence, so a monitor either appends it whole and in order or abandons that connection; migration uncertainty is recovered on the replacement connection rather than by quietly dropping one ciphertext. Replacement connections preserve migration positions inside the session, expand fresh directional keys and discard only incomplete bytes that never became a migration fact. The identical uncertain commit can therefore be retransmitted under fresh connection keys without becoming a second ownership decision.
        """#)

        DocText(#"""
        Host byte streams do not always accept one write atomically, while migration backpressure must be exact. `MigrationConfidentialOutputQueue` is the adapter boundary: a complete ciphertext frame is copied into fixed monitor memory before acceptance or refused before any byte of it is accepted, and the queue then tolerates arbitrary partial network writes. Backpressure therefore consumes neither a migration frame position nor a confidential-transport sequence. On replacement the queue drops only ciphertext whose network delivery was uncertain; it never becomes a second migration retransmission store, because endpoint positions are the sole semantic retransmission evidence.
        """#)

        DocText("Boundaries").docHeading(1).tocID("boundaries")

        DocText(#"""
        This layer is not a public key exchange, peer discovery service or long-term identity store. It assumes Tessera's host control channel has already authenticated the hosts and established the exporter secret. It also does not make the migration control decisions durable: commit fencing, destination durability evidence, retransmission positions and retirement remain owned by the migration session and control plane. The transport supplies confidentiality, integrity, exact connection-local ordering and key separation so those ownership decisions can cross a network without exposing machine state.
        """#)

        DocText(#"""
        Tests pin the implementation at three levels. RFC vectors prove the HKDF and ChaCha20 primitives against external references. Behavioral tests prove transcript binding, duplicate refusal, tamper rejection, replay and reordering detection, reflection refusal, fragmented reassembly, replacement-connection key separation, atomic output backpressure across partial network writes and end-to-end carriage of an authenticated migration envelope. They are protocol evidence, not yet evidence of a production Tessera Cloud Services network handshake.
        """#)
    }
}
