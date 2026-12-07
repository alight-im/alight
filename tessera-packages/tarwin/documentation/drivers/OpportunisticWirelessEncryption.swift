import DocKit

/// Conceptual documentation for the Wi-Fi driver's opportunistic wireless
/// encryption path: how an unauthenticated Diffie-Hellman exchange inside
/// the association frames themselves gives open networks confidentiality,
/// and where the exact failure boundaries sit.
@DocPage(title: "Opportunistic wireless encryption", path: "tarwin/drivers/owe")
enum OpportunisticWirelessEncryption {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Most wireless networks in the world are open because there is nothing to provision: no password exists that a café, an airport or a guest network could meaningfully distribute. Open operation is not merely unauthenticated, it is unencrypted — every frame is readable by every bystander. RFC 8110's opportunistic wireless encryption closes exactly that gap without changing the provisioning story: there is still no credential, but the association itself carries a Diffie-Hellman key exchange, so every association gets its own fresh encryption key and a passive observer of one association learns nothing about any other. It is not authentication — an active man in the middle can still insert himself, which no credential-free construction can prevent — but it raises the cost of surveillance from passive listening to continuous active interception, which is the whole point.
        """#)

        DocText("The exchange lives in association, not authentication").docHeading(1).tocID("framing")

        DocText(#"""
        OWE uses ordinary open-system authentication, the same two-frame null exchange legacy open networks have always used. The key exchange happens one stage later, inside the association request and response: the client appends a Diffie-Hellman Parameter element to its request, and the access point answers with its own in the response. That element is an extension element — identifier 255, extension identifier 32 — carrying a two-octet little-endian finite cyclic group number followed by the public key. The driver offers exactly one group, 19, the 256-bit prime-field curve the RFC makes mandatory; groups 20 and 21 are stronger but different constructions, and offering a menu the driver cannot complete would be negotiation surface without purpose. An access point that cannot do group 19 answers with the unsupported-group status 77, and because there is nothing left to retry with, that refusal is failure of the attempt exactly like any other definite refusal.
        """#)

        DocText(#"""
        Because the exchange is the association, the key share's lifecycle is the association attempt rather than the authentication. One exchange object exists per attempt; retransmitting one association request repeats the identical share byte for byte, because drawing anew per emission would make each retransmission a different exchange no access point could bind together. A new attempt after failure begins a fresh exchange object, which is where forward secrecy actually lives: nothing connects one attempt's key material to another's.
        """#)

        DocText("Compact representation and what validation means").docHeading(1).tocID("validation")

        DocText(#"""
        Public keys travel in the RFC 6090 compact representation: the x coordinate alone, thirty-two big-endian bytes for group 19. The y coordinate is never transmitted, and reconstructing it is not guesswork — for a valid x there are exactly two curve points, additive inverses of each other, and negating a point negates its scalar multiples without changing their x coordinate. Since the shared secret is precisely that x coordinate, either reconstruction yields the identical secret, and the ambiguity is mathematically irrelevant.
        """#)

        DocText(#"""
        Validation, though, is everything. A received key is valid only when the coordinate is canonically below the field prime — otherwise two wire forms would name one point — and when the curve right side at that x is a quadratic residue, because otherwise no curve point has that x coordinate at all. The peer's key then enters exactly one scalar multiplication, and a product at the point at infinity is rejection, because it proves nothing secret. The RFC is unambiguous about the consequence: an invalid received Diffie-Hellman key is failure of OWE and a reset of the association state machine. The driver therefore fails the association exactly and immediately on invalid key evidence, rather than treating it as noise to wait out — a discipline different from the discard-everything-unproven rule of authentication and the handshake, and deliberately so, because the RFC assigns the two cases different meanings. By contrast a response that carries no Diffie-Hellman element at all is discarded: without the PMK caching this driver never performs, the RFC requires that response to be ignored, so the stage deadline remains the boundary for absence while invalid presence is immediate failure.
        """#)

        DocText("Derivation is exact ordering, not creativity").docHeading(1).tocID("derivation")

        DocText(#"""
        The pairwise master key is HKDF over SHA-256 in two steps spelled out by the RFC: extract with the concatenation of the client's public key, the access point's public key and the little-endian group as the salt over the shared secret, then expand with the ASCII label "OWE Key Generation" to one hash length. The ordering — client key first, because the client sent first — is the kind of detail that decides interoperability, and it is parity-tested against an independent implementation of the construction: reference scalar multiplication and reference HKDF computed outside the package, so a transposed concatenation or wrong label cannot agree with both sides by accident. The PMKID is the leftmost sixteen octets of SHA-256 over the two public keys in the same order. The intermediate secret material exists only inside the derivation call's scope, matching the RFC's instruction that it be irretrievably deleted once the PMK exists. Group 19's hash is SHA-256, so the four-way handshake that follows uses the identical KCK and KEK widths as the driver's existing CCMP hierarchy; nothing about the handshake itself changes, only the provenance of the pairwise master key it proves.
        """#)

        DocText("Policy boundaries").docHeading(1).tocID("policy")

        DocText(#"""
        OWE is a distinct network policy, not a downgrade path in either direction. A station configured for enhanced open never joins a network offering only PSK or only SAE; a station configured with a password never silently treats an OWE network as its configured one. Hearing the configured name under the wrong policy is a policy mismatch, distinct evidence from absence. The scan-time candidate rule demands CCMP pairwise and group ciphers plus management-protection capability with BIP-CMAC-128, exactly as for SAE: unprotected broadcast teardown would defeat the confidentiality the association just established, so a network that cannot protect management frames is evidence but never a candidate. The hash-to-element constraints of SAE do not apply — there is no password element to derive — and OWE is the correct enhanced-open form on 6 GHz rather than a restricted one, so the 6 GHz SAE exclusion does not extend to it.
        """#)
    }
}
