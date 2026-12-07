import DocKit

/// DocKit conversion of `SE-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-069 — tarwin-security/attest is the layer-3 measured-boot and attestation-state package.", path: "tarwin/decisions/se/se-069-tarwin-security-attest-is-the-layer-3-measured-bed3bef3")
enum DecisionSE069TarwinSecurityAttestIsTheLayerBED3BEF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-security/attest` is the layer-3 measured-boot and attestation-state package. PCR byte strings convert to `Measurement256` least-significant byte first, the byte spelling the canonical attestation transcript already uses. Validation treats PCRs 8 through 12 as Tarwin-exact registers: every extend event on them must be the section 6.4 measurement assigned to that register, with authenticated early-process, system-snapshot and soft-reboot digests supplied in sequence by the caller. A soft reboot starts a new kernel epoch whose early processes and first snapshot must again precede completion; multiple PCR 11 events in one epoch remain valid live-activation measurements. The runtime state carries only the five extend-chain registers and boot security facts, requires the boot-information soft-reboot bit to agree with whether PCR 12 has been extended, produces attestable measurements only after the first mounted snapshot, enters `handingOff` when PCR 12 is extended, and enters a terminal `measurementFailed` state if a backend transition fails after it may have committed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 6.4 and 25.6 require measurements to describe exactly the running software but do not define a verifier's event ordering, epoch composition after soft reboots, byte representation of PCR values in the measurement model, or the state transition when a TPM/DICE operation fails midway. Refusing unknown events on the dedicated registers prevents unauthenticated software from being folded into a trusted chain; callback-supplied authenticated digests keep boot-set inventory, TRFS root authentication and update policy in their owning packages. The terminal failure rule follows the same uncertainty TPM extension interfaces have: a failed command may have committed, so continuing to attest could claim software that never ran. Keeping only chain state makes attestation cost independent of uptime and update history. Tests: `TarwinAttestTests`; benchmarks: `AttestationBenchmarkTests`; embedded gate: `attest/check-embedded.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2927, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
