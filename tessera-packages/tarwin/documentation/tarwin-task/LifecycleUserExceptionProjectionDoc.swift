import DocKit

@DocPage(id: "tarwin/task/user-exception-projection")
public enum LifecycleUserExceptionProjectionDoc {
  public static var nodes: [DocNode] {
    [
      DocNode.title("User exception projection"),
      DocNode.link("Tarwin specification, section 11.4", destination: "doc:tarwin"),
      DocNode.link(
        "Exception delivery lifecycle", destination: "doc:tarwin/task/exception-delivery-lifecycle"),
      DocNode.paragraph(
        "A user synchronous exception crosses three ownership boundaries before delivery. The architecture trap dispatcher proves machine evidence, the loader proves which executable sites belong to `.tirtrap` tables registered for the process, and the memory owner alone can decide whether an instruction or data abort is really unmapped-memory, permission, tag-check, backing or guard evidence. `LifecycleUserExceptionProjection` is the narrow lifecycle join of the architecture and loader truths; `LifecyclePageFaultExceptionProjection` then completes memory-owner evidence."),
      DocNode.heading("Exact fault meaning"),
      DocNode.paragraph(
        "The projection never turns one machine trap into a nearest-named user fault. aarch64 branch-target evidence is the exact forward-edge integrity fault; aarch64 pointer-authentication evidence remains an uncoded pointer-authentication fault unless a more exact contract exists; x64 and rv64 retain their distinct forward-edge and backward-edge software-check meanings. Lazy-vector residue, physical memory-access faults, contradicted control-flow evidence and unknown machine classes fail closed as invalid machine evidence rather than entering user exception delivery."),
      DocNode.heading("Intentional TIR traps"),
      DocNode.paragraph(
        "A `.tirtrap` site overrides only the machine evidence an intentional trap instruction can produce: a debug trap on aarch64 or rv64, and an undefined-instruction exception on x64. The lookup key is the exact interrupted program counter. A page fault, alignment fault or control-flow fault at the same address remains the machine fault because the registered trap instruction never executed. A zero trap-table code is malformed evidence, not an ordinary breakpoint, and therefore fails closed."),
      DocNode.heading("Memory-owner boundary"),
      DocNode.paragraph(
        "Instruction and data aborts are inputs to demand paging first. Only after paging terminates does the memory owner's projection prove whether the terminal cause is an unmapped page, a permission violation, a tag-check failure, a backing failure or a guard. Lifecycle must not infer those meanings from the architecture's abort bit pattern because doing so would bypass the process memory map's ownership contract."),
      DocNode.heading("Scale and isolation"),
      DocNode.paragraph(
        "Production composition borrows the faulting process's `ProcessImageTables`. The table lookup is logarithmic in that process's registered executable sites, reads no user memory and never scans another process. Repeated cross-ISA projection is covered by `LifecycleUserExceptionProjectionTests.testProjectionAndTrapLookupStayBoundedAtScale`, so exact classification stays bounded even under a dense exception stream."),
    ]
  }
}
