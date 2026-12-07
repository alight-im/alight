import DocKit

/// DocKit conversion of `VM-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-052 — Section 24.2 says of CPUs \"Up to the host's count; topology and features the…", path: "tarwin/decisions/vm/vm-052-section-24-2-says-of-cpus-up-to-8862df56")
enum DecisionVM052Section242SaysOfCpus8862DF56 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.2 says of CPUs "Up to the host's count; topology and features the configuration selects from the host's". The KVM-hosted machine took any count to 254 and described the host as the guest itself, with no feature selected. A host gate now says how many processors the host has and which feature groups all of them have (`TvmmHostGate.hostCpuCount`, `hostCpuFeatures`; over KVM, the online processors and what `KVM_GET_SUPPORTED_CPUID` offers); `HostMachineConfiguration.cpus` above the count is refused, and `cpuFeatures` selects groups (`TvmmX64Features`, the same word as the kernel's HV-030, kept equal by a test in `tarwin-hv/tests/TarwinHVPortTests`), by default all the host has. The selection is the create word; the KVM gate refuses a word the host cannot serve and gives each vCPU the host's identification less the withheld groups, leaf 0xD included. A snapshot records the word and is restored only into a machine created with the same one. The guest's processors remain cores of one socket: the kernel answers CPUID topology leaves from the vCPU index and section 23.3's create call has no topology argument, so a socket or thread layout is not selectable yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A guest that will be snapshotted, restored or migrated must not find features its next host lacks; the bound on the count keeps a guest from being promised parallelism the host cannot give. Recording the word in the snapshot turns a restore on lesser processors into a refusal instead of a guest faulting on an instruction it was told it had.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1917, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
