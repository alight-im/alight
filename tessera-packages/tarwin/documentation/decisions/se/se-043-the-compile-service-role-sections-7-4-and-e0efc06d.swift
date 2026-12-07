import DocKit

/// DocKit conversion of `SE-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-043 — The compile-service role (sections 7.4 and 25.3 rule 1) is a single kernel slot…", path: "tarwin/decisions/se/se-043-the-compile-service-role-sections-7-4-and-e0efc06d")
enum DecisionSE043TheCompileServiceRoleSections7E0EFC06D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The compile-service role (sections 7.4 and 25.3 rule 1) is a single kernel slot assigned at process start by a holder of `Launch` authority to a system-profile image signed by a release or enrolled platform key; developer and device keys never confer it. The holder's proof carries an assignment epoch, so a proof dies with the process. A Code memory object goes filling, frozen, sealed: only the role holder writes while filling, freezing requires zero writable mappings and closes writes for good, and sealing verifies the device signature over a 64-byte transcript (`TWSEAL1\0`, kind, architecture, train, page size, page count, BLAKE3 root). A failed signature makes the object invalid forever. Sealed objects map Read|Execute only, on the sealing device only; a dynamic-TIR object additionally needs `tessera.tir.dynamic` on the mapping target, a shipped-TIR object does not. A sealed object outlives the service that sealed it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the role and the seal but not how the kernel recognises the service or what the device signature covers. Identity grants no authority (section 4), so the role comes from `Launch` authority plus a trusted system image. Freezing before measuring means the measured bytes are the executed bytes; the transcript binds kind and target so a seal cannot be replayed as another kind, architecture or train.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1594, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
