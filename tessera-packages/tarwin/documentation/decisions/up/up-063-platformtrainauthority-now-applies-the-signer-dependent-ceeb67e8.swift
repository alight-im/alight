import DocKit

/// DocKit conversion of `UP-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-063 — PlatformTrainAuthority now applies the signer-dependent boot-configuration policy…", path: "tarwin/decisions/up/up-063-platformtrainauthority-now-applies-the-signer-dependent-ceeb67e8")
enum DecisionUP063PlatformtrainauthorityNowAppliesTheSignerDependentCEEB67E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PlatformTrainAuthority` now applies the signer-dependent boot-configuration policy exactly as `tarboot` does: the archive signature is verified before any archive byte is interpreted, the signer class it yields answers `bootFlagBit` when the configuration is parsed, and the kernel-option mask remains `allowedBootKernelOptions(signer: nil)` because this train defines no options. `BootSetClaims` carries the signed configuration's kernel-option word and debug-image fact. A soft reboot writes both into the new boot information block: the option word replaces the old kernel's, while security bit 1 is recomputed from the new boot set and bits 0, 2, 3 pass through with bit 4 set. This amends UP-029's policy statement and completes UP-013's replacement of the handoff options. Tests: `PlatformAuthorityTests.theAuthorityReportsTheSignedDebugImageFact`, `SoftRebootTests.theNewKernelReceivesTheBootSetsSignedOptionsAndDebugState`, `SoftRebootTests.aReleaseImageDoesNotInheritTheOldKernelsDebugBit`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 makes the debug image and the command options properties of the boot set being entered, not of the kernel making the jump; carrying either across would let a release image keep debug authority or lose the options its own signature allowed. UP-029 passed a policy that allowed no flag, so an update to a debug boot set authenticated for `tarboot` was refused by the update path; using `tarboot`'s signer-dependent policy removes that difference rather than adding a second rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2147, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
