import DocKit

/// DocKit conversion of `GP-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-077 — The paravirtual device-interface register-file case is the independently tracked…", path: "tarwin/decisions/gp/gp-077-the-paravirtual-device-interface-register-file-case-is-34cfc47e")
enum DecisionGP077TheParavirtualDeviceInterfaceRegisterFile34CFC47E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The paravirtual device-interface register-file case is the independently tracked acceptance result `gpu.device-interface`. It belongs to the GPU suite with the other `tessera.tvgpu` results, and the QEMU GPU integration script, the TvGpuGuest host package wiring and the section-34 ledger all name that same result rather than letting the register-file evidence pass inside an unexamined script transcript.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 22.12 makes `tessera.tvgpu` part of the W4 GPU exit, while section 34 requires every conformance result to be independently required. The register-file contract is neither the whole KMetal presentation case nor one of the older kernel-only memory/fence/queue cases: negotiation, surface registration, doorbell routing and teardown each have distinct failure modes. Naming the result in every traceability list keeps a script/case mismatch visible instead of silently reducing W4 coverage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1266, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
