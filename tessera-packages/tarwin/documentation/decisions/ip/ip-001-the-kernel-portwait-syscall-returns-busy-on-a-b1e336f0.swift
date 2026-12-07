import DocKit

/// DocKit conversion of `IP-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-001 — The kernel portWait syscall returns Busy on a port with a bound completion ring; the…", path: "tarwin/decisions/ip/ip-001-the-kernel-portwait-syscall-returns-busy-on-a-b1e336f0")
enum DecisionIP001TheKernelPortwaitSyscallReturnsBusyB1E336F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel `portWait` syscall returns `Busy` on a port with a bound completion ring; the shared ring is the sole completion-record consumption path for that port. LibTessera's public `Port.wait` on a ring port first drains that ring in user space and enters the private `Port.enter` kernel call only when it must consume submissions or sleep.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 gives ring completion ownership to user space but does not give the kernel `portWait` syscall a way to copy ring-published records without corrupting shared-memory ordering. Refusing that mixed syscall preserves ordering, while ringless ports retain blocking work-pool semantics and ring ports still satisfy the public `Port.wait` contract through `Port.enter`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 677, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
