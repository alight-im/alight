import DocKit

/// DocKit conversion of `GP-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-059 — Sections 13.13 and 22.1 rule 2 make GPU memory one term of a process's footprint, and…", path: "tarwin/decisions/gp/gp-059-sections-13-13-and-22-1-rule-2-daed53ac")
enum DecisionGP059Sections1313And221DAED53AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sections 13.13 and 22.1 rule 2 make GPU memory one term of a process's footprint, and section 11.1 limits the footprint by job; the job tree keeps one number per process (`KernelTaskSpace.setFootprint`). The specification does not say who writes that number when two owners change it, the memory package as pages become resident, compressed or freed and device-local memory as a driver describes and releases it. `KernelGpuFootprints` (`tarwin-gpu/gpu-kernel`) is the one writer: it holds the two terms of each process (GPU bytes and the memory package's bytes) and sets their sum in the job tree under one lock, so neither owner can overwrite the other's term with a sum made from a stale reading. `charge` and `release` answer `DeviceMemoryCallMachine.chargeDeviceMemory` and `releaseDeviceMemory`; `setMemoryBytes(of:to:)` is the memory package's entry and `gpuBytes(of:)` the GPU component of `processFootprint`. A charge the job tree refuses is `overLimit` (status 30) and changes nothing; a process that is to terminate or has left its job is `clientExiting`; a release after termination takes nothing, because the job stopped counting the process when it left (section 11.5). Records are caller-pinned, found by the address of the process's header in an open-addressed table and freed when both terms are zero, so an operation costs the same however many processes have a footprint. A table with no free record refuses the charge as `overLimit` rather than leave memory uncounted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        11.1, 13.13, 22.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2671, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
