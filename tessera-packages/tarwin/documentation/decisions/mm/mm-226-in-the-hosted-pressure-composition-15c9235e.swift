import DocKit

/// DocKit conversion of `MM-226` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-226 — In the hosted pressure composition, HostedPressureAddressSpace separates the bytes its…", path: "tarwin/decisions/mm/mm-226-in-the-hosted-pressure-composition-15c9235e")
enum DecisionMM226InTheHostedPressureComposition15C9235E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In the hosted pressure composition, `HostedPressureAddressSpace` separates the bytes its `HostedAddressSpace` itself holds from `additionalFootprint`, the kernel memory the composition charges to the same process. Victim selection, footprint-limit enforcement and the recorded jetsam event use their sum; reclamation candidates still come only from the address space.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.13 makes kernel memory charged to the process part of the footprint section 13.10 compares, while the hosted task object cannot know the kernel's handle, port, channel and metadata accounting. Carrying the charged remainder explicitly lets the composition supply its exact accounting without letting reclamation treat memory it cannot release as a reclaimable page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2699, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
