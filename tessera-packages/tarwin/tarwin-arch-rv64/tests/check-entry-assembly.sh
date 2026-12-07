#!/bin/sh
# Cross-assemble the rv64 entry primitives and check their link boundary.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/rv64-clang.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

"$clang" --target=riscv64-unknown-elf -march=rv64imafdc \
  -menable-experimental-extensions -c \
  "$root/Sources/TarwinArchRv64Asm/Entry.S" -o "$out/Entry.o"

defined="$out/defined"
llvm-nm --defined-only "$out/Entry.o" >"$defined"
for symbol in \
  tarwin_rv64_kernel_entry \
  tarwin_rv64_secondary_entry \
  tarwin_rv64_context_init \
  tarwin_rv64_context_switch \
  tarwin_rv64_context_switch_process \
  tarwin_rv64_fp_save \
  tarwin_rv64_fp_restore \
  tarwin_rv64_fp_kernel_defaults \
  tarwin_rv64_trap_entry \
  tarwin_rv64_sret_frame \
  tarwin_rv64_user_load8 \
  tarwin_rv64_user_load8_access \
  tarwin_rv64_user_load8_fixup \
  tarwin_rv64_user_store8 \
  tarwin_rv64_user_store8_access \
  tarwin_rv64_user_store8_fixup \
  tarwin_rv64_copyin \
  tarwin_rv64_copyin_head_access \
  tarwin_rv64_copyin_chunk_access \
  tarwin_rv64_copyin_tail_access \
  tarwin_rv64_copyin_byte_access \
  tarwin_rv64_copyin_fixup \
  tarwin_rv64_copyout \
  tarwin_rv64_copyout_head_access \
  tarwin_rv64_copyout_chunk_access \
  tarwin_rv64_copyout_tail_access \
  tarwin_rv64_copyout_byte_access \
  tarwin_rv64_copyout_fixup \
  tarwin_rv64_populate_user_copy_faults \
  tarwin_rv64_sfence_vma \
  tarwin_rv64_sinval_vma \
  tarwin_rv64_hfence_gvma \
  tarwin_rv64_hfence_vvma \
  tarwin_rv64_write_hypervisor_control \
  tarwin_rv64_read_hypervisor_control \
  tarwin_rv64_guest_run \
  tarwin_rv64_guest_system_capture \
  tarwin_rv64_guest_system_publish \
  tarwin_rv64_write_satp \
  tarwin_rv64_read_satp \
  tarwin_rv64_enter_translation \
  tarwin_rv64_enter_translation_start_address \
  tarwin_rv64_enter_translation_end_address \
  tarwin_rv64_retire_transition_root \
  tarwin_rv64_write_stvec \
  tarwin_rv64_install_percpu_base \
  tarwin_rv64_read_tp \
  tarwin_rv64_write_stimecmp \
  tarwin_rv64_read_stimecmp \
  tarwin_rv64_read_scounteren \
  tarwin_rv64_write_scounteren \
  tarwin_rv64_read_senvcfg \
  tarwin_rv64_write_senvcfg \
  tarwin_rv64_read_srmcfg \
  tarwin_rv64_write_srmcfg \
  tarwin_rv64_fence_i \
  tarwin_rv64_mask_interrupts \
  tarwin_rv64_restore_interrupts \
  tarwin_rv64_read_sstatus \
  tarwin_rv64_set_sie \
  tarwin_rv64_clear_sie \
  tarwin_rv64_take_sie \
  tarwin_rv64_wfi \
  tarwin_rv64_store_wait_load \
  tarwin_rv64_store_wait_signal \
  tarwin_rv64_store_wait \
  tarwin_rv64_pause \
  tarwin_sbi_model_identity \
  tarwin_sbi_rfence_present \
  tarwin_sbi_remote_fence_i \
  tarwin_sbi_hsm_present \
  tarwin_sbi_hsm_status \
  tarwin_sbi_hsm_start \
  tarwin_sbi_hsm_stop \
  tarwin_rv64_hart_suspend \
  tarwin_rv64_suspend_resume_entry \
  tarwin_rv64_suspend_resume_entry_address \
  tarwin_imsic_read \
  tarwin_imsic_write \
  tarwin_imsic_claim \
  tarwin_rv64_read_time \
  tarwin_rv64_read_vlenb \
  tarwin_rv64_read_hpmcounter \
  tarwin_rv64_seed_csr \
  tarwin_rv64_write_ssp \
  tarwin_rv64_ssrdp \
  tarwin_rv64_sspush \
  tarwin_rv64_sspopchk \
  tarwin_rv64_ssamoswapd \
  tarwin_rv64_mmio_load8 \
  tarwin_rv64_mmio_load16 \
  tarwin_rv64_mmio_load32 \
  tarwin_rv64_mmio_load64 \
  tarwin_rv64_mmio_store8 \
  tarwin_rv64_mmio_store16 \
  tarwin_rv64_mmio_store32 \
  tarwin_rv64_mmio_store64 \
  tarwin_rv64_mmio_order \
  tarwin_rv64_cbo_clean_blocks \
  tarwin_rv64_cbo_flush_blocks \
  tarwin_rv64_cbo_inval_blocks \
  tarwin_rv64_cbo_zero_blocks; do
  grep -q " $symbol\$" "$defined"
done

llvm-nm -u "$out/Entry.o" | awk '{print $2}' | sort >"$out/undefined"
cat >"$out/expected" <<'EOT'
tarwin_kernel_bootstrap
tarwin_rv64_exception_dispatch
tarwin_rv64_thread_work
EOT
cmp "$out/expected" "$out/undefined"

# The assembly target must satisfy every privileged symbol the Swift port
# imports. A host build compiles the extern declarations out, so this cross
# object check is the link-boundary conformance evidence for freestanding rv64.
python3 - "$root/Sources/TarwinArchRv64" "$defined" <<'PY'
import pathlib, re, sys
externs = set()
for path in pathlib.Path(sys.argv[1]).glob('*.swift'):
    externs.update(re.findall(r'@_extern\(c,\s*"([^"]+)"\)', path.read_text()))
defined = {line.split()[-1] for line in open(sys.argv[2]) if line.split()}
missing = sorted(externs - defined)
if missing:
    print('missing rv64 assembly exports: ' + ', '.join(missing), file=sys.stderr)
    raise SystemExit(1)
PY

llvm-objdump -d "$out/Entry.o" >"$out/disassembly"
grep -q sfence.vma "$out/disassembly"
# SATP activation itself must not carry a hidden whole-context flush: ASIDs
# avoid flushes on switches, and the memory composition chooses SFENCE.VMA
# only when ASID/mode evidence requires it.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
lines = [line.strip() for line in open(sys.argv[1])]
index = lines.index('tarwin_rv64_write_satp:') + 1
if lines[index] != 'csrw satp, a0':
    raise SystemExit('tarwin_rv64_write_satp does not begin with the satp write')
following = [line for line in lines[index + 1:] if line and not line.startswith('/*')]
if not following or following[0] != 'ret':
    raise SystemExit('csrw satp is not followed immediately by ret')
if index + 1 < len(lines) and 'sfence.vma' in lines[index + 1]:
    raise SystemExit('hidden SFENCE.VMA after SATP write')
PY
# LLVM's rv64 disassembler does not always render the Svinval mnemonic yet;
# accept either it or the architectural encoding word for sinval.vma a0,a1.
(grep -q sinval.vma "$out/disassembly" || grep -Eq '^[[:space:]]*[0-9a-f]+:[[:space:]]+16b50073' "$out/disassembly")
grep -q hfence.gvma "$out/disassembly"
grep -q hfence.vvma "$out/disassembly"
# Hypervisor-control publication must preserve the canonical layout, put the
# translation-control write last in the CSR sequence and fence the complete
# ownership transition before returning. Capture must read every word back in
# the same order so WARL evidence is comparable bit for bit.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
def body(symbol):
    start = text.index(symbol + ':') + len(symbol) + 1
    ends = [i for i in [text.find('.globl ', start), text.find('.section ', start)] if i >= 0]
    end = min(ends)
    result = []
    for raw in text[start:end].splitlines():
        line = raw.split('/*')[0].strip()
        if not line or line.endswith(':'):
            continue
        result.append(' '.join(line.split()))
    return result
write = body('tarwin_rv64_write_hypervisor_control')
expected_write = ['lpad 0']
for offset, csr in [
    (72, 'htimedelta'), (8, 'hedeleg'), (16, 'hideleg'), (24, 'hie'), (32, 'hvip'),
    (40, 'hcounteren'), (48, 'henvcfg'), (56, 'hgeie'), (0, 'hstatus'),
    (80, '0x60c'), (88, '0x60d'), (96, '0x60e'), (104, '0x60f'), (64, 'hgatp'),
]:
    expected_write += [f'ld t0, {offset}(a0)', f'csrw {csr}, t0']
expected_write += ['hfence.gvma zero, zero', 'hfence.vvma zero, zero', 'ret']
if write != expected_write:
    raise SystemExit('hypervisor-control publication is not the exact layout plus both architectural fences')
read = body('tarwin_rv64_read_hypervisor_control')
expected_read = ['lpad 0']
for offset, csr in [
    (0, 'hstatus'), (8, 'hedeleg'), (16, 'hideleg'), (24, 'hie'), (32, 'hvip'),
    (40, 'hcounteren'), (48, 'henvcfg'), (56, 'hgeie'), (64, 'hgatp'), (72, 'htimedelta'),
    (80, '0x60c'), (88, '0x60d'), (96, '0x60e'), (104, '0x60f'),
]:
    expected_read += [f'csrr t0, {csr}', f'sd t0, {offset}(a0)']
expected_read += ['ret']
if read != expected_read:
    raise SystemExit('hypervisor-control capture does not read the canonical image exactly')
PY
# Hypervisor fence wildcards are register-number forms, never zero values in
# general registers: each primitive must carry all four x0/non-x0 encodings.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import re, sys
text = open(sys.argv[1]).read()

def body(symbol):
    start = text.index(symbol + ':') + len(symbol) + 1
    end = text.index('.globl ', start)
    result = []
    for raw in text[start:end].splitlines():
        line = raw.split('/*')[0].strip()
        if not line or line.endswith(':'):
            continue
        line = re.sub(r'^[0-9]+:\s+', '', line)
        result.append(' '.join(line.split()))
    return result

store_wait = body('tarwin_rv64_store_wait')
expected_store_wait = [
    'lr.d.aq t0, (a0)',
    'bne t0, a1, 1f',
    'beqz a2, 2f',
    '.word 0x00d00073',
    'j 3f',
    '.word 0x01d00073',
    'li a0, 2',
    'ret',
    'li a0, 1',
    'ret',
]
if store_wait != expected_store_wait:
    raise SystemExit('tarwin_rv64_store_wait is not the exact Zawrs reservation sequence')

for symbol, instruction in [
    ('tarwin_rv64_hfence_gvma', 'hfence.gvma'),
    ('tarwin_rv64_hfence_vvma', 'hfence.vvma'),
]:
    expected = [
        'beqz a0, 1f',
        'beqz a1, 2f',
        f'{instruction} a0, a1',
        'ret',
        f'{instruction} a0, zero',
        'ret',
        'beqz a1, 3f',
        f'{instruction} zero, a1',
        'ret',
        f'{instruction} zero, zero',
        'ret',
    ]
    if body(symbol) != expected:
        raise SystemExit(f'{symbol} does not select all four architectural x0 operand forms')
PY
grep -q amoadd.d "$out/disassembly"
grep -q sret "$out/disassembly"
grep -q sspush "$out/disassembly"
grep -q sspopchk "$out/disassembly"
grep -q ssrdp "$out/disassembly"
grep -q "csrr.*ssp" "$out/disassembly"
grep -q "csrw.*ssp" "$out/disassembly"
grep -q "csrw.*stimecmp" "$out/disassembly"
grep -q "csrr.*stimecmp" "$out/disassembly"
# Written-instruction synchronization is the architecture's exact operations:
# local FENCE.I and SBI RFNC function zero, with no invented cache geometry or
# replacement firmware contract.
grep -Eq '(^|[[:space:]])fence\.i([[:space:]]|$)' "$out/disassembly"
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
def instructions(fragment):
    lines = []
    for line in fragment.splitlines():
        line = re.sub(r'/\*.*?\*/', '', line).split('#')[0].strip()
        if line and not line.endswith(':'):
            lines.append(line)
    return lines
start = text.index('tarwin_rv64_fence_i:')
end = text.index('.globl tarwin_rv64_write_stimecmp', start)
body = instructions(text[start:end])
if body != ['fence.i', 'ret']:
    raise SystemExit('local instruction-cache synchronization is not exactly fence.i then ret')
start = text.index('tarwin_sbi_rfence_present:')
end = text.index('.globl tarwin_sbi_remote_fence_i', start)
probe = instructions(text[start:end])
if probe.count('ecall') != 1 or not any(line.startswith('li a0, 0x52464e43') for line in probe) \
    or not any(line.startswith('li a7, 16') for line in probe) \
    or not any(line.startswith('li a6, 3') for line in probe):
    raise SystemExit('RFENCE presence is not the BASE probe of RFNC')
start = text.index('tarwin_sbi_remote_fence_i:')
end = text.index('/* SBI PMU wrappers', start)
remote = instructions(text[start:end])
try:
    extension = remote.index('li a7, 0x52464e43')
    selector = remote.index('li a6, 0')
    call = remote.index('ecall')
except ValueError as error:
    raise SystemExit('remote instruction fence is missing its RFENCE operands') from error
if not extension < selector < call or remote.count('ecall') != 1 or remote[-1] != 'ret':
    raise SystemExit('remote instruction fence does not make exactly RFENCE FID zero')
if any(line.startswith(('li a0,', 'li a1,', 'mv a0,', 'mv a1,')) for line in remote):
    raise SystemExit('remote instruction fence replaces the caller hart-list arguments')
PY
# Zicbom/Zicboz span loops are exact architectural encodings with rs1=a0, one
# 64-byte ascending step per iteration and full fences around the loop. The
# operation words are explicit because the baseline cross assembler need not
# know the extension mnemonic; a substituted immediate, stride or missing
# completion fence is a link-boundary failure.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
expect = {
    'tarwin_rv64_cbo_clean_blocks': '.word 0x0015200f',
    'tarwin_rv64_cbo_flush_blocks': '.word 0x0025200f',
    'tarwin_rv64_cbo_inval_blocks': '.word 0x0005200f',
    'tarwin_rv64_cbo_zero_blocks': '.word 0x0045200f',
}
for symbol, word in expect.items():
    lines = text[text.index(symbol + ':') + len(symbol) + 1:].splitlines()
    body = []
    for raw in lines:
        line = re.sub(r'/\*.*?\*/', '', raw).strip()
        line = re.sub(r'^[0-9]+:\s*', '', line)
        if not line or line.endswith(':') or line.startswith(('/*', '*', '*/')):
            continue
        body.append(line)
        if line == 'ret':
            break
    wanted = [
        'fence iorw, iorw',
        'beqz a1, 2f',
        word,
        'addi a0, a0, 64',
        'addi a1, a1, -1',
        'bnez a1, 1b',
        'fence iorw, iorw',
        'ret',
    ]
    if body != wanted:
        raise SystemExit(symbol + ' does not have the exact cache-block span loop: ' + repr(body))
PY
# Kernel per-CPU installation publishes tp and clears sscratch as one
# transition; no standalone write-ssscratch primitive may remain.
grep -Eq 'mv[[:space:]]+tp,[[:space:]]*a0' "$out/disassembly"
! grep -q tarwin_rv64_write_sscratch "$defined"
grep -q "csrrw.*siselect" "$out/disassembly"
grep -q "csrr.*sireg" "$out/disassembly"
# Claiming is one instruction: stopei read and written together.
grep -Eq "csrrw[[:space:]]+a0, *(stopei|0x15c|348), *zero" "$out/disassembly"
# Machine identity reads BASE function IDs 4, 5 and 6 in order and publishes
# the three output qwords only after the third ECALL has succeeded.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('tarwin_sbi_model_identity:')
end = text.index('.globl tarwin_sbi_spec_version', start)
body = [line.split('#')[0].strip() for line in text[start:end].splitlines()]
body = [line for line in body if line and not line.endswith(':')]
try:
    positions = [body.index('li a6, ' + str(fid)) for fid in (4, 5, 6)]
except ValueError as error:
    raise SystemExit('machine identity is missing a BASE function selector') from error
if positions != sorted(positions):
    raise SystemExit('machine identity BASE function selectors are out of order')
ecalls = [i for i, line in enumerate(body) if line == 'ecall']
if len(ecalls) != 3 or not all(fid < call for fid, call in zip(positions, ecalls)):
    raise SystemExit('machine identity does not perform exactly three ordered BASE ECALLs')
stores = [body.index('sd s1, 0(s0)'), body.index('sd s2, 8(s0)'), body.index('sd s3, 16(s0)')]
if stores != sorted(stores) or stores[0] < ecalls[-1]:
    raise SystemExit('machine identity writes output before complete SBI success')
PY
# The SBI PMU hard-lockup wrappers name the PMU extension and the exact
# function IDs whose return conventions the Swift boundary relies on.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
functions = [
    ('tarwin_sbi_pmu_num_counters', 0),
    ('tarwin_sbi_pmu_counter_info', 1),
    ('tarwin_sbi_pmu_config_matching', 2),
    ('tarwin_sbi_pmu_counter_start', 3),
    ('tarwin_sbi_pmu_counter_stop', 4),
]
for symbol, fid in functions:
    start = text.index(symbol + ':')
    end = text.index('.globl ', start + len(symbol) + 1)
    body = [line.split('#')[0].strip() for line in text[start:end].splitlines()]
    body = [line for line in body if line and not line.endswith(':')]
    try:
        extension = body.index('li a7, 0x504d55')
        selector = body.index('li a6, ' + str(fid))
        call = body.index('ecall')
    except ValueError as error:
        raise SystemExit(symbol + ' does not make exactly its named SBI PMU call') from error
    if not extension < selector < call or body.count('ecall') != 1:
        raise SystemExit(symbol + ' orders its SBI PMU operands incorrectly')
start = text.index('tarwin_sbi_pmu_present:')
end = text.index('.globl tarwin_sbi_pmu_num_counters', start)
probe = [line.split('#')[0].strip() for line in text[start:end].splitlines()]
if not any(line.startswith('li a0, 0x504d55') for line in probe) \
    or not any(line.startswith('li a6, 3') for line in probe) or probe.count('ecall') != 1:
    raise SystemExit('the PMU presence probe is not the BASE extension probe of PMU')
PY
grep -Eq 'csrr[[:space:]]+a0, *(scountovf|0xda0|3488)' "$out/disassembly"
grep -Eq '(csrc[[:space:]]+sip, *a0|csrrc[[:space:]]+zero, *(sip|0x144|324), *a0)' "$out/disassembly"
# Both IMSIC indirect-window accesses mask SIE while borrowing siselect and
# restore the caller's original sstatus rather than enabling interrupts blindly.
test "$(grep -c 'csrrci t1, sstatus, 2' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'andi t1, t1, 2' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'csrs sstatus, t1' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
# Landing pads are the Zicfilp encoding of AUIPC x0,0. LLVM 23 renders the
# mnemonic while older renderers print the underlying instruction.
test "$(grep -Ec 'auipc[[:space:]]*zero|lpad' "$out/disassembly")" -ge 4
# A machine-context switch returns into a saved continuation when that thread
# is scheduled again; it is not a one-way transition.
! grep -q 'preconditionFailure("tarwin_rv64_context_switch returned' "$root/Sources/TarwinArchRv64/ArchitecturalPrimitives.swift"
# Initial SRET and trap return both enforce the non-restartable interrupt-
# masked boundary before publishing user-transition control state.
test "$(grep -c 'csrci sstatus, 2' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
# Trap save/restore uses the complete double-precision FP register file.
test "$(grep -c '^[^:]*:.*fsd' "$out/disassembly")" -ge 64
test "$(grep -c '^[^:]*:.*fld' "$out/disassembly")" -ge 64
# rv64.base makes RVV mandatory ordinary vector state. Context switch saves
# and restores all four architectural eight-register groups, the vector CSRs,
# and carries vlenb as heterogeneous-migration evidence. LLVM's disassembler
# does not render every vector mnemonic in this toolchain, so cross-assembly
# is the encoding check and these are exact source-boundary checks.
test "$(grep -c 'vs8r[.]v' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 8
test "$(grep -c 'vl8re8[.]v' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 8
test "$(grep -c 'csrr t0, vtype' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'csrr t0, vl' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'csrr t0, vstart' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'csrr t0, vcsr' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'vsetvl x0, t1, t0' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 2
test "$(grep -c 'csrw vstart' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'csrw vcsr' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
test "$(grep -c 'csrr a0, vlenb' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 1
test "$(grep -c 'vmv[.]v[.]i v0, 0' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 1
test "$(grep -c 'vmv[.]v[.]i v8, 0' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 1
test "$(grep -c 'vmv[.]v[.]i v16, 0' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 1
test "$(grep -c 'vmv[.]v[.]i v24, 0' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 1
# Kernel entry and both trap-return paths explicitly enable supervisor FS/VS
# before eager state access; user enablement remains the frame's sstatus.
test "$(grep -c 'li t5, 0x6600' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -ge 2
# The boot-hart entry, the secondary-hart entry and the entry of a hart that
# firmware restarts after a non-retentive idle state all establish Tarwin's
# user environment (pointer masking off) and turn control-flow integrity on
# (the firmware request for supervisor mode, senvcfg LPE|SSE for user mode)
# before any kernel code runs on the hart, per Tarwin §6.7: the one sequence
# is expanded in each. tests/ControlFlowProbe executes it,
# and tests/FirmwareIdleProbe the resume entry's.
test "$(grep -cx '    TARWIN_RV64_DISABLE_USER_POINTER_MASKING' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 3
test "$(grep -cx '    TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 3
test "$(grep -cx '    TARWIN_RV64_ENABLE_SUPERVISOR_CFI' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 3
test "$(grep -cx '    TARWIN_RV64_REQUIRE_SUPERVISOR_CFI' "$root/Sources/TarwinArchRv64Asm/Entry.S")" -eq 3
test "$(grep -Ec 'csrs[[:space:]]+senvcfg' "$out/disassembly")" -ge 4
# Pointer masking is not inherited firmware state: each of the three hart
# entries clears both senvcfg.PMM bits and proves the WARL field accepted the
# architecturally disabled value before control-flow admission or user entry.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
macro = text[text.index('.macro TARWIN_RV64_DISABLE_USER_POINTER_MASKING'):]
macro = macro[:macro.index('.endm')]
for line in (
    'li t0, 0x300000000',
    'csrc senvcfg, t0',
    'csrr t1, senvcfg',
    'and t1, t1, t0',
    'bnez t1, tarwin_rv64_bad_boot',
):
    if line not in macro:
        raise SystemExit('rv64 user pointer-mask disablement is incomplete: ' + line)
for entry in (
    'tarwin_rv64_kernel_entry:',
    'tarwin_rv64_secondary_entry:',
    'tarwin_rv64_suspend_resume_entry:',
):
    body = text[text.index(entry):]
    disable = body.index('TARWIN_RV64_DISABLE_USER_POINTER_MASKING')
    enable = body.index('TARWIN_RV64_ENABLE_SUPERVISOR_CFI')
    if not disable < enable:
        raise SystemExit(entry + ' does not disable user pointer masking before CFI admission')
PY
# The same three entries initialize every supervisor state-enable register to
# zero and prove exact readback, so no user thread can inherit custom, Zcmt or
# future extension state the kernel does not context-switch.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PYAUDIT'
import sys
text = open(sys.argv[1]).read()
macro = text[text.index('.macro TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES'):]
macro = macro[:macro.index('.endm')]
for csr in ('0x10c', '0x10d', '0x10e', '0x10f'):
    if 'csrw ' + csr + ', zero' not in macro or csr not in macro:
        raise SystemExit('rv64 user state-enable initialization is incomplete: ' + csr)
for entry in (
    'tarwin_rv64_kernel_entry:',
    'tarwin_rv64_secondary_entry:',
    'tarwin_rv64_suspend_resume_entry:',
):
    body = text[text.index(entry):]
    pointer = body.index('TARWIN_RV64_DISABLE_USER_POINTER_MASKING')
    stateen = body.index('TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES')
    cfi = body.index('TARWIN_RV64_ENABLE_SUPERVISOR_CFI')
    if not pointer < stateen < cfi:
        raise SystemExit(entry + ' does not isolate user extension state before CFI admission')
PYAUDIT
# Every entry proves both supervisor CFI mechanisms after requesting them,
# and the trap observer is state-transparent even though its proof
# deliberately raises a software-check exception.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
macro = text[text.index('.macro TARWIN_RV64_REQUIRE_SUPERVISOR_CFI'):]
macro = macro[:macro.index('.endm')]
for line in (
    'mv s2, a0',
    'mv s3, a1',
    'call tarwin_rv64_supervisor_cfi_state',
    'mv a0, s2',
    'mv a1, s3',
    'li t1, 3',
    'bne t0, t1, tarwin_rv64_bad_boot',
):
    if line not in macro:
        raise SystemExit('rv64 supervisor CFI admission proof is incomplete: ' + line)
observer = text[text.index('tarwin_rv64_supervisor_cfi_state:'):]
observer = observer[:observer.index('.size tarwin_rv64_supervisor_cfi_state')]
for line in ('csrr t2, stval', 'csrw stval, t2'):
    if line not in observer:
        raise SystemExit('rv64 CFI observer does not preserve stval')
PY
# The suspend path pushes the return address it keeps and checks it on both
# ways back: when firmware returns and when the hart is restarted.
suspend=$(sed -n '/<tarwin_rv64_hart_suspend>:/,/<tarwin_imsic_read>:/p' "$out/disassembly")
# (`sspush ra` is ce104073 and `sspopchk ra` cdc0c073, by encoding or name.)
test "$(printf '%s\n' "$suspend" | grep -Ec 'ce104073|sspush')" -eq 1
test "$(printf '%s\n' "$suspend" | grep -Ec 'cdc0c073|sspopchk')" -eq 2
# The secondary-hart veneer validates its boot block before the translation
# switch, fences exactly once after the satp write, and transfers control with
# one register jump whose target is the kernel-virtual bootstrap entry.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('tarwin_rv64_secondary_entry:')
end = text.index('tarwin_rv64_context_init:')
body = text[start:end]
lines = []
incomment = False
for raw in body.splitlines():
    line = raw.strip()
    if not line:
        continue
    # Drop C-style comment lines before inspecting the instruction stream.
    while line:
        if incomment:
            close = line.find('*/')
            if close < 0:
                line = ''
                break
            line = line[close + 2:].strip()
            incomment = False
            continue
        openat = line.find('/*')
        if openat < 0:
            break
        close = line.find('*/', openat)
        if close < 0:
            line = line[:openat].strip()
            incomment = True
            break
        line = (line[:openat] + ' ' + line[close + 2:]).strip()
    if line:
        lines.append(line)
satp = lines.index('csrw satp, t0')
if lines[satp + 1] != 'sfence.vma':
    raise SystemExit('secondary veneer satp write is not immediately fenced')
jump = lines.index('jr t4')
if any(not (l.endswith(':') or l.startswith('.')) for l in lines[jump + 1:]):
    raise SystemExit('instructions follow the secondary veneer virtual jump')
if body.count('tarwin_rv64_bad_boot') < 7:
    raise SystemExit('secondary veneer is missing boot-block validation')
# Nothing after the fence may touch memory through a boot-block load: the
# identity-mapped tail must carry kernel-virtual state in registers alone.
tail = lines[satp + 2:]
if any(l.startswith(('ld ', 'lw ', 'sd ', 'sw ')) for l in tail):
    raise SystemExit('secondary veneer loads or stores after the satp fence')
PY
# Bulk user copies keep sstatus.SUM bracketed around the whole copy and publish
# fourteen exact fault-boundary addresses. Input-shape failure stays outside
# the SUM bracket; only user-access labels may redirect to a fixup.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
for name in ('copyin', 'copyout'):
    start = text.index('tarwin_rv64_' + name + ':')
    end = text.index('tarwin_rv64_' + ('copyout' if name == 'copyin' else 'populate_user_copy_faults') + ':', start)
    body = text[start:end]
    if body.count('csrs sstatus, t2') != 1:
        raise SystemExit(name + ' does not set SUM exactly once')
    if body.count('csrc sstatus, t2') != 2:
        raise SystemExit(name + ' does not clear SUM on success and fault fixup')
publisher = text[text.index('tarwin_rv64_populate_user_copy_faults:'):]
publisher = publisher[:publisher.index('/* Translation and ordering primitives. */')]
if publisher.count('sd t0,') != 14:
    raise SystemExit('rv64 user-copy fault publisher does not write exactly fourteen words')
PY

# Guest VS-system capture and publication are exact ordered register transfers:
# capture follows the sixteen-word layout and zeroes all reserved words, while
# publication installs timer/translation control first and finishes with
# vsstatus so no partial image is a runnable guest context.
python3 - "$root/Sources/TarwinArchRv64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
def body(symbol):
    start = text.index(symbol + ':') + len(symbol) + 1
    ends = [i for i in [text.find('.globl ', start), text.find('.section ', start)] if i >= 0]
    end = min(ends) if ends else len(text)
    lines = []
    for line in text[start:end].splitlines():
        stripped = line.strip()
        if stripped.startswith('/*') or stripped.startswith('*'):
            continue
        cleaned = ' '.join(line.split('/*')[0].split())
        if cleaned and not cleaned.endswith(':') and not cleaned.startswith('.equ'):
            lines.append(cleaned)
        if cleaned == 'ret':
            break
    return lines
capture = body('tarwin_rv64_guest_system_capture')
csrs = ['vsstatus', 'vsie', 'vstvec', 'vsscratch', 'vsepc', 'vscause', 'vstval', 'vsip', 'vsatp', 'vstimecmp', 'htimedelta']
expected = ['lpad 0']
for index, csr in enumerate(csrs):
    expected += ['csrr t0, ' + csr, 'sd t0, {}(a0)'.format(index * 8)]
expected += ['sd zero, {}(a0)'.format(index * 8) for index in range(11, 16)] + ['ret']
if capture != expected:
    raise SystemExit('guest system capture order mismatch: ' + repr(capture))
publish = body('tarwin_rv64_guest_system_publish')
expected = ['lpad 0']
for index, csr in reversed(list(enumerate(csrs))):
    expected += ['ld t0, {}(a0)'.format(index * 8), 'csrw ' + csr + ', t0']
expected += ['ret']
if publish != expected:
    raise SystemExit('guest system publication order mismatch: ' + repr(publish))
PY

echo "rv64 entry assembly: cross-assembled and link boundary checked"
