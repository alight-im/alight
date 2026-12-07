import DocKit

/// DocKit conversion of `GP-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-068 — TvGpuDoorbellStore (drivers/tvgpu/Sources/TvGpuGuest/DoorbellStore.swift) is the…", path: "tarwin/decisions/gp/gp-068-tvgpudoorbellstore-drivers-tvgpu-sources-tvgpuguest-2de0a3eb")
enum DecisionGP068TvgpudoorbellstoreDriversTvgpuSourcesTvgpuguest2DE0A3EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TvGpuDoorbellStore` (`drivers/tvgpu/Sources/TvGpuGuest/DoorbellStore.swift`) is the move-only client-side doorbell object: it performs exactly one release-ordered aligned 32-bit zero store at offset zero of the granted page. The value zero is arbitrary because MosaicDisplay ignores the stored value; release order is not, since the edge must not become visible before the command slot whose publication it reports. The object never reads the page, because every conforming load faults, and it validates only pointer alignment. The driver service owns the mapping's lifetime, page size, device epoch and uncached/NX enforcement and destroys the value before unmapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay defines the device-model effect of the trapped store but does not name the client-side object or its ordering relative to ring publication. A concrete hook removes the otherwise implicit requirement that every family backend write its own platform store, while making the ordering requirement explicit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2721, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
