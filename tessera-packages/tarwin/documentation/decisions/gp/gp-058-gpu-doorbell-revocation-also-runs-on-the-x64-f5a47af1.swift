import DocKit

/// DocKit conversion of `GP-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-058 — gpu.doorbell-revocation also runs on the x64 machine, as the host of an SVM guest with nested paging.", path: "tarwin/decisions/gp/gp-058-gpu-doorbell-revocation-also-runs-on-the-x64-f5a47af1")
enum DecisionGP058GpuDoorbellRevocationAlsoRunsOnF5A47AF1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `gpu.doorbell-revocation` also runs on the x64 machine, as the host of an SVM guest with nested paging. The plan asks QEMU for an emulated processor that has both (`check-gpu-guest.sh`: the TCG accelerator and `-cpu max,vendor=AuthenticAMD,svm=on,npt=on`; `TARWIN_QEMU_X64_CPU` overrides the model), so the run does not depend on the host's processor. The image builds nested page tables (`GuestRadixTables`, format `npt`) that map the world's few pages and leave the doorbell page unbacked, and runs a kernel at CPL 0 whose four-level tables are the client's address space and a client at CPL 3. The kernel's descriptor tables, task state and stack are one page the hosting machine fills before the first run; the kernel's code is a page of exception thunks and a system-call entry that report what was taken with VMMCALL, and the case reads the frame the processor pushed on the kernel's stack and CR2 where they lie. No exception is intercepted: the client's page faults and system calls go to the kernel directly. Every nested page fault on the doorbell page goes to `TvGpuDoorbellPage`. The processor reports the direction (and a fetch) in the exit; the width and length come from the client's instruction, read in place from its code page, and the access is accepted only when the instruction's own address translates, through the client's tables, to the doorbell page. An accepted store resumes the client after the instruction. A load, a refused store or a fetch the device model faults is delivered to the kernel as a general-protection exception with error code zero, injected on the next entry. The translation input of `DoorbellEnforcement.decide` is derived from the leaf `x64UserPageCached` makes for writable, non-executable device memory (PAT index of the uncached type, NX set); `writeWithoutRead` is false because x64 has no writable page that cannot be read. The world runs with the port's PAT value (`x64CachePat`) so the leaf's index selects the type the port means. The case first requires SVM with nested paging, not disabled by firmware, and fails where they are missing. This amends GP-057, which left x64 out.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires doorbell attributes and revocation in the GPU suite on every accepted architecture. GP-057 left x64 out because the plain q35 machine has a virtualization extension only when the host does; an emulated processor has SVM and nested paging on any host, and `tarwin-hv`'s own x64 stage-two diagnostic already runs that way. x64 has no bus-error exception that carries an address: an access the platform refuses is a general-protection exception or a machine check, and a machine check needs error-reporting banks the world's kernel would have to own. #GP(0) from user level is distinct from the page fault (#PF, with its error code and CR2) the client's own translation raises, so the kernel's state shows which party refused; since #GP carries no address the kernel takes it from the instruction the client was at, or from the instruction pointer when that is the fetched address. Intercepting nothing but what the hosting machine handles, with every instruction intercept on, makes anything the world does outside the case's account end the run. SVM gives no instruction length for a nested page fault, hence the decode; checking the decoded address against the client's own tables ties the fault to the instruction rather than trusting the exit alone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2670, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
