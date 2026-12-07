import DocKit

/// DocKit conversion of `PN-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-042 — What turns a port's saved kernel fault into a panic is code in the nested package…", path: "tarwin/decisions/pn/pn-042-what-turns-a-port-s-saved-kernel-fault-2ecde5df")
enum DecisionPN042WhatTurnsAPortSSaved2ECDE5DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What turns a port's saved kernel fault into a panic is code in the nested package `faults/` (module `TarwinPanicFaults`), over the three ports' published trap-frame offsets. The frame is read through a closure, word by offset, and the stacks through another; the module forms no pointer. Each port's half is compiled only where that port's module can be imported, so a kernel build, which has one port, gets one, and the host tests get all three. The capture's register section is, in order: aarch64 x0 to x30, SP, ELR, SPSR, ESR, FAR (36 words); x64 the frame's sixteen general registers in its order, RIP, RFLAGS, CS, SS, error code, vector, CR2 (23 words); rv64 x1 to x31, sepc, sstatus, scause, stval (35 words); each word little-endian. The backtrace starts at the interrupted program counter and frame pointer, not the handler's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §18.3 makes every kernel fault outside a copy routine a panic, and §28.4 wants the registers of every CPU; the registers that explain a fault are the interrupted ones, which only the trap frame has. Each composition (the linked kernel, a probe on a port's real trap entry) would otherwise write the same offset table. A package of its own for PN-036's reason: the base package must not resolve the ports. Reading through closures keeps the module free of `unsafe` and lets the tests compare the section with what each port's own frame view reads. The control registers follow the general ones so a reader finds the fault's syndrome and address in the record without the log tail.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2806, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
