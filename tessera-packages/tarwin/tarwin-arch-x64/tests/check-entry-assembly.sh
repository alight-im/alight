#!/bin/sh
# Cross-assemble the x64 entry primitives and check their link boundary.
# Host SwiftPM builds compile this file empty because host OS macros are set,
# so this is the smallest conformance check that exercises the real assembly.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$here/compile-queue.sh"
root=$(CDPATH= cd -- "$here/.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

llvm_tool() {
  if command -v "$1" >/dev/null 2>&1; then
    command -v "$1"
    return
  fi
  if command -v xcrun >/dev/null 2>&1 && xcrun -f "$1" >/dev/null 2>&1; then
    xcrun -f "$1"
    return
  fi
  echo "check-entry-assembly: missing $1" >&2
  exit 1
}
llvm_nm=$(llvm_tool llvm-nm)
llvm_objdump=$(llvm_tool llvm-objdump)

x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/Entry.S" -o "$out/Entry.o"
x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/Cache.S" -o "$out/Cache.o"
x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/DirectStore.S" -o "$out/DirectStore.o"
x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/Memory.S" -o "$out/Memory.o"
x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/Atomic16.S" -o "$out/Atomic16.o"
x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/SecureNestedPaging.S" -o "$out/SecureNestedPaging.o"
x64_swiftq_compile clang --target=x86_64-none-elf -c \
  "$root/Sources/TarwinArchX64Asm/IntelTDX.S" -o "$out/IntelTDX.o"

defined="$out/defined"
"$llvm_nm" --defined-only "$out/Entry.o" >"$defined"
"$llvm_nm" --defined-only "$out/Cache.o" >>"$defined"
"$llvm_nm" --defined-only "$out/DirectStore.o" >>"$defined"
"$llvm_nm" --defined-only "$out/Memory.o" >>"$defined"
"$llvm_nm" --defined-only "$out/Atomic16.o" >>"$defined"
"$llvm_nm" --defined-only "$out/SecureNestedPaging.o" >>"$defined"
"$llvm_nm" --defined-only "$out/IntelTDX.o" >>"$defined"
for symbol in \
  tarwin_x64_kernel_entry \
  tarwin_x64_activate_shadow_stack \
  tarwin_x64_ap_trampoline_start \
  tarwin_x64_ap_trampoline_end \
  tarwin_x64_ap_acpi_entry \
  tarwin_x64_ap_trampoline_address \
  tarwin_x64_five_level_switch_start \
  tarwin_x64_five_level_switch_end \
  tarwin_x64_five_level_switch_address \
  tarwin_x64_five_level_switch_bytes \
  tarwin_x64_five_level_switch_targets \
  tarwin_x64_enter_five_level \
  tarwin_x64_context_init \
  tarwin_x64_context_switch \
  tarwin_x64_context_switch_process \
  tarwin_x64_context_switch_xsave \
  tarwin_x64_context_switch_process_xsave \
  tarwin_x64_fp_save \
  tarwin_x64_fp_restore \
  tarwin_x64_fp_kernel_defaults \
  tarwin_x64_xsave_mask \
  tarwin_x64_xrstor_mask \
  tarwin_x64_syscall_entry \
  tarwin_x64_fred_entrypoint_user \
  tarwin_x64_fred_entrypoint_kernel \
  tarwin_x64_fred_entrypoint_user_address \
  tarwin_x64_iret_frame \
  tarwin_x64_vector_stub_base \
  tarwin_x64_user_load8 \
  tarwin_x64_user_load8_access \
  tarwin_x64_user_load8_fixup \
  tarwin_x64_user_store8 \
  tarwin_x64_user_store8_access \
  tarwin_x64_user_store8_fixup \
  tarwin_x64_copyin \
  tarwin_x64_copyin_head_access \
  tarwin_x64_copyin_chunk_access \
  tarwin_x64_copyin_tail_access \
  tarwin_x64_copyin_fixup \
  tarwin_x64_copyout \
  tarwin_x64_copyout_head_access \
  tarwin_x64_copyout_chunk_access \
  tarwin_x64_copyout_tail_access \
  tarwin_x64_copyout_fixup \
  tarwin_x64_populate_user_copy_faults \
  tarwin_x64_svm_run \
  tarwin_x64_vmx_run \
  tarwin_x64_vmxon \
  tarwin_x64_vmxoff \
  tarwin_x64_invlpg \
  tarwin_x64_invpcid \
  tarwin_x64_invpcid_all \
  tarwin_x64_invept \
  tarwin_x64_invvpid \
  tarwin_x64_invlpgb \
  tarwin_x64_tlbsync \
  tarwin_local_irq_masked \
  tarwin_local_apic_base \
  tarwin_local_svr \
  tarwin_local_lvt \
  tarwin_local_tsc_compare \
  tarwin_x64_lgdt \
  tarwin_x64_lidt \
  tarwin_x64_ltr \
  tarwin_x64_reload_kernel_segments \
  tarwin_x64_cpuid \
  tarwin_x64_rdseed_checked \
  tarwin_x64_rdrand_checked \
  tarwin_x64_read_msr \
  tarwin_x64_write_msr \
  tarwin_x64_read_gs_base \
  tarwin_x64_write_gs_base \
  tarwin_x64_read_cr0 \
  tarwin_x64_read_cr2 \
  tarwin_x64_read_cr3 \
  tarwin_x64_read_cr4 \
  tarwin_x64_write_cr3 \
  tarwin_x64_enter_translation \
  tarwin_x64_enter_translation_start_address \
  tarwin_x64_enter_translation_end_address \
  tarwin_x64_retire_transition_root \
  tarwin_x64_write_cr4 \
  tarwin_x64_xgetbv0 \
  tarwin_x64_xsetbv0 \
  tarwin_x64_rdssp \
  tarwin_x64_wrss \
  tarwin_x64_setssbsy \
  tarwin_x64_clrssbsy \
  tarwin_x64_rstorssp \
  tarwin_x64_saveprevssp \
  tarwin_x64_incssp \
  tarwin_x64_mmio_load8 \
  tarwin_x64_mmio_load16 \
  tarwin_x64_mmio_load32 \
  tarwin_x64_mmio_load64 \
  tarwin_x64_mmio_store8 \
  tarwin_x64_mmio_store16 \
  tarwin_x64_mmio_store32 \
  tarwin_x64_mmio_store64 \
  tarwin_x64_mmio_order \
  tarwin_x64_atomic_store16 \
  tarwin_x64_movdir64b \
  tarwin_x64_directstore_sfence \
  tarwin_x64_directstore_mfence \
  tarwin_x64_monitor_wait \
  tarwin_x64_monitor_wait_taken \
  tarwin_x64_monitor_wait_resume \
  tarwin_x64_halt_wait \
  tarwin_x64_halt_wait_halt \
  tarwin_x64_halt_wait_resume \
  tarwin_x64_port_wait \
  tarwin_x64_port_in8 \
  tarwin_x64_port_in16 \
  tarwin_x64_port_in32 \
  tarwin_x64_port_out8 \
  tarwin_x64_port_out16 \
  tarwin_x64_port_out32 \
  tarwin_x64_rmpupdate \
  tarwin_x64_rmpread \
  tarwin_x64_psmash \
  tarwin_x64_pvalidate \
  tarwin_x64_rmpadjust \
  tarwin_x64_tdx_seamcall \
  tarwin_x64_wake_word_load \
  tarwin_x64_wake_word_signal; do
  grep -q " $symbol\$" "$defined"
done

undefined="$out/undefined"
"$llvm_nm" -u "$out/Entry.o" | awk '{print $2}' | sort >"$undefined"
cat >"$out/expected-undefined" <<'EOT'
tarwin_kernel_bootstrap
tarwin_kernel_thread_exit
tarwin_x64_exception_dispatch
tarwin_x64_thread_work
EOT
cmp "$out/expected-undefined" "$undefined"

# The assembly target must satisfy every privileged symbol the Swift port
# imports. A host build compiles the extern declarations out, so this cross
# object check is the link-boundary conformance evidence for freestanding x64.
python3 - "$root/Sources/TarwinArchX64" "$defined" <<'PY'
import pathlib, re, sys
externs = set()
for path in pathlib.Path(sys.argv[1]).glob('*.swift'):
    externs.update(re.findall(r'@_extern\(c,\s*"([^"]+)"\)', path.read_text()))
defined = {line.split()[-1] for line in open(sys.argv[2]) if line.split()}
missing = sorted(externs - defined)
if missing:
    print('missing x64 assembly exports: ' + ', '.join(missing), file=sys.stderr)
    raise SystemExit(1)
PY

# Every fixed-stride trampoline is exactly sixteen bytes: base+0x10 lands on
# the second trampoline, and the first private stub is after all 256 entries.
"$llvm_objdump" -d "$out/Entry.o" >"$out/disassembly"
python3 - "$defined" <<'PY'
import sys
symbols = {}
for line in open(sys.argv[1]):
    parts = line.split()
    if len(parts) >= 3:
        symbols[parts[2]] = int(parts[0], 16)
if symbols['tarwin_x64_vector_stub_base'] + 4096 != symbols['tarwin_x64_isr0']:
    raise SystemExit('vector stubs are not at their architectural stride')
PY

# FRED's architectural user entry is exactly 256 bytes before its kernel
# entry, and both ERET forms are encoded at return boundaries even where an
# assembler does not yet know their mnemonics.
python3 - "$defined" "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
symbols = {}
for line in open(sys.argv[1]):
    parts = line.split()
    if len(parts) >= 3:
        symbols[parts[2]] = int(parts[0], 16)
user = symbols.get('tarwin_x64_fred_entrypoint_user')
kernel = symbols.get('tarwin_x64_fred_entrypoint_kernel')
if user is None or kernel is None or kernel - user != 256:
    raise SystemExit('FRED kernel entry is not exactly user entry + 256')
text = open(sys.argv[2]).read()
for encoding in ('0xf2, 0x0f, 0x01, 0xca', '0xf3, 0x0f, 0x01, 0xca'):
    if encoding not in text:
        raise SystemExit('missing FRED return encoding ' + encoding)
for required in (
    'pushq 40(%rsp)', 'pushq 88(%rsp)', 'movabsq $0x2207000100020000, %rax',
    'cmp $0x200, %rax', 'bt $32, %rax'):
    if required not in text:
        raise SystemExit('missing FRED entry/return primitive ' + required)
PY

# IBT landing pads cover every trampoline target and exported indirect entry.
test "$(grep -c endbr64 "$out/disassembly")" -ge 258
# User-to-kernel entries serialize before interpretation, GS is swapped on
# entry and return, and the exception nesting count is atomic.
grep -q lfence "$out/disassembly"
# Kernel entry and common exception entry both establish the kernel DF ABI.
test "$(grep -c '^[[:space:]]*[0-9a-f]*:.*cld' "$out/disassembly")" -ge 2
test "$(grep -c swapgs "$out/disassembly")" -ge 3
grep -Eq 'lock[[:space:]]+xaddq' "$out/disassembly"
# Context switch eagerly saves/restores ordinary vector state and performs
# the architected supervisor-shadow-stack token handoff with RSTORSSP and
# SAVEPREVSSP adjacent. It resumes through RET; NOTRACK would be an IBT bypass
# and is forbidden in all Tarwin kernel text.
if grep -q notrack "$out/disassembly"; then
  echo 'NOTRACK indirect branch found in kernel text' >&2
  exit 1
fi
test "$(grep -c xsave64 "$out/disassembly")" -ge 4
test "$(grep -c xrstor64 "$out/disassembly")" -ge 4
# Machine-context initialization gives standard-form XRSTOR the architectural
# reset MXCSR value even though its zero XSTATE_BV initializes the SSE
# registers themselves.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('tarwin_x64_context_init:')
end = text.index('/* Process-boundary form of the machine-context switch.', start)
body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
if 'movl $TARWIN_X64_MXCSR_RESET, TARWIN_X64_CONTEXT_XSAVE_MXCSR(%rdi)' not in body:
    raise SystemExit('context initialization does not seed reset MXCSR for XRSTOR')
PY
# Both machine-context switch forms preserve PKRU while CR4.PKE is active:
# the outgoing register is read before the XSAVE handoff and the incoming
# register is published after XRSTOR, before control reaches the new thread.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
for name, tail in (
    ('tarwin_x64_context_switch:', '/* Process-boundary form of the complete eager-vector switch.'),
    ('tarwin_x64_context_switch_xsave:', '/* Standalone ordinary floating-point/vector copies'),
):
    start = text.index(name)
    end = text.index(tail, start)
    body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
    body = [line for line in body if line]
    for required in (
        'rdpkru', 'mov %rax, TARWIN_X64_CONTEXT_PKRU(%rdi)',
        'mov TARWIN_X64_CONTEXT_PKRU(%rsi), %rax', 'wrpkru'):
        if required not in body:
            raise SystemExit(name + ' is missing PKRU preservation step ' + required)
    if body.count('rdpkru') != 1 or body.count('wrpkru') != 1:
        raise SystemExit(name + ' does not transfer PKRU exactly once')
    if not (body.index('rdpkru') < body.index('xsave64 TARWIN_X64_CONTEXT_XSAVE(%rdi)' if name == 'tarwin_x64_context_switch:' else 'xsave64 (%r9)')
            < body.index('xrstor64 TARWIN_X64_CONTEXT_XSAVE(%rsi)' if name == 'tarwin_x64_context_switch:' else 'xrstor64 (%r10)')
            < body.index('wrpkru')):
        raise SystemExit(name + ' orders PKRU around the machine transition incorrectly')
    if body.count('test $0x400000, %eax') < 2:
        raise SystemExit(name + ' does not gate both PKRU instructions on CR4.PKE')
PY
# Kernel entry derives CR4.PKE exactly from CPUID.(7,0):ECX[3]. The bit is
# activated only when enumerated; no user-image exposure decision is hidden
# in this per-CPU control transition.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('tarwin_x64_kernel_entry:')
end = text.index('lea tarwin_x64_boot_stack_top(%rip), %rsp', start)
body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
body = [line for line in body if line]
sequence = ('mov %ecx, %eax', 'and $0x8, %eax', 'shl $19, %eax', 'or %eax, %esi')
for instruction in sequence:
    if instruction not in body:
        raise SystemExit('kernel entry is missing CR4.PKE derivation step ' + instruction)
if not any(body[index:index + len(sequence)] == list(sequence) for index in range(len(body) - len(sequence) + 1)):
    raise SystemExit('kernel entry does not derive CR4.PKE as one exact instruction sequence')
PY
# The mask-exact lazy-state primitives pass the complete 64-bit mask through
# EDX:EAX rather than truncating optional components above bit 31.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
for name, instruction in (('tarwin_x64_xsave_mask', 'xsave64'), ('tarwin_x64_xrstor_mask', 'xrstor64')):
    start = text.index(name + ':')
    end = text.index('9:  ud2', start)
    body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
    body = [line for line in body if line]
    for required in ('mov %rsi, %rax', 'mov %rsi, %rdx', 'shr $32, %rdx', instruction + ' (%rdi)'):
        if required not in body:
            raise SystemExit(name + ' is missing ' + required)
PY
# The standalone kernel-FP bracket uses exactly the ordinary eager mask in
# both save and restore paths; optional lazy components are outside it.
test "$(grep -Fc 'mov $7, %eax' "$root/Sources/TarwinArchX64Asm/Entry.S")" -ge 4
# The process-boundary switch writes IA32_PRED_CMD.IBPB exactly once, fills
# the return stack and then tail-enters the unchanged ordinary primitive.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('tarwin_x64_context_switch_process:')
end = text.index('/* Save the outgoing kernel thread', start)
body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
body = [line for line in body if line]
for required in ('mov $0x49, %ecx', 'mov $1, %eax', 'xor %edx, %edx', 'wrmsr', 'jmp tarwin_x64_context_switch'):
    if required not in body:
        raise SystemExit('process prediction barrier is missing ' + required)
if body[body.index('wrmsr') + 1:body.index('jmp tarwin_x64_context_switch') + 1] != [
        'call tarwin_x64_fill_return_stack', 'jmp tarwin_x64_context_switch']:
    raise SystemExit('IBPB is not followed by return-stack filling and the ordinary switch tail')
PY
# The complete eager-vector switch performs one mask-exact save/restore pair
# inside the integer/CET transition, and its process-boundary form carries the
# two storage arguments across the MSR write before tail-entering it.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
start = text.index('tarwin_x64_context_switch_process_xsave:')
end = text.index('/* Complete eager-vector machine-context switch.', start)
body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
body = [line for line in body if line]
for required in ('mov %rdx, %r9', 'mov %rcx, %r10', 'wrmsr', 'mov %r9, %rdx', 'mov %r10, %rcx', 'jmp tarwin_x64_context_switch_xsave'):
    if required not in body:
        raise SystemExit('extended process switch is missing ' + required)
if not (body.index('wrmsr') < body.index('call tarwin_x64_fill_return_stack') < body.index('mov %r9, %rdx') < body.index('jmp tarwin_x64_context_switch_xsave')):
    raise SystemExit('extended process switch does not restore storage operands after IBPB')
start = text.index('tarwin_x64_context_switch_xsave:')
end = text.index('/* Standalone ordinary floating-point/vector copies', start)
body = [line.split('/*')[0].strip() for line in text[start:end].splitlines()]
body = [line for line in body if line]
for required in ('cmp $TARWIN_X64_XSAVE_EAGER_AVX512_MASK, %r8', 'cmp $TARWIN_X64_XSAVE_EAGER_APX_MASK, %r8', 'cmp $TARWIN_X64_XSAVE_EAGER_AVX512_APX_MASK, %r8', 'xsave64 (%r9)', 'xrstor64 (%r10)', 'rdpkru', 'wrpkru', 'rstorssp (%rcx)', 'saveprevssp', 'ret'):
    if required not in body:
        raise SystemExit('extended context switch is missing ' + required)
if not (body.index('xsave64 (%r9)') < body.index('mov TARWIN_X64_CONTEXT_RSP(%rsi), %rsp') < body.index('xrstor64 (%r10)') < body.index('rstorssp (%rcx)')):
    raise SystemExit('extended context switch orders XSAVE around the machine transition incorrectly')
PY
grep -q invept "$out/disassembly"
grep -q invvpid "$out/disassembly"
grep -q invlpgb "$out/disassembly"
grep -q tlbsync "$out/disassembly"
python3 - "$out/disassembly" <<'PY'
import sys
lines=[x.strip() for x in open(sys.argv[1]) if x.strip()]
rstor=[]
for i,line in enumerate(lines):
    if 'rstorssp' in line:
        rstor.append(i)
        if i + 1 < len(lines) and 'saveprevssp' in lines[i+1]:
            break
else:
    if not rstor:
        raise SystemExit('missing RSTORSSP')
    raise SystemExit('context-switch RSTORSSP and SAVEPREVSSP are not adjacent')
PY
# The AP template is copied byte-for-byte, so it must contain no relocations.
if "$llvm_objdump" -r "$out/Entry.o" | grep -q 'RELOCATION RECORDS FOR \[\.text\.tarwin_x64_ap_trampoline\]'; then
  echo 'AP trampoline template contains relocations' >&2
  exit 1
fi
# Its copyable image is exactly one 4 KiB page, with real entry at offset 0
# and ACPI mailbox entry at the serializer-published fixed offset.
python3 - "$defined" <<'PY'
import re, sys
symbols={}
for line in open(sys.argv[1]):
    parts=line.split()
    if len(parts) >= 3 and parts[2].startswith('tarwin_x64_ap_'):
        symbols[parts[2]]=int(parts[0],16)
start=symbols.get('tarwin_x64_ap_trampoline_start')
end=symbols.get('tarwin_x64_ap_trampoline_end')
acpi=symbols.get('tarwin_x64_ap_acpi_entry')
if start is None or end is None or acpi is None:
    raise SystemExit('missing AP trampoline bounds or ACPI entry')
if end-start != 4096:
    raise SystemExit('AP trampoline template is not exactly 4096 bytes')
if acpi-start != 0x300:
    raise SystemExit('AP trampoline ACPI entry is not at offset 0x300')
PY
# The five-level paging switch page is copied too: no relocations, fields at
# the offsets X64FiveLevelSwitch publishes them at, one page at most, a
# landing pad at each of its three entries, and no store to its own page
# (the roots map it read-execute).
if "$llvm_objdump" -r "$out/Entry.o" | grep -q 'RELOCATION RECORDS FOR \[\.text\.tarwin_x64_five_level_switch\]'; then
  echo 'five-level switch template contains relocations' >&2
  exit 1
fi
"$llvm_objdump" -d --no-show-raw-insn --section=.text.tarwin_x64_five_level_switch \
  "$out/Entry.o" >"$out/five"
python3 - "$defined" "$out/five" "$root/Sources/TarwinArchX64/PagingModeSwitch.swift" <<'PY'
import re, sys
symbols={}
for line in open(sys.argv[1]):
    parts=line.split()
    if len(parts) >= 3 and parts[2].startswith('tarwin_x64_five_level_switch_'):
        symbols[parts[2][len('tarwin_x64_five_level_switch_'):]]=int(parts[0],16)
start=symbols['start']
if symbols['end']-start > 4096:
    raise SystemExit('five-level switch template is larger than a page')
swift=open(sys.argv[3]).read()
for field, name in (('magic','magic'),('root','root'),('continuation','continuation'),
        ('stack_top','stackTop'),('argument','argument'),('far32','far32'),('far64','far64'),
        ('gdtr','descriptorRegister'),('gdt','descriptors'),('long','code')):
    published=re.search(r'static let %sOffset = (0x[0-9a-f]+)' % name, swift)
    if published is None or symbols[field]-start != int(published.group(1),16):
        raise SystemExit('five-level switch field %s is not where the publication writes it' % field)
lines=[x.strip() for x in open(sys.argv[2])]
for entry, pad in (('entry','endbr64'),('32','endbr32'),('64','endbr64')):
    at=lines.index('%016x <tarwin_x64_five_level_switch_%s>:' % (symbols[entry], entry))
    if pad not in lines[at+1]:
        raise SystemExit('five-level switch entry %s has no landing pad' % entry)
code=False
for line in lines:
    if line.endswith('<tarwin_x64_five_level_switch_long>:'):
        code=True
    match=re.match(r'[0-9a-f]+:\s+(\S+)\s+(.*)', line)
    if not code or match is None:
        continue
    mnemonic, operands = match.group(1), re.sub(r'\s*#.*', '', match.group(2))
    if mnemonic.startswith('push'):
        operands=''
    elif mnemonic in ('lgdtq', 'ljmpl', 'cmpl') or mnemonic.startswith('j'):
        continue
    if '(' in operands.split(',')[-1]:
        raise SystemExit('five-level switch stores to memory: ' + line)
PY
# Long-mode exception frames always carry the interrupted SS/RSP.  The entry
# must load those architectural words, not synthesize a legacy protected-mode
# three-word kernel frame from the temporary capture block.
grep -q 'mov 80(%r12), %rax' "$root/Sources/TarwinArchX64Asm/Entry.S"
grep -q 'mov 88(%r12), %rax' "$root/Sources/TarwinArchX64Asm/Entry.S"
! grep -q 'lea 80(%r12)' "$root/Sources/TarwinArchX64Asm/Entry.S"
# User copy primitives have exact STAC/CLAC brackets and IRET is the only
# architectural exit used by the frame path.
test "$(grep -c '^[^:]*:.*stac' "$out/disassembly")" -ge 2
test "$(grep -c '^[^:]*:.*clac' "$out/disassembly")" -ge 4
grep -q iretq "$out/disassembly"
grep -q lgdt "$out/disassembly"
grep -q lidt "$out/disassembly"
grep -Eq "ltr" "$out/disassembly"
# Bulk user copies keep one STAC/CLAC bracket around the whole copy, publish
# twelve exact fault-boundary addresses, and leave input-shape failure outside
# the AC bracket.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'PY'
import sys
text = open(sys.argv[1]).read()
for name in ('copyin', 'copyout'):
    start = text.index('tarwin_x64_' + name + ':')
    end = text.index('tarwin_x64_' + ('copyout' if name == 'copyin' else 'populate_user_copy_faults') + ':', start)
    body = text[start:end]
    if body.count('stac') != 1:
        raise SystemExit(name + ' does not have exactly one STAC bracket')
    if body.count('clac') != 2:
        raise SystemExit(name + ' does not clear AC on success and fault fixup')
publisher = text[text.index('tarwin_x64_populate_user_copy_faults:'):]
publisher = publisher[:publisher.index('/* Fixed-stride indirect-branch thunks')]
if publisher.count('mov %rax,') != 12:
    raise SystemExit('x64 user-copy fault publisher does not write exactly twelve words')
PY

# The idle wait (Tarwin sections 12.7 and 26.1): the monitor is armed before
# the wake word is compared, so a store between the two ends the wait; where
# interrupts are taken, STI is the instruction directly before MWAIT, so none
# is recognized between the comparison and the wait, and CLI directly after.
# The labels inside a routine are lines of their own in the disassembly; the
# checks below read instructions only.
routine() {
  "$llvm_objdump" -d --no-show-raw-insn "$out/Entry.o" |
    sed -n "/<$1>:/,/<$2>:/p" | grep -v '>:$' | awk 'NF {print $2}'
}
routine tarwin_x64_monitor_wait tarwin_x64_halt_wait >"$out/wait"
test "$(grep -c '^monitor' "$out/wait")" -eq 1
test "$(grep -c '^mwait' "$out/wait")" -eq 2
test "$(grep -n '^monitor' "$out/wait" | cut -d: -f1)" -lt "$(grep -n '^cmp' "$out/wait" | head -n 1 | cut -d: -f1)"
grep -A2 '^sti' "$out/wait" | tr '\n' ' ' | grep -q '^sti mwait cli '
test "$(grep -c '^sti' "$out/wait")" -eq 1

# The halt wait (decision AX-056): STI is the instruction directly before
# HLT, so an interrupt that is pending is recognized on the HLT and not
# before it, and CLI directly after. The port wait never enables interrupts.
routine tarwin_x64_halt_wait tarwin_x64_port_wait >"$out/halt"
grep -A2 '^sti' "$out/halt" | tr '\n' ' ' | grep -q '^sti hlt cli '
test "$(grep -c '^sti' "$out/halt")" -eq 1
test "$(grep -c '^hlt' "$out/halt")" -eq 1
routine tarwin_x64_port_wait tarwin_x64_port_in8 >"$out/port"
! grep -q '^sti' "$out/port"
grep -q '^in' "$out/port"

# The labels the exception entry compares a saved RIP with are the wait
# instructions themselves and the instructions directly after them.
"$llvm_objdump" -d --no-show-raw-insn "$out/Entry.o" >"$out/all"
grep -A1 '<tarwin_x64_halt_wait_halt>:$' "$out/all" | tail -n 1 | awk '{print $2}' | grep -qx hlt
grep -A1 '<tarwin_x64_monitor_wait_taken>:$' "$out/all" | tail -n 1 | awk '{print $2}' | grep -qx mwait
grep -A1 '<tarwin_x64_halt_wait_resume>:$' "$out/all" | tail -n 1 | awk '{print $2}' | grep -qx cli
grep -A1 '<tarwin_x64_monitor_wait_resume>:$' "$out/all" | tail -n 1 | awk '{print $2}' | grep -qx cli
# A kernel frame whose RIP was moved returns under a shadow stack: the exit
# reads the shadow stack pointer and rewrites the return address it holds.
routine tarwin_x64_exception_common tarwin_x64_entry_speculation >"$out/common"
grep -q '^rdsspq' "$out/common"
grep -q '^wrssq' "$out/common"

# User control-flow state is per-thread trap-frame state: both MSRs are read
# after the interrupted integer state is complete but before the ordinary
# XSAVE image, both are written back before XRSTOR and the architectural user
# transition, and first user entry arms Tarwin's mandatory user CET controls
# before publishing the first user shadow-stack pointer.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" "$root/Sources/TarwinArchX64/TrapFrame.swift" <<'PY'
import sys
text = open(sys.argv[1]).read()
swift = open(sys.argv[2]).read()
for offset in ('userCET = 224', 'userSSP = 232', 'xfdError = 240'):
    if offset not in swift:
        raise SystemExit('trap-frame layout is missing ' + offset)
for equ in ('.equ TARWIN_X64_FRAME_USER_CET, 224', '.equ TARWIN_X64_FRAME_USER_SSP, 232', '.equ TARWIN_X64_FRAME_XFD_ERROR, 240'):
    if equ not in text:
        raise SystemExit('entry assembly is missing ' + equ)
start = text.index('tarwin_x64_exception_common:')
end = text.index('tarwin_x64_entry_speculation:', start)
common = text[start:end]
capture_u = common.index('mov $TARWIN_X64_MSR_U_CET, %ecx\n    rdmsr')
capture_ssp = common.index('mov $TARWIN_X64_MSR_PL3_SSP, %ecx\n    rdmsr')
capture_xfd = common.index('mov $TARWIN_X64_MSR_XFD_ERR, %ecx\n    rdmsr')
xsave = common.index('xsave64 TARWIN_X64_FRAME_XSAVE(%rsp)')
if not capture_u < capture_ssp < capture_xfd < xsave:
    raise SystemExit('user machine-state capture is not complete before trap-frame XSAVE')
xfd_window = common[capture_xfd:xsave]
for required in (
    'movq $0, TARWIN_X64_FRAME_XFD_ERROR(%rsp)', 'cmpq $7, TARWIN_X64_FRAME_VECTOR(%rsp)',
    'mov $0xd, %eax', 'mov $1, %ecx', 'cpuid', 'test $0x10, %eax',
    'mov %rax, TARWIN_X64_FRAME_XFD_ERROR(%rsp)', 'wrmsr'):
    if required not in common[:xsave]:
        raise SystemExit('XFD trap capture is missing ' + required)
if xfd_window.count('wrmsr') != 1 or 'xor %edx, %edx' not in xfd_window:
    raise SystemExit('entry does not clear IA32_XFD_ERR exactly once after preserving it')
restore_u = common.index('mov TARWIN_X64_FRAME_USER_CET(%rsp), %rax')
restore_ssp = common.index('mov TARWIN_X64_FRAME_USER_SSP(%rsp), %rax')
xrstor = common.index('xrstor64 TARWIN_X64_FRAME_XSAVE(%rsp)')
if not restore_u < restore_ssp < xrstor:
    raise SystemExit('user CET restore is not complete before trap-frame XRSTOR')
if common[restore_u:xrstor].count('wrmsr') != 2:
    raise SystemExit('user return does not write exactly both control-flow MSRs')
first = text.index('tarwin_x64_iret_frame:')
first_end = text.index('/* Descriptor-table and task-register primitives.', first)
initial = text[first:first_end]
arm = initial.index('mov $TARWIN_X64_USER_CET_TARWIN, %eax')
publish = initial.index('mov $TARWIN_X64_MSR_PL3_SSP, %ecx')
if not arm < publish:
    raise SystemExit('first user entry does not arm IA32_U_CET before IA32_PL3_SSP')
PY

# PAT publication is architectural evidence, not a cache-policy preference:
# both the boot CPU's kernel entry and the common application-processor tail
# write the complete IA32_PAT image only after CPUID evidence and require
# exact EDX:EAX readback before composition may use leaf-encoded WC memory.
python3 - "$root/Sources/TarwinArchX64Asm/Entry.S" <<'CHECKPAT'
import sys
text = open(sys.argv[1]).read()
for required in (
    '.equ TARWIN_X64_PAT_IMAGE_LO, 0x00070406',
    '.equ TARWIN_X64_PAT_IMAGE_HI, 0x00010406'):
    if required not in text:
        raise SystemExit('missing PAT image constant ' + required)
for required in (
    'bt $16, %edx', 'mov $0x277, %ecx', 'wrmsr', 'rdmsr',
    'cmp $TARWIN_X64_PAT_IMAGE_LO, %eax', 'cmp $TARWIN_X64_PAT_IMAGE_HI, %edx'):
    count = text.count(required)
    if count < 2:
        raise SystemExit('PAT publication is not replicated on boot and AP paths: ' + required)
CHECKPAT

# SEV-SNP reverse-map operations use their exact architectural byte encodings
# even when the host assembler lacks the mnemonic extensions, and every entry
# is an IBT landing pad. The cross object is machine evidence rather than a
# source-text pin.
"$llvm_objdump" -d "$out/SecureNestedPaging.o" >"$out/snp-disassembly"
python3 - "$out/snp-disassembly" <<'CHECKSNP'
import re, sys
text = open(sys.argv[1]).read()
for name, encoding in (
    ('RMPUPDATE', 'f2 0f 01 fe'),
    ('RMPREAD', 'f2 0f 01 fd'),
    ('PSMASH', 'f3 0f 01 ff'),
    ('PVALIDATE', 'f2 0f 01 ff'),
    ('RMPADJUST', 'f3 0f 01 fe'),
):
    if encoding not in text:
        raise SystemExit(name + ' encoding missing from SecureNestedPaging.o')
if text.count('endbr64') != 5:
    raise SystemExit('SecureNestedPaging.o does not carry exactly one landing pad per entry')
if ('setc' not in text and 'setb' not in text) or not re.search(r'\bshlq?\s+\$0x20', text) or not re.search(r'\borq?\s+%rdx\s*,\s*%rax', text):
    raise SystemExit('PVALIDATE entry does not preserve carry evidence independently')
CHECKSNP

# The TDX host entry uses the exact SEAMCALL byte encoding, preserves CF's
# VMfailInvalid branch, and writes back exactly the six common output cells
# only after instruction entry. This is machine evidence for the same extern
# boundary the Swift control-plane primitive imports.
"$llvm_objdump" -d "$out/IntelTDX.o" >"$out/tdx-disassembly"
python3 - "$out/tdx-disassembly" <<'CHECKTDX'
import re, sys
text = open(sys.argv[1]).read()
if '66 0f 01 cf' not in text:
    raise SystemExit('SEAMCALL encoding missing from IntelTDX.o')
if text.count('endbr64') != 1:
    raise SystemExit('IntelTDX.o does not carry exactly one landing pad per entry')
if not re.search(r'\bj(c|b)\b', text):
    raise SystemExit('SEAMCALL entry does not branch on VMfailInvalid carry evidence')
write_positions = []
for register, offset in (
    ('rcx', '0x0'), ('rdx', '0x8'), ('r8', '0x10'),
    ('r9', '0x18'), ('r10', '0x20'), ('r11', '0x28')):
    location = r'\(%rsi\)' if offset == '0x0' else offset + r'\(%rsi\)'
    match = re.search(r'movq\s+%' + register + r',\s*' + location, text)
    if not match:
        raise SystemExit('SEAMCALL entry does not write back ' + register)
    write_positions.append(match.start())
seamcall = text.index('66 0f 01 cf')
restore = re.search(r'popq?\s+%rsi', text[seamcall:])
if not restore:
    raise SystemExit('SEAMCALL entry does not restore the caller register')
restore = seamcall + restore.start()
if not all(seamcall < position < restore for position in write_positions):
    raise SystemExit('SEAMCALL output cells are not written before the register restore')
CHECKTDX
echo "x64 entry assembly: cross-assembled and link boundary checked"
