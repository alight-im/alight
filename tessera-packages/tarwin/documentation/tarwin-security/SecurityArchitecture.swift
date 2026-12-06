import DocKit

/// Conceptual architecture of Tarwin kernel security, keys, attestation,
/// protected state and speculation defenses.
@DocPage(title: "Tarwin security architecture", path: "tarwin/security")
enum SecurityArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin security is capability security end to end. A user identifier, group, superuser bit, global namespace or process identifier is never authority. The security service holds the boot-created `security` resource; applications compose its operations only through capabilities, while kernel key objects remain opaque references whose bytes never leave the kernel or secure element in clear.
        """#)

        DocText("Kernel keys and sealed storage").docHeading(1).tocID("keys")

        DocText(#"""
        `KernelKeyring` owns fixed caller-pinned slots and exposes only operations on generation-checked references. Installation destroys caller plaintext immediately after copying; destruction overwrites material, wrapped forms, identifiers and state before a slot can be reused. HMAC-SHA-256/HKDF derivation, AES key wrap, Ed25519, ML-DSA-65 and hybrid device operations write results only after proving raw input, output and scratch intervals disjoint from one another and from keyring backing. A refusal writes nothing rather than establishing address-dependent in-place semantics.
        """#)

        DocText(#"""
        Sealed storage uses the canonical `TSD1` envelope. Opening authenticates the full canonical shape and caller context before plaintext is released, and failure leaves no unauthenticated plaintext in the output. User enrollment uses the separate canonical `TUK1` record: password stretching derives a temporary wrapping key, the user key is generated inside the keyring and the temporary key is destroyed after the enrollment is written.

        A SoC secure element can also hold keys in measurement-bound slots. Tarwin canonicalizes the slot policy as either the current measurement chain or the current chain followed by the distinct chain of an already measured soft-reboot boot set. Provisioning validates the slot, key class, XTS key shape, command geometry and input isolation before erasing the caller's provisioning copy. At boot the kernel unseals a slot exactly once: the answer must be precisely the key class's byte count, the slot is locked against a second extraction before keyring installation, pinned transfer scratch is erased on every path and the resulting reference becomes a `KernelKey` only after that hardware proof has completed. A policy mismatch, malformed answer, lock failure or full keyring installs nothing.

        Destruction is the inverse two-copy boundary rather than a keyring operation alone. The recovery or provisioning composition erases the non-volatile secure-element slot first, then destroys the associated kernel-keyring reference. Interface version 1 has no slot-state query, so the element's empty answer is positive already-destroyed evidence and makes retries idempotent; other refusals and answer uncertainty remain incomplete. Once valid slot geometry is admitted, an explicitly irreversible destruction attempt retires the kernel copy even when the hardware outcome is uncertain, because that command may already have committed. The keyring half is total for the exact generation-checked reference: a live copy is destroyed synchronously and a stale reference is already-absent evidence. Invalid slot geometry enters neither half and therefore cannot sacrifice an unrelated keyring reference. Completion is the non-volatile empty proof after that keyring retirement, while a partial result is destruction progress to retry before user data is touched, never a rollback.

        Device erase does not rediscover those keys by scanning raw slot numbers. Provisioning records each measurement-sealed slot in a fixed secure-element destruction inventory, initially with no kernel copy; the canonical unseal composition validates that exact association before hardware extraction and binds the live keyring reference in the same custody boundary through a generation-checked inventory reference, leaving no window in which a clear key is in the keyring but absent from device erase. Entry zero is permanently sacrificial for speculative indexing and every retired entry changes generation, so a stale inventory reference cannot name a later association. The erase pass visits every live binding in deterministic backing order, continues past independent hardware failures, destroys the exact kernel copies even when hardware completion is uncertain, retires only bindings whose non-volatile copy is proved absent and reports exact erased, already-empty, destroyed-copy, retired, incomplete and invalid counts. Empty inventory is complete; otherwise incomplete bindings remain associated for a recovery retry before credential removal or user-data discard.

        The same element is the custody boundary for hardware-root-derived keys. Its compound identifier never enters kernel memory. Tarwin sends one fixed 64-byte derivation label carrying the root-key domain, keyring class, half number, caller-context length and SHA-256 of the exact context; interface version 1 additionally binds the answer to every measurement already folded into that identifier. A storage pair is two independent halves under half numbers zero and one, never one key split or repeated. Filesystem volume derivation uses the canonical TRFS volume-key context as that input, so the installed object is measurement-bound, purpose-separated and immediately usable only through the keyring's XTS operation. Transfer scratch is zeroed before use, erased on every path, never overlaps keyring backing and is rejected when it aliases the derivation context; a derivation, validation or installation failure leaves no partial child key and exposes no root material.
        """#)

        DocText(#"""
        The device signing identity is one explicit pair of keyring references, not two loosely associated integers. `DeviceSigningKeyPair` requires distinct nonzero references, while pair generation creates the Ed25519 and ML-DSA-65 halves directly inside keyring storage and destroys the first half if the second cannot be generated. Validation is per operation because destruction or locking either half immediately invalidates the pair. Compile-service sealing uses the canonical composition of that pair: rebuild the fixed `TWSEAL1` transcript from the claimed seal facts, prove transcript, signature, randomness, keyring backing and ML-DSA scratch disjoint before the first write, then sign the transcript with both halves. Verification likewise rebuilds the transcript rather than trusting a second copy beside the signature, so signed kind, architecture, train, page geometry and content digest cannot be substituted after the fact. `sealWithDeviceSignature` is the production composition point: the Code object still owns freezing and mapping authority, while this verification supplies the only device-signature evidence that can carry it into the sealed state.
        """#)

        DocText("Attestation and measured boot").docHeading(1).tocID("attestation")

        DocText(#"""
        Measured boot records canonical measurements in exact admission order, then closes admission. Attestation evidence is a canonical transcript containing the format identity, five measurements, installation kind, security-mode bits and length-bounded nonce and identity certificate. TPM, firmware, local-device and hybrid issuance share the same transcript so verifiers do not depend on which backend produced the quote. DICE evidence layers compose CDI derivation, hybrid signatures and certificate chains through the same fixed-shape, write-nothing discipline.

        DICE signing keys follow the same kernel-key custody rule as every other key. A boot layer that legitimately holds a CDI moves only its derived Ed25519 seed into `KernelKeyring`; the caller's CDI copy is erased. On a SoC secure-element platform the compound identifier never leaves the element: interface version 1 derives the same canonical seed through the mailbox's empty-label `deriveKey` command, the seed is installed straight into the keyring, quote evidence is emitted through the canonical certificate-chain writer and the temporary leaf key is destroyed on every path. Evidence bytes are parity-identical to the CDI reference construction, so verification remains public-key verification of one canonical chain regardless of where the seed originated.

        TPM quote production is likewise canonical rather than a platform-specific command builder. Tarwin emits one fixed TPM2_Quote shape: an empty-password authorization session, SHA-256 of the whole canonical transcript as the qualifying data, exactly SHA-256 PCRs 8 through 12 and the attestation key's admitted SHA-2 signature scheme. The response is evidence only when the complete sessions reply is successful and consists exactly of TPM2B_ATTEST, one structurally complete asymmetric signature and the empty password-session trailer. The port adapter performs exactly one in-place TPM transaction and converts that reply into the same length-prefixed quote blob the verifier parses; malformed transport, insufficient caller storage or aliasing writes no partial quote. Producer and verifier therefore implement one evidence contract instead of independently negotiated TPM encodings.
        """#)

        DocText("Protected security state").docHeading(1).tocID("protected-state")

        DocText(#"""
        Code-signing records, entitlement records, the resource-rights directory and revocation state live in protected pages. Ordinary kernel code may read them, but every mutation passes the canonical gated writer: validate the complete transition first, mask interrupts, open the narrow write alias, write the record in an order that never creates an intermediate widened authority, close the alias and only then unmask interrupts. A validation failure writes nothing; an interrupted writer cannot leave protected state open to ordinary kernel writes.
        """#)

        DocText("Speculation-safe indexing").docHeading(1).tocID("speculation")

        DocText(#"""
        Tarwin does not use speculative execution barriers in routine table lookup. Bounds checks are followed by branchless index masking: a mispredicted in-range edge collapses to index zero. That primitive is sound only because backing entry zero is permanently safe to read for every caller. The keyring therefore never allocates slot zero; code-signing and entitlement chains never hand out backing slot zero; and the resource-rights directory maps logical kind zero to backing record one, leaving backing record zero empty. A transiently wrong reference can speculate only over inert, undecodable state, never over live key material, an image's execution authority, entitlements or a resource object.
        """#)

        DocText(#"""
        Generation checks remain architectural validation, not speculation mitigation. They prevent a stale reference from naming a later instance even when execution is correctly predicted. Masking is the transient-execution defense; generations, state transitions, canonical writers and write-nothing composition are the permanent security semantics.
        """#)
    }
}
