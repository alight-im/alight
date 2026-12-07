import DocKit

/// Attestation evidence handling in LibTessera's native backend.
@DocPage(title: "Attestation evidence", path: "tarwin/libtessera/attestation-evidence")
enum LibTesseraAttestationEvidenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin attestation is evidence about the exact software that booted, not a promise made by the process asking for it. The security service owns the Security resource, live measurement state and quote backend. LibTessera owns the strict user-mode byte boundary: a process must be able to read exactly one canonical statement envelope and reconstruct exactly the transcript the device signed without allocating, copying implicitly, accepting partial evidence or inventing missing facts.
        """#)

        DocText("Envelope and transcript are separate contracts").docHeading(1).tocID("envelope-and-transcript")

        DocText(#"""
        The `TAS1` envelope is transport evidence. It carries the five independent boot measurements, the challenger nonce, the device identity certificate, the quote and the installation mode in one byte string. The transcript is the canonical hash input reconstructed from those facts for the quote backend. They are deliberately different encodings: a verifier must never trust a transcript supplied beside the evidence, because the whole point of verification is to prove that the quote covers the statement being checked.
        """#)

        DocText(#"""
        `AttestationStatement` is therefore a borrowing view of the envelope. Its nonce, identity certificate and quote slices remain inside the input bytes. This is not only an optimization. Copying evidence into hidden heap storage would violate LibTessera's allocation-free Embedded Swift profile and obscure ownership at precisely the boundary where mutation and lifetime matter.
        """#)

        DocText("Canonical or absent").docHeading(1).tocID("canonical-or-absent")

        DocText(#"""
        Parsing proves the complete input is exactly one envelope. Magic, installation kind, mode flag reserved bits, reserved fields, byte counts, the 16-through-64-byte nonce rule, nonempty identity and quote evidence, exact total length and the five measurement positions are all validated before a view exists. Truncation, trailing bytes, a lying count, an unknown kind or reserved bits produce no partially decoded statement.
        """#)

        DocText(#"""
        Transcript reconstruction repeats the caller-owned safety rule. The output must be large enough and disjoint from the nonce and certificate bytes before the first transcript byte is written. An overlap or short output writes nothing. This preserves the same write-nothing discipline as the security service primitive: cryptographic input must not be mutable evidence being overwritten while it is copied.
        """#)

        DocText("Known-measurement lookup does not scan history").docHeading(1).tocID("measurement-catalog")

        DocText(#"""
        Verification compares all five measurements as one set with the trains the verifier trusts. The security service has an owning catalog for ordinary Swift; LibTessera's `AttestationMeasurementCatalog` is the allocation-free form. It borrows a caller-owned table already sorted in the canonical lexicographic order, proves strict ordering and uniqueness once, and then answers membership by binary search. The ordering is an index order only: it gives no measurement more security meaning than another, but it keeps verification cost logarithmic as train history grows rather than scanning every known release.
        """#)

        DocText("Requesting evidence through LibTessera").docHeading(1).tocID("requesting-evidence")

        DocText(#"""
        Tarwin section 25.6 requires applications to request attestation through LibTessera. That request is a service protocol, not a new kernel object operation: only the security service can bind live measurements, the device identity certificate and the quote backend. The application discovers `tessera.security` through the explicit system-channel composition, then calls `LibTessera.attestationRequest` on that service channel.
        """#)

        DocText(#"""
        `AttestationProtocol` is the exact wire contract. Version 1 has one ordinal, the canonical wire hash of `tessera.security/requestAttestation`. The request body is one Bytes field carrying the caller's fresh 16-through-64-byte challenge. A successful reply carries no handles and exactly one Bytes field containing one complete `TAS1` envelope. New fields are never trailing extensions: a different operation needs a different ordinal.
        """#)

        DocText(#"""
        The returned `AttestationStatement` borrows the successful reply bytes in the caller's response scratch. LibTessera does not copy the evidence or allocate hidden storage. The caller therefore controls both lifetime and synchronization explicitly: the response storage must remain unchanged while nonce, certificate or quote slices are inspected. If a malformed reply carries capabilities, they are closed before the answer is refused; accepting malformed evidence can never leak handles into the caller's table.
        """#)

        DocText("Verification boundary").docHeading(1).tocID("verification-boundary")

        DocText(#"""
        Reconstructing a transcript is not verification. A verifier still compares the nonce with its challenge, applies measurement policy, authenticates the device identity certificate chain and checks the TPM or DICE quote cryptographically. `policyHolds` performs the nonce, measurement-catalog, installation-kind and measured-mode checks without allocating. `validateBound` then composes those facts, transcript reconstruction and the caller's certificate-chain and quote callbacks: the quote callback receives exactly the reconstructed transcript and exactly the quote bytes from the statement. Because the statement borrows evidence rather than copying it, transcript scratch overlapping nonce, certificate or quote evidence is refused rather than allowed to overwrite bytes a later callback must read.
        """#)

        DocText(#"""
        Tests compare the borrowing implementation byte-for-byte with `TarwinSecurityService`'s canonical transcript and statement-envelope writers. They cover full round trips, every truncation boundary, trailing bytes, damaged fixed fields, inadmissible nonce geometry, empty evidence, short output, overlapping output and large evidence tails. The service protocol tests cover canonical request construction, the challenge bounds, exact replies, wrong transactions, unwanted handles, malformed embedded envelopes, trailing input and service errors. These are host wire and parity tests, not proof that a particular machine's quote backend or secure element is correct.
        """#)
    }
}
