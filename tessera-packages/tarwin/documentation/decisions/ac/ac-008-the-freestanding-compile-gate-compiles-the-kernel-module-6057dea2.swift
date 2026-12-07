import DocKit

/// DocKit conversion of `AC-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-008 — The freestanding compile gate compiles the kernel module set in dependency order —…", path: "tarwin/decisions/ac/ac-008-the-freestanding-compile-gate-compiles-the-kernel-module-6057dea2")
enum DecisionAC008TheFreestandingCompileGateCompilesThe6057DEA2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The freestanding compile gate compiles the kernel module set in dependency order — syscall ABI, KCore, the target's architecture module, time, scheduler, objects, synchronization, memory management, boot/bootstrap, security/loader, task core, IPC, hypervisor, probe, trace/debug-image, device, block, network, GPU, power and the TRFS kernel modules — and passes the same feature gates the owning SwiftPM manifests require (`RawLayout`, `-enable-builtin-module`) to every module. A module that no longer compiles allocation-free for any of the three bare-metal targets fails the gate; the gate never drops the module or weakens `-no-allocations` to turn green.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8 makes the Embedded Swift kernel profile a property of every kernel package, but each package's hosted tests compile for the host only. Without one gate that compiles the whole set freestanding in dependency order, a single package can silently stop compiling for the bare-metal targets — as TarwinMM did when escaping closures and heap arrays entered under `-no-allocations`. Using the manifests' own feature gates keeps the gate measuring the same language the packages are written in rather than a stranger dialect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 487, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
