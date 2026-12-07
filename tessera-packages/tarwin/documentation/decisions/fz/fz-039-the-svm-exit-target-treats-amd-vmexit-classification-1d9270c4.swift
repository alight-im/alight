import DocKit

/// DocKit conversion of `FZ-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-039 — The svm-exit target treats AMD #VMEXIT classification as a raw architectural-input surface.", path: "tarwin/decisions/fz/fz-039-the-svm-exit-target-treats-amd-vmexit-classification-1d9270c4")
enum DecisionFZ039TheSvmExitTargetTreatsAmd1D9270C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `svm-exit` target treats AMD #VMEXIT classification as a raw architectural-input surface. Inputs directly select the exit code, EXITINFO1/2, RAX/RCX/RDX, a preformed string address, interrupt-pending state and the kernel-MSR policy; scripts drive repeated VMRUN outcomes including VMEXIT_INVALID; decode-assist cases choose the count byte, fetched bytes and probe offsets. An independent oracle implements the architectural one-hot IOIO shape, exact exit-record fields, kernel/VMM MSR split, nested-fault qualification, AVIC failure classification and the HV-015 rule that only MMIO and system-register exits have a target register. The implementation must match that oracle exactly, and kernel-MSR policy queries are instrumented for count and arguments.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 23.3 and 34.1 require malformed hypervisor paths to fail closed on both x64 virtualization families. The existing `vmx-guest` target reaches deep Intel entry state but does not mutate SVM EXITINFO encodings, where impossible or reserved shapes otherwise become ambiguous authority published to a VMM. Exact comparison is appropriate because the fixed twelve-word exit record is a wire contract; random byte mutation alone rarely constructs valid one-hot port shapes or repeatable VMRUN quarantine sequences. Tests `SVMExitFuzzTests`; target `tarwin-fuzz --target svm-exit`. The first landing of the target exposed the open `exception-target-register-nonzero` finding recorded in the fuzz README; it remains a defect of `tarwin-hv`, not a waiver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2860, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
