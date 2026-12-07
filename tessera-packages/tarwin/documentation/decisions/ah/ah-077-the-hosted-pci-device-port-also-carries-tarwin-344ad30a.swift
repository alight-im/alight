import DocKit

/// DocKit conversion of `AH-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-077 — The hosted PCI device port also carries tarwin-device's programming sequencers, not…", path: "tarwin/decisions/ah/ah-077-the-hosted-pci-device-port-also-carries-tarwin-344ad30a")
enum DecisionAH077TheHostedPciDevicePortAlso344AD30A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted PCI device port also carries tarwin-device's programming sequencers, not only its enumeration walker (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedDevice/PortProgramming.swift`). `HostedPCIResetBus` is the `PciResetBus` of one enumerated function and the bridge above it; `HostedPCIMsiConfig` is its `MsiConfigPlatform`; and `HostedPCIMsiXTable` is its `MsiXTablePlatform`. All three translate protocol accesses into the ECAM and memory windows a kernel would have mapped. Configuration reads that no function completes are nil rather than the all-ones value of a real register, so reset sequencing can refuse absent hardware without mistaking a genuine all-ones register for absence. MSI-X table accesses reread the BAR base on every access rather than remembering a host pointer, because reset or reprogramming can stale that address. The adapters do no sequencing, retrying or verification of their own: those remain tarwin-device's code under test.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 18.2 and 19.6 require MSI and MSI-X vectors to be programmed and activated in exact order and PCI function reset to be sequenced through the function and bridge registers, but they do not say how a hosted machine exposes those register interfaces. Protocol conformances in the hosted port let the kernel package's own state machines run against hardware behavior instead of a scripted test double. Keeping the adapters narrow preserves the layering of AH-074: tarwin-device owns the algorithm and tarwin-arch-hosted owns only the meaning of an access. `HostedPortProgrammingTests` covers MSI delivery after activation, masked MSI-X batch programming and entry activation, refusal to unmask a substituted message, the full function-reset sequence with configuration restoration, and entry programming cost at 4 and 2,048 table entries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2735, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
