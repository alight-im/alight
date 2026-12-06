import DocKit

/// Verification contract and checkpoint census for the systems specification-audit conversion.
///
/// This page is shard-local conversion metadata. It does not alter the evidence ledger and does not replace the markdown source while that source remains canonical.
@DocPage(title: "Tarwin systems specification audit verification", path: "tarwin/spec-audit/systems/conversion-verification")
enum SystemsSpecAuditConversionVerification {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This page records how the §19–§35 systems audit conversion is checked and the exact checkpoint census for that conversion. It is living shard metadata: a change to the systems markdown ledger or to any systems audit page must refresh the census and the checks in the same request.
        """#)

        DocText("Fidelity invariant").docHeading(1).tocID("fidelity-invariant")

        DocText(#"""
        The systems shard is faithfully converted only when four independent checks pass for every section page. First, every nonblank transformed markdown ledger line must equal the corresponding nonblank DocKit payload line exactly and in order. Second, every Swift source in the shard must parse as Swift. Third, the strict DocKit compiler extraction must produce one page at each declared canonical path with zero diagnostics. Fourth, the source-range and status provenance must agree with the markdown heading. Page scaffolding, the leading status node, section headings and blank layout lines are outside the payload comparison; no ledger content line is outside it.
        """#)

        DocText(#"""
        The payload comparison is deliberately mechanical. It does not judge whether an audit entry is current, whether evidence is strong or whether a gap has since been closed by implication. Those judgements belong to the rolling markdown ledger. The DocKit conversion must not summarise, reorder, repair or omit them.
        """#)

        DocText("Flat-document transformations").docHeading(1).tocID("flat-document-transformations")

        DocText(#"""
        The source section heading is represented by the page title and leading status node rather than repeated as ledger payload. Blank markdown lines become layout separation between DocKit nodes rather than content. Hard line wrapping and all remaining indentation are preserved inside the payload lines.
        """#)

        DocText(#"""
        Top-level markdown dash bullets become `•`, first-level nested dash bullets become `◦` and second-level nested dash bullets become `▪`. Numbered rows inside an entry remain numbered rows verbatim: their numbers carry the source ordering and are not rewritten as bullets.
        """#)

        DocText(#"""
        Markdown strong-emphasis delimiters are removed. Plain single-asterisk emphasis is removed only when it is paired prose emphasis; asterisks used in arithmetic, wildcard text or identifiers remain source text. Markdown links are flattened so the visible label is followed by its target in prose. No other citation, identifier, punctuation or line-break evidence is normalised.
        """#)

        DocText("Verification procedure").docHeading(1).tocID("verification-procedure")

        DocText(#"""
        The ledger check extracts the raw `DocText` payload blocks after each page's fidelity note, removes the eight-space result-builder indentation and concatenates their nonblank lines in order. It applies the transformations above to the markdown section body, drops blank markdown lines and compares the two line sequences as whole strings. A difference in even one space, citation, identifier or nested marker is a conversion failure.
        """#)

        DocText(#"""
        The scan check then looks for conversion residue in the seventeen section pages: markdown strong-emphasis delimiters, markdown inline-link syntax, markdown dash bullet markers and paired prose emphasis delimiters. The scan is expected to find none. Arithmetic asterisks, wildcard asterisks and underscores inside identifiers are source content and are not residue. The same pass checks provenance: each source range starts at its markdown section heading and ends at the final nonblank line before the next section, whether or not a blank separator line follows that final line, and the page title, leading status node and documentation comment carry the section title and status exactly. It also requires the shard index to name every section page exactly once with that same title, status and canonical path.
        """#)

        DocText(#"""
        The syntax check parses every Swift file in `tessera-packages/tarwin/documentation/spec-audit/systems` in the Swift compiler's parse mode. It is a syntax gate for these source-extracted pages, not a claim that the whole DocKit package or the central documentation index has been type-checked in the same operation.
        """#)

        DocText(#"""
        The structural check builds the `dockit` product and runs a strict documentation build over this directory. That exercises page metadata, raw-string extraction, flat result-builder recognition, heading modifiers, section derivation, search indexing and renderer-catalog construction. It must produce every shard page at its declared canonical path with zero warnings or other diagnostics.
        """#)

        DocText("Checkpoint census").docHeading(1).tocID("checkpoint-census")

        DocText(#"""
        The verified systems conversion carries 628 top-level audit ledger entries and 12,942 nonblank transformed payload lines across the seventeen section pages. Each top-level entry is one payload node, so nested evidence rows remain inside the chronological audit entry that owns them.
        """#)

        DocText(#"""
        §19 Device access and the kernel side of DeviceKit: 71 entries, 1,771 payload lines.
        §20 Storage: 30 entries, 645 payload lines.
        §21 Networking: 70 entries, 1,105 payload lines.
        §22 GPU and accelerator support: 41 entries, 799 payload lines.
        §23 The hypervisor: 22 entries, 530 payload lines.
        §24 The reference virtual machine monitor: 45 entries, 938 payload lines.
        """#)

        DocText(#"""
        §25 Security: 32 entries, 771 payload lines.
        §26 Power and thermal management: 44 entries, 901 payload lines.
        §27 Probes: 26 entries, 545 payload lines.
        §28 Observability and debugging: 38 entries, 865 payload lines.
        §29 Updates and soft reboot: 40 entries, 1,009 payload lines.
        §30 Panics, watchdogs and recovery: 37 entries, 732 payload lines.
        """#)

        DocText(#"""
        §31 LibTessera on Tarwin: 49 entries, 736 payload lines.
        §32 Limits: 8 entries, 193 payload lines.
        §33 Versioning: 9 entries, 246 payload lines.
        §34 Conformance and performance: 58 entries, 1,109 payload lines.
        §35 Diagnostics: 8 entries, 47 payload lines.
        """#)

        DocText("Checkpoint result").docHeading(1).tocID("checkpoint-result")

        DocText(#"""
        At this conversion checkpoint all seventeen section pages compare exactly: zero missing lines, zero added payload lines, zero reordered lines and zero content differences. The residual-markdown, source-range, status and shard-index scans are clean, every Swift file in the systems shard passes the parse gate, and strict `dockit` extraction produces nineteen pages and 727 flat nodes with zero warnings or other diagnostics.
        """#)

        DocText(#"""
        A later fold of the rolling audit invalidates this census when it changes the systems ledger. The correct response is not to drop the check or preserve a stale count: update the affected section pages, update this census and rerun the exact line comparison, residue, provenance and shard-index scans, parse gate and strict structural extraction in the same request.
        """#)
    }
}
