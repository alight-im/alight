import DocKit

/// DocKit conversion of `AC-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-024 — The QEMU-suite executor is a conformance-owned adapter using a per-machine .machine.tsv…", path: "tarwin/decisions/ac/ac-024-the-qemu-suite-executor-is-a-conformance-owned-3f0d834c")
enum DecisionAC024TheQemuSuiteExecutorIsA3F0D834C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The QEMU-suite executor is a conformance-owned adapter using a per-machine `.machine.tsv` inventory sidecar and a length-framed serial transcript. QEMU receives the sealed collection, plan and test definitions as firmware-configuration inputs; only `case-begin`/binary-capture/`case-end` frames inside a transcript that replays those inputs exactly, in planned order and without trailing bytes, become result rows, and the guest must power off so QEMU exits zero. The sidecar cross-checks conditional nested/confidential/VMX/SVM plans before boot; x64 uses KVM rather than TCG because VMX/SVM exposure is architectural machine evidence. Image SHA-256, process-group termination, resource bounds and unchanged-image verification are executor obligations. Adapter or QEMU output outside valid frames is diagnostic only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires QEMU suites on all three architectures but does not define how machine capabilities, sealed test inputs or guest results cross the emulator boundary. A serial-scoped machine description lets one controller reuse one conformance image while enrolling both x64 backends and both forms of optional facilities, without process-wide environment state, while length-framed binary captures prevent serial text escaping transcript structure. Making only guest frames evidence is necessary because QEMU and adapter diagnostics are outside the kernel under test and must not manufacture conformance; hashing and process-group bounds preserve artifact identity and shared-machine safety without changing the kernel contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2228, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
