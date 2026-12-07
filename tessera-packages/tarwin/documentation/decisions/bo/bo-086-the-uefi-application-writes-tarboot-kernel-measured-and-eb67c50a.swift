import DocKit

/// DocKit conversion of `BO-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-086 — The UEFI application writes tarboot: kernel measured and installed when…", path: "tarwin/decisions/bo/bo-086-the-uefi-application-writes-tarboot-kernel-measured-and-eb67c50a")
enum DecisionBO086TheUefiApplicationWritesTarbootKernelEB67C50A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The UEFI application writes `tarboot: kernel measured and installed` when `prepareMeasuredKernelBoot` has authenticated and measured the boot set and installed the relocated kernel at its randomized placement, before the handoff allocations and ExitBootServices. `enterMeasuredKernelOnUEFI` takes a required callback at that exact point; the aarch64, x64 and rv64 applications use it to write the same fixed line as the raw payload. `uefi/qemu/run.sh` inspects the kernel only after it appears, and `tarwin.sh` requires it before accepting the kernel's stage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.2 names the boot steps but not how a loader makes them observable. A kernel stage word read after ExitBootServices cannot distinguish them, and tarboot has no console after the exit; the line is the last pre-exit fact it can report. It is not a claim that the exit or transfer succeeded, so the harness still requires the kernel's stage word and a second randomized placement. Polling from the admission line could inspect a machine that had not even prepared the kernel; the preparation line gives inspection the same meaning it already had on the raw payload.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1773, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
