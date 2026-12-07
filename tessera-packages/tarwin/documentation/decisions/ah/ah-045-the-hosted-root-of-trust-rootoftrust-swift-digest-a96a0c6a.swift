import DocKit

/// DocKit conversion of `AH-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-045 — The hosted root of trust (RootOfTrust.swift, Digest.swift, section 5.2).", path: "tarwin/decisions/ah/ah-045-the-hosted-root-of-trust-rootoftrust-swift-digest-a96a0c6a")
enum DecisionAH045TheHostedRootOfTrustRootoftrustA96A0C6A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted root of trust (`RootOfTrust.swift`, `Digest.swift`, section 5.2). Every `HostedResetDomain` owns a `HostedTPM`, `rootOfTrust`: a TPM 2.0 behind the PC Client FIFO register window at locality zero (access, status with burst count, data FIFO, interface capability, vendor and revision), a `HostedDeviceRegisters` device a machine maps with `mapDeviceMemory`. It executes commands from their wire form: Startup (refused, firmware already started it), GetRandom, PCR_Extend, PCR_Read, HashSequenceStart, SequenceUpdate, SequenceComplete (with a hash-check ticket), EventSequenceComplete, FlushContext, NV_DefineSpace, NV_ReadPublic, NV_Read, NV_Write, NV_Increment, NV_WriteLock and HierarchyChangeAuth. One SHA-256 PCR bank of 24 PCRs (17 to 22 belong to other localities and refuse an extend); password sessions only; ordinary and counter indexes only; a bounded non-volatile memory; three sequence slots; no dictionary-attack lockout (a wrong password is refused, nothing locks). A warm or cold reset restarts the TPM as firmware's Startup(CLEAR) does: PCRs and the update counter cleared, sequences dropped, the platform authorization emptied, until-restart locks and clear-at-restart data cleared. A soft reboot restarts nothing. Non-volatile indexes persist for the life of the domain. Indexes are provisioned over the wire, as firmware and the factory do; firmware closing the platform hierarchy before the kernel is modelled by changing its authorization. Where the library specification leaves a choice the model follows `swtpm`, and a parity test sends every command to both and compares the answers byte for byte (apart from random bytes, the ticket's keyed digest and the update counter, which counts the reference's extra banks). The target keeps depending on KCore only: it has its own SHA-256 and HMAC, checked against FIPS 180-4 and RFC 4231 examples.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 names the root of trust (a TPM 2.0 with monotonic counters and sealed storage) and sections 5.4 and 32 build measured boot, the security floor and protected slots on it, but the hosted machine had none, so every hosted user scripted a TPM of its own that agreed with nothing. Modelling the register window and the wire commands, rather than a Swift-level interface, lets a boot stage's real transport and command encoders run unchanged against the hosted machine, and makes a reference comparison possible. The TPM belongs to the reset domain because its state has exactly that life: PCRs die with a reset and survive a soft reboot (which is why a soft reboot measures into, and never resets, the PCRs), counters outlive both. Restarting on warm reset as on cold matches platforms whose reset line reaches the TPM, the case the spec's measured boot assumes. Sealing, policy sessions and the dictionary-attack lockout need asymmetric or session machinery nothing hosted exercises yet; leaving them out is refusal with the specified codes, not pretended success.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2053, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
