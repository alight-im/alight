import DocKit

/// DocKit conversion of `VM-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-080 — KVM vCPU handle close is exact ownership across a concurrent KVM_RUN.", path: "tarwin/decisions/vm/vm-080-kvm-vcpu-handle-close-is-exact-ownership-across-0cb5a443")
enum DecisionVM080KvmVcpuHandleCloseIsExact0CB5A443 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        KVM vCPU handle close is exact ownership across a concurrent `KVM_RUN`. Each vCPU serializes run admission and close state: `close` is refused while execution owns the vCPU; once close succeeds, a stale handle or a lookup that raced it can never enter the kernel, the vCPU is removed from its machine's live table, and the machine itself cannot close while any vCPU remains.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Closing a vCPU merely because its object reference survived in Swift did not prove execution had left KVM. The machine owner could then close machine and device state while the kernel still ran the vCPU, or a stale handle could enter after close had been reported. The admission/close handshake makes the handle lifetime match the kernel execution ownership without blocking machine teardown behind an arbitrary run. Test: the blocking-guest close race in `TVMMTests/KvmGate.swift`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 13, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
