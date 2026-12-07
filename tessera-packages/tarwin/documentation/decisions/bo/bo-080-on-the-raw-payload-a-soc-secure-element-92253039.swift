import DocKit

/// DocKit conversion of `BO-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-080 — On the raw payload a SoC secure element implementing DICE is a root of trust beside the TPM 2.0.", path: "tarwin/decisions/bo/bo-080-on-the-raw-payload-a-soc-secure-element-92253039")
enum DecisionBO080OnTheRawPayloadASoc92253039 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the raw payload a SoC secure element implementing DICE is a root of trust beside the TPM 2.0. `SecureElementMailbox` (`tarwin-boot/Sources/TarwinBoot/SecureElement.swift`) is the driver for the element's mailbox, interface version 1 as the hosted machine's secure element defines it (identity, status, control and length registers and a message buffer; one little-endian command at a time; an answer is a status word and a body): describe, derive, lock derivation, read state, attest, derive key, read, advance and increment a counter, seal, unseal, lock and erase a slot, and entropy. It allocates nothing, bounds every wait by a poll limit, and after a transport failure (an absent or hung part, a refused message, an answer of impossible length) sends nothing more, because the command may or may not have run. The payload finds the part by a device-tree node compatible with `tarwin,secure-element` whose `reg` is the mailbox; a TPM is used where the tree names both. A part is accepted when it answers `describe` with interface version 1 and has at least two counters. Counter 0 is the anti-rollback floor: read before admission, raised to the confirmed boot set's security version after admission, never written when already there. Counter 1 is the protected slot state: its low 16 bits are the state (active slot, tries and confirmation of each slot, the recovery request, developer mode) and the bits above count the writes, so every write is one counter advance to a larger value; a counter never written is no state (selection goes to recovery, as with an undefined TPM index), and the first write provisions the device. Section 6.4 rule 1 is one `derive` whose input is the 81 bytes `deriveDiceCompoundID` defines (`Tarwin DICE CDI 1`, SHA-256 of the boot set, SHA-256 of the boot configuration), so the element's next compound device identifier is that function of its current one; developer mode (BO-077) is a second `derive` with the statement's digest. The kernel is still handed a TCG-format event log with the same events on PCR 8 and 9, recorded and not extended anywhere (`recordMeasurement`). Boot entropy is the part's `random`. Nothing is closed before kernel entry: derivation stays open for later layers. `soc/RootOfTrust.swift` holds the choice (`PayloadRoot`), and `soc/Boot.swift` no longer names a TPM. Evidence: `tarboot/tests/SecureElement` runs the driver and tarboot's use of it against the hosted machine's secure element across warm and cold resets, a worn store, a hung part and a failed entropy source, with the manufacturer's attestation check and the public measurement chain as the reference for what was derived; `SoCSecureElementTests` covers the admission-composed floor advance. Limits: no QEMU machine has such a part, so the payload's element path is compiled for aarch64 and rv64 and not booted on QEMU; interface version 1 has no command that closes a counter for the rest of a boot, so software after `tarboot` can raise the floor or the slot counter (never lower either).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 accepts "a SoC secure element implementing DICE, with monotonic counters and sealed storage" as the root of trust, 6.4 says what `tarboot` does on DICE platforms and 6.5 rule 3 keeps the counter "in the TPM's NV storage or the secure element"; the payload refused every machine without a TPM. The specification names the mailbox (section 4.2) and not its registers; the hosted machine already defines them and is the only part there is to run against, so the driver speaks that interface rather than inventing a second one. Slot state needs integrity, atomic replacement and no replay, not secrecy. A sealed slot gives secrecy bound to a measurement chain, which the running system that confirms a boot does not share with the loader that reads the state, and replacing a sealed slot is an erase and a seal, two commands a power cut can part. A counter advance is one command, complete or not at all, and monotonic by construction, so an earlier slot state can never be put back. Sealed storage stays what it is for: secrets bound to what booted (`seal`, `unseal`). Keeping the TCG event log means one reader in the kernel (`eventLogRecordsBootSet`) serves TPM and DICE platforms. A raised floor or slot counter can refuse boot sets or change the selection but cannot admit a rolled-back set; closing them needs a command in the element's interface, which belongs to the part.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1767, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
