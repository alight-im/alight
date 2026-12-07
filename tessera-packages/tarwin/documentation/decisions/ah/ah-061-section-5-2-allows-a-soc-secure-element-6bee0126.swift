import DocKit

/// DocKit conversion of `AH-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-061 — Section 5.2 allows \"a SoC secure element implementing DICE, with monotonic counters and…", path: "tarwin/decisions/ah/ah-061-section-5-2-allows-a-soc-secure-element-6bee0126")
enum DecisionAH061Section52AllowsASoc6BEE0126 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 5.2 allows "a SoC secure element implementing DICE, with monotonic counters and sealed storage" in place of a TPM, and section 4.2 puts its mailbox in the kernel, but neither says what the mailbox or its commands are. The hosted platform's (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SecureElement.swift`, present only after `HostedResetDomain.installSecureElement`) is four 4-byte registers (identity, status with busy, ready and refused bits, control with submit and acknowledge bits, message length) and a message buffer at offset 0x100; a message is a little-endian command word and its operands, the answer a status word and the result, and the mailbox is polled, it has no interrupt. The part keeps the compound device identifier itself: out of reset it is HMAC-SHA256 of the firmware's measurement under the unique device secret, and `derive` replaces it with the HMAC-SHA256 of the operand (1 to 128 bytes, so BO-013's input is one operand) under the identifier it was. Beside it the part keeps a public measurement chain, SHA-256 of the chain and the operand's digest, which is what sealed slots are bound to (one or two chains, so an update seals to the kernel that runs and its replacement) and what `readState` returns. A slot is sealed only when empty, unsealed only under a chain it names and while not locked for the boot, and erased by anyone. Counters are 64 bits, raised to a value or incremented, never lowered and never wrapped. Attestation is symmetric: the statement is the chain, the derivation count and an HMAC over the nonce and both under a key derived from the identifier, which the manufacturer, who knows the device secret, checks by repeating the derivation; there is no certificate chain. A command is taken whole at submit and takes effect when its time on the machine's counter has passed (longer for a non-volatile write); meanwhile the part is busy, register writes are lost and counted and the buffer reads zero, and a reset before then means the command never happened. Warm and cold resets restart the identifier, the chain and the locks; a soft reboot does not; counters and slots outlive every machine on the domain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A SoC boot chain platform has no TPM, so the kernel's DICE path (measured boot, anti-rollback counters, keys sealed to measurements, attestation) can only be run on the host against a part. Keeping the identifier inside the part is what DICE protection environments do and is the only arrangement in which a kernel bug cannot leak it. A public chain is needed because a kernel cannot name a secret identifier it will have after an update. The package has no asymmetric cryptography, and a hosted test plays the manufacturer, so a symmetric statement exercises the same kernel path (nonce in, statement out, verified against known measurements) without one. Effects at completion make a write atomic under reset, which section 6.5 needs of a rollback counter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2069, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
