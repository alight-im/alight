import DocKit

/// DocKit conversion of `BO-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-077 — The security state of the boot information block (Appendix A.1 offset 177) and what a…", path: "tarwin/decisions/bo/bo-077-the-security-state-of-the-boot-information-block-31660872")
enum DecisionBO077TheSecurityStateOfTheBoot31660872 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The security state of the boot information block (Appendix A.1 offset 177) and what a boot set's signature allows (section 6.3) come from what `tarboot` verified, never from a constant. *Flags and options*: the allowance is a function of the signer class the boot set's detached signature verified under (`bootFlagBit`, `allowedBootKernelOptions`, `tarboot/Sources/Tarboot/BootSecurityState.swift`). This train defines one flag, `debug`, allowed to the two classes that sign boot sets (release key, user-enrolled platform key) and to no other class and no unverified set; it defines no kernel option bit, so the mask is zero for every signer and a configuration naming an option is refused. *Debug image* (bit 1) is the `debug` flag of the signed boot configuration (`bootInfoForMeasuredKernel`); it is measured because the configuration is (PCR 9). *Standard installation* (bit 3) is set when the boot set verified under the user-enrolled platform key (`bootIsStandardInstallation`), asked after admission. *Developer mode* (bit 2) is byte 11 of the protected slot object of BO-012 (0 off, 1 on, anything else malformed; until now required to be zero, so every existing object reads as off), written by the running system through `setProtectedDeveloperMode` and carried unchanged through selection, a refused set, recovery, arming and confirmation; the raw payload also accepts the chain's `tarwin,developer-mode` (BO-053). In developer mode `tarboot` extends PCR 9 once more, directly behind the boot configuration, with the SHA-256 of the text "Tarwin developer mode" as an `EV_IPL` event whose data is that text (`developerModeMeasurementLabel`); `eventLogDeveloperMode` reads it back and `replayColdFirmwarePCRs` accepts it at that one place. A value the caller put in bits 1 to 3 of the initial block does not survive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 and Appendix A.1 name the bits, section 25.3 says which key signs what and section 25.5 rule 3 requires developer mode and debug images to be measured and attested, but nothing says where a UEFI machine keeps developer mode, what marks an image as a debug image, or what "allowed by the signature" is read from. Every caller passed "nothing allowed", so a debug set could not boot and bits 1 and 3 were never written. The slot object is already authenticated, anti-rollback-protected state the loader reads on every boot, so the mode needs no new store and an unauthenticated firmware variable cannot turn it on. A separate PCR 9 event rather than a field of the configuration keeps the boot set's bytes the same in and out of developer mode, while a verifier still sees a different PCR 9. The signer class is the only thing about a signature the loader knows besides its validity; an allowance carried in a certificate extension or a signed note would be a new format with nothing to read it yet, and the kernel image's entitlements note grants nothing (BO-052). No option bit is defined because nothing in the kernel consumes one; the update authority's "no flags" (UP-029) therefore still refuses debug sets for installation, which is its own policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1764, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
