import DocKit

/// DocKit conversion of `FZ-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-031 — The tvmm-tpm target judges VirtualTPM and VirtualTPMFIFO with two models.", path: "tarwin/decisions/fz/fz-031-the-tvmm-tpm-target-judges-virtualtpm-and-virtualtpmfifo-5dee6300")
enum DecisionFZ031TheTvmmTpmTargetJudgesVirtualtpm5DEE6300 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `tvmm-tpm` target judges `VirtualTPM` and `VirtualTPMFIFO` with two models. `TpmReference` gives every command one of three verdicts (must be performed, must be refused, either) from the TPM 2.0 Library specification restricted to decision VM-023's profile, applies a command's effect to its own state exactly when the device answered success, and after every command reads all PCRs and every index from a copy of the device, so a wrong state is reported at the command that caused it. What the profile leaves open is `either`: the order of checks when a command is wrong in two ways (the refusal code is only a coverage edge), a password with trailing zeros, GetCapability counts above 2^31, and everything after Shutdown except Startup. What the TPM states about itself is taken from it, not from the profile: the command list (`TPM_CAP_COMMANDS`), `TPM_PT_MAX_DIGEST` and `TPM_PT_NV_BUFFER_MAX` are read once from a started copy, and the device is then held to them. In the window mode a second, identically provisioned TPM with an entropy stream of the same bytes sits behind the FIFO; the model of the FIFO states decides when a command was complete at GO, the judged TPM executes it, and the bytes read from the window must be its response. The session ends at the first disagreement about the window's state, and a disagreement after an aborted reception is named for the abort. The script's default delivery is the standard driver sequence with the locality kept; window boot seeds drive both that form (with the FIFO re-armed after each response) and the form that gives the locality up between commands.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 24.2 and 25.2 make the virtual TPM the root of a VM's measured boot and of its sealed slot and rollback state, and the guest that talks to it is hostile; tvmm's own tests cover the boot chain's commands only. Verdicts with an `either` keep the oracle to what the library fixes, so a failure is a defect and not a difference of taste. Reading the device's own limits makes the property "it keeps what it states", which stays true if the owner tunes a limit. Two TPMs instead of one shared let the transport be judged against responses the model has already judged, without reaching into the FIFO's private TPM.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2679, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
