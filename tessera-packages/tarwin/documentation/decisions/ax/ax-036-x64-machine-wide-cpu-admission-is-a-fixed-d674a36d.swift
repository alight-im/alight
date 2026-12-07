import DocKit

/// DocKit conversion of `AX-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-036 — x64 machine-wide CPU admission is a fixed-storage accumulator over paired per-CPU…", path: "tarwin/decisions/ax/ax-036-x64-machine-wide-cpu-admission-is-a-fixed-d674a36d")
enum DecisionAX036X64MachineWideCpuAdmissionIsD674A36D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 machine-wide CPU admission is a fixed-storage accumulator over paired per-CPU CPUID/virtualization evidence. Every inserted CPU must satisfy the nonvirtualization closure and at least one complete VMX or SVM closure; LA57, PKS and IBPB are intersected across online CPUs before use. VMX and SVM machine-wide availability are tracked separately because a heterogeneous machine can satisfy per-CPU hardware admission while offering no single uniform hypervisor interface, which the hypervisor composition must refuse rather than mixing control formats.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes CPU features machine-wide facts but does not define where boot-CPU and secondary-CPU evidence meet. Pairing the evidence prevents CPUID read on one processor from being combined with virtualization controls read on another, while separate VMX/SVM intersections preserve the specification's either-or hardware rule without inventing permission to run one virtual machine across incompatible control architectures.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1687, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
