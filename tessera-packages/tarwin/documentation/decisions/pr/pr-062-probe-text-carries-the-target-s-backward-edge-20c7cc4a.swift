import DocKit

/// DocKit conversion of `PR-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-062 — Probe text carries the target's backward-edge hardening emitted, not asserted, exactly…", path: "tarwin/decisions/pr/pr-062-probe-text-carries-the-target-s-backward-edge-20c7cc4a")
enum DecisionPR062ProbeTextCarriesTheTargetS20C7CC4A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe text carries the target's backward-edge hardening emitted, not asserted, exactly as PR-056 did for the forward edge. On aarch64 the compile is `-mbranch-protection=bti+pac-ret`, and the linker proves the return-address discipline from the machine code of every reached function: a function that makes a call (`bl`/`blr`) begins with `paciasp`/`pacibsp` — which is itself the call-compatible pad — and every return of such a function is authenticated, an `autiasp`/`autibsp` immediately before the `ret` or the fused `retaa`/`retab` in its place; anything else ends the link in `.returnSigning`, whatever the compile flags or the manifest say. A leaf function's return address never leaves the link register while other code runs, so a leaf needs no signing. Every one of these instructions is an architecturally compatible hint where the hardware or the kernel's key setup is absent, so the bytes are safe on every machine and active protection where the kernel arms pointer authentication. x64 and rv64 are different machines here, not weaker audits: under CET or Zicfiss the return-address comparison is the processor's own on every `ret` and no instruction of the function bodies participates in it, so there is no in-image instruction pattern to prove; the Zicfiss software-assistance instructions the rv64 back end is to emit join this audit when the toolchain's emission is itself evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 rule 1 requires compilation under the kernel profile's code model and hardening, and the signed manifest already declares backward-edge integrity mandatory for every target (PR-020). Before this decision the aarch64 flags named no return-address protection at all, so the manifest declared an outcome the machine code did not implement — the same class of false evidence PR-056 removed for the forward edge. Proving the discipline in the linked text rather than trusting flag names is the spec's evidence rule applied again: a flag can be renamed, dropped or ineffective without the proof noticing, the bytes cannot. Refusing an unsigned caller or an unauthenticated return is fail-closed because the audit reads the same fixed-width instructions the processor would, never a decode that can be desynchronised.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 219, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
