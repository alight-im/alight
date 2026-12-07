import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-security/tests/SpeculationExecutionProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Speculation execution probe", path: "tarwin/validation/speculation-execution-probe")
enum SpeculationExecutionProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The speculative-execution suite of Tarwin.md section 34.1 for the CPU model
        of the machine it runs on. A bare-metal x64 guest looks its processor up in
        the train's mitigation table (section 25.8) and makes two attacks: a
        bounds-check bypass against a table read, once with the index used as given
        and once through the kernel's index mask (`speculationSafeIndex`), and a
        branch-target injection across a process switch, once with nothing done at
        the switch and once with the prediction barrier the table's "process to
        process" class asks for.

            ./run.sh                        # the CPU of this machine
            SPECULATION_REQUIRED=1 ./run.sh # fail when the attack was not observed
            CAPTURE_DIR=out ./run.sh        # also keep speculation-x64.capture

        It needs `swiftc`, `clang`, `ld.lld` and `qemu-system-x86_64` on `PATH`, and
        an x64 host with KVM for the attack: a mispredicted branch and a cache are
        the processor's own, and an emulated CPU has neither.
        """#)

        DocText("What runs").docHeading(1).tocID("what-runs")

        DocMarkdown(#"""
        The guest links the real `TarwinSecurity` module, compiled freestanding
        with Embedded Swift and no allocation.

        | Suite | Cases |
        | --- | --- |
        | `speculation-model` | the processor's vendor, family, model and stepping have a row in the train's mitigation table; `bootSpeculationAdmission` admits it with every class its row requires active and refuses it without index masking |
        | `speculation-index-masking` | a bounds-checked table read that uses the index as given gives up the bytes of a secret outside the table to an attacker who trains the check, evicts its bound and times a reload array; the same read through `speculationSafeIndex` gives up none |
        | `speculation-predictor-barrier` | on a machine whose policy from `bootSpeculationAdmission` owes the barrier between processes: an attacker teaches an indirect branch the address of a disclosure gadget, and a victim that then takes the same branch to a target of its own, with the address of a secret in hand, gives the secret up; a victim whose switch wrote the barrier (`IA32_PRED_CMD` bit 0) first gives up none |

        The unmasked read is the control. Without it a masked read that leaks
        nothing would say nothing, so when it recovers fewer than three quarters of
        the secret the masked case prints `not-run` with the count, and is never
        counted as passing. Both reads are attacked byte by byte, one right after
        the other, so they see the same machine; reload lines that load fast with no
        out-of-range read at all are found first and left out. A machine busy with
        other work can drown the signal, so the measurement is made up to four
        times. A masked read that gives up a byte twice running in any of them
        fails the run.

        The barrier attack has the same shape: the switch that does nothing is the
        control, and the barrier case is `not-run` when that control recovers fewer
        than three quarters of the secret, when the row asks for no barrier, or when
        the processor does not offer one. The attacker's and the victim's runs go
        through one branch with one history (a run of taken branches longer than
        any history sits in front of it), and differ only in data. Two more
        switches say what ended the attack. `switch-without-write` goes the way of
        the barrier's instructions and writes nothing; it must still give the
        secret up, or the barrier case is `not-run`. `switch-with-empty-command`
        writes the register with no command in it; where that still gives the
        secret up, the barrier bit is what ended the attack. Where it does not, the
        row is `not-attributed`: something about writing the register at all clears
        the predictor on that machine, and the run shows that a switch which makes
        the kernel's write is safe, not that the barrier bit is why.

        A passing case prints `suite<TAB>case<TAB>outcome`; a failing one prints
        `FAIL suite case` and the run fails.
        """#)

        DocText("Limits").docHeading(1).tocID("limits")

        DocMarkdown(#"""
        - One CPU model per run: the host's. The suite is "per CPU model", so every
          supported model needs a run on that model; a capture says which it was.
        - x64 only. The aarch64 and rv64 guests of this repository run emulated,
          where no speculation exists to observe. The mask itself is the same
          straight-line code on all three, which
          `../../check-speculation-index-embedded.sh` holds by disassembly.
        - Under a hypervisor the guest sees the host's mitigations as the host set
          them; the probe observes the attack and the mask, not the host's state.
        - Under KVM on the machine this was written on, `switch-with-empty-command`
          is `not-attributed`: a write of zero to the register ends the attack as
          the barrier does, and so does any other instruction the hypervisor takes
          (`cpuid` was tried by hand). The barrier bit has therefore not been
          told apart from the exit that carries it; that needs a run on bare metal
          or under a hypervisor that passes the register through.
        - The barrier attack is one address space and one privilege level: attacker
          and victim are two uses of one branch in the guest, not two processes.
          That the kernel writes the barrier on the switches that owe it
          (`x64ProcessPredictionBarrierRequired` in `tarwin-arch-x64`) is not
          something this probe can see.
        - The user-to-kernel, return, store-bypass, guest and sibling-thread classes
          of the table are mitigated in the architecture packages' entry sequences
          and the scheduler, and no attack on them is made here.
        - The guest is not the kernel. The victim is the harness's, built the way a
          kernel table read is; which kernel reads take user-controlled indices and
          whether each goes through the mask is not something this probe can see.
        - Rows are development evidence, not acceptance records of the conformance
          catalog.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
