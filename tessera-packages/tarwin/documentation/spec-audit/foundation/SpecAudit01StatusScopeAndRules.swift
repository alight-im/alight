import DocKit

/// Specification audit for §1, Status, scope and rules for implementers. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 11763–11808.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§1 Status, scope and rules for implementers — Partial", path: "tarwin/spec-audit/foundation/01-status-scope-and-rules")
enum SpecAudit01StatusScopeAndRules {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 11763–11808. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "11763-11808")
            .docAttribute("audit-source-sha256", "a29ca308fee091e96b4dbf65555daecfd5ad8ed5e82c155ea4a7205d4ea817eb")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        §1.4 rule 2 (Swift only, Embedded Swift, strict concurrency): the kernel
          packages are Swift; the freestanding gate is
          `conformance/check-embedded.sh`. Gap: `TarwinNet` fails the
          no-allocation embedded gate. `Tarboot` passes it for the three targets
          now that the gate compiles its `Signing` sources with the rest of the
          module, after `TarwinSecurity`, which they import (it had failed on
          `BootSignerClass` not being found, not on an allocation); `TarwinDevice` (DV-091), `TRFS` and
          `TRFSBlock` pass it. `tarwin-device/Sources/TarwinFirmware` (AML and
          device-tree interpretation, DV-092) allocates and is outside the gate.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "11765-11773")

        DocMarkdown(#"""
        §1.4 rule 3 ("A section is implemented when its conformance tests (section
          34) pass on aarch64, x64 and rv64"): not met by any section.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "11774-11775")

        DocMarkdown(#"""
        §1.4 rule 1 (choices recorded in Appendix B format): met,
          [decisions.md](decisions.md). Qualified at 3717: 176 decisions are
          recorded only in package files and four identifiers are used twice
          (section 38).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "11776-11779")

        DocMarkdown(#"""
        §1.4 rule 2, in the linked image: `tessera/build/tarwin-kernel/build-kernel.sh`
          compiles every listed module with `-enable-experimental-feature Embedded
          -no-allocations` and fails on `TarwinNet` unless
          `TARWIN_KERNEL_PARTIAL=1` (its README, "What is not composed yet").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "11780-11783")

        DocMarkdown(#"""
        Packages not named in §36.1's table: see §36.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "11784-11784")

        DocMarkdown(#"""
        Re-read at 2583, with the rules numbered as the section numbers them
          (the three entries above carried the wrong rule numbers until then).
          **Gap §1.4 rule 2** ("Assembly appears only in architecture-specific
          entry, exception and context-switch code, isolated in the `tarwin-arch-*`
          packages. No other language is used"): a search of `tarwin/` for
          assembly and C sources outside the `tarwin-arch-*` packages and outside
          tests finds four places. The linked image assembles only
          `tarwin-arch-*/Sources/*Asm/Entry.S` (`build-kernel.sh:189`), so none of
          the four is in it today.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "11785-11793")

        DocMarkdown(#"""
        `trfs/Sources/TRFSAesAsm/{Aarch64,Rv64,X64}.S` (ST-051): the AES
            instructions of §20.3. It is not entry, exception or context-switch
            code and not in a `tarwin-arch-*` package.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "11794-11796")

        DocMarkdown(#"""
        `tarwin-update/trampoline/{aarch64,rv64,x64}.S` (UP-021): the
            soft-reboot trampoline of §29.3 step 3. It is entry code, outside the
            `tarwin-arch-*` packages.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "11797-11799")

        DocMarkdown(#"""
        `tarboot/soc/aarch64/Entry.S`, `tarboot/soc/qemu/kernel/Entry.S` and
            `early.S`, `tarboot/uefi/aarch64/Entry.S`: Tarboot's own entry code.
            §5 specifies Tarboot in this document, and §36.1 gives it a package
            of its own, so the rule's "isolated in the `tarwin-arch-*` packages"
            cannot hold for it as written (open question 13).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "11800-11804")

        DocMarkdown(#"""
        `tarwin-task/Sources/CTarwinTaskGate/Policy.c` and `Entry.S`: C over
            Mach and pthread interfaces, a target of the hosted task gate only
            (`tarwin-task/Package.swift:22`). It is not kernel code, but it is
            another language in a kernel package.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "11805-11808")
    }
}
