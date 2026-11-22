# Speculation execution probe

The speculative-execution suite of Tarwin.md section 34.1 for the CPU model
of the machine it runs on. A bare-metal x64 guest looks its processor up in
the train's mitigation table (section 25.8) and makes a bounds-check-bypass
attack against a table read, once with the index used as given and once
through the kernel's index mask (`speculationSafeIndex`).

    ./run.sh                        # the CPU of this machine
    SPECULATION_REQUIRED=1 ./run.sh # fail when the attack was not observed
    CAPTURE_DIR=out ./run.sh        # also keep speculation-x64.capture

It needs `swiftc`, `clang`, `ld.lld` and `qemu-system-x86_64` on `PATH`, and
an x64 host with KVM for the attack: a mispredicted branch and a cache are
the processor's own, and an emulated CPU has neither.

## What runs

The guest links the real `TarwinSecurity` module, compiled freestanding
with Embedded Swift and no allocation.

| Suite | Cases |
| --- | --- |
| `speculation-model` | the processor's vendor, family, model and stepping have a row in the train's mitigation table; `bootSpeculationAdmission` admits it with every class its row requires active and refuses it without index masking |
| `speculation-index-masking` | a bounds-checked table read that uses the index as given gives up the bytes of a secret outside the table to an attacker who trains the check, evicts its bound and times a reload array; the same read through `speculationSafeIndex` gives up none |

The unmasked read is the control. Without it a masked read that leaks
nothing would say nothing, so when it recovers fewer than three quarters of
the secret the masked case prints `not-run` with the count, and is never
counted as passing. Both reads are attacked byte by byte, one right after
the other, so they see the same machine; reload lines that load fast with no
out-of-range read at all are found first and left out. A machine busy with
other work can drown the signal, so the measurement is made up to four
times. A masked read that gives up a byte twice running in any of them
fails the run.

A passing case prints `suite<TAB>case<TAB>outcome`; a failing one prints
`FAIL suite case` and the run fails.

## Limits

- One CPU model per run: the host's. The suite is "per CPU model", so every
  supported model needs a run on that model; a capture says which it was.
- x64 only. The aarch64 and rv64 guests of this repository run emulated,
  where no speculation exists to observe. The mask itself is the same
  straight-line code on all three, which
  `../../check-speculation-index-embedded.sh` holds by disassembly.
- Under a hypervisor the guest sees the host's mitigations as the host set
  them; the probe observes the attack and the mask, not the host's state.
- Only the bounds-check bypass is attacked. The branch-target, return,
  store-bypass and sibling-thread classes of the table are mitigated in the
  architecture packages' entry sequences and the scheduler, and no attack
  on them is made here.
- The guest is not the kernel. The victim is the harness's, built the way a
  kernel table read is; which kernel reads take user-controlled indices and
  whether each goes through the mask is not something this probe can see.
- Rows are development evidence, not acceptance records of the conformance
  catalog.
