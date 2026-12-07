import DocKit

/// DocKit conversion of `LD-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-137 — Sections 7.2 (steps 3 to 5), 11.2 step 1 and 25.4 name the parts of starting an…", path: "tarwin/decisions/ld/ld-137-sections-7-2-steps-3-to-5-11-8aa56239")
enum DecisionLD137Sections72Steps3To8AA56239 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sections 7.2 (steps 3 to 5), 11.2 step 1 and 25.4 name the parts of starting an executable (final protections, relocation and import writes, registration of unwind and trap tables, the entry address, the process's entitlements) but not the order a kernel runs them in over memory objects, nor what a launch that stops part-way leaves. `TarwinLoaderMemory` (`ImageProcessLaunch.swift`) fixes it. `KernelProtectedData.loadBoundProcess` computes the page protections from the admitted image itself (`planImageLoadProtections`), never taking them from the caller, and runs `loadProcess` (LD-136) with a binding installer as the loader's writes, given the `ImagePlacementReservation` the process's addresses were drawn with; the reservation must start at the address the process reserved and span the staging buffer, else nothing is done. The installer is an `ImageProcessBinder`: `ArmImageBinder` (`bindArmImageInPlace`) or `PlainImageBinder` (`bindPlainImageInPlace`). The installer plans the protections again for its own checks; the two plans are compared after the load and a difference unloads the process. `launchExecutable` is that load for an admitted executable, then two checks: the entry lies in a page the plan makes present and executable, and `prepareProcess` stores the process's entitlement record (the signed mask within the job ceiling). Either failing unloads the process, so a launch that is not `.launched` leaves no mapping, attachment, code-signing reference or entitlement record. The address returned as the entry is the placement's base plus the image's entry. `endLaunchedProcess` discards the entitlement record and unloads. Code pages are not populated by the launch: they arrive at page-in (`codePageFault`) or by `populateImageCode`. A library is `loadBoundProcess` alone and records no process.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        One order, so no caller can map an image under protections other than the ones its signed bytes give, bind it for an address the process does not have, or leave a process with an image but no entitlement record (or the reverse). Planning twice instead of sharing one buffer keeps the plan `loadProcess` reads apart from the buffers the installer writes.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        Sections 7.2, 11.2 and 25.4 give the steps; the spec is silent on their order over memory objects and on partial failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2633, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
