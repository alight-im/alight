#!/bin/sh
# Cross-assemble the aarch64 entry primitives and check their link boundary.
# Host SwiftPM builds compile this file empty because __aarch64__ is false, so
# this is the smallest conformance check that exercises the real assembly.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$root/tests/compile-queue.sh"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

if ! command -v llvm-nm >/dev/null 2>&1 || ! command -v llvm-objdump >/dev/null 2>&1; then
  llvm_bin=$(dirname "$(xcrun -f llvm-nm)")
  PATH="$llvm_bin:$PATH"
fi

aarch64_swiftq_compile clang --target=aarch64-none-elf -c \
  "$root/Sources/TarwinArchAarch64Asm/Entry.S" -o "$out/Entry.o"

defined="$out/defined"
aarch64_swiftq_compile llvm-nm --defined-only "$out/Entry.o" >"$defined"
for symbol in \
  tarwin_aarch64_kernel_entry \
  tarwin_aarch64_secondary_entry \
  tarwin_aarch64_context_init \
  tarwin_aarch64_context_switch \
  tarwin_aarch64_context_switch_process \
  tarwin_aarch64_context_switch_gcs \
  tarwin_aarch64_context_switch_process_gcs \
  tarwin_aarch64_fp_save \
  tarwin_aarch64_fp_restore \
  tarwin_aarch64_fp_kernel_defaults \
  tarwin_aarch64_sve_vector_length \
  tarwin_aarch64_sve_save \
  tarwin_aarch64_sve_restore \
  tarwin_aarch64_sme_svcr_read \
  tarwin_aarch64_sme_svcr_write \
  tarwin_aarch64_streaming_sve_vector_length \
  tarwin_aarch64_streaming_sve_save \
  tarwin_aarch64_streaming_sve_restore \
  tarwin_aarch64_sme_za_save \
  tarwin_aarch64_sme_za_restore \
  tarwin_aarch64_install_cfi \
  tarwin_aarch64_install_exception_vectors \
  tarwin_aarch64_eret_frame \
  tarwin_aarch64_vectors \
  tarwin_aarch64_ldtr8 \
  tarwin_aarch64_sttr8 \
  tarwin_aarch64_tlbi \
  tarwin_aarch64_tlbi_stage2 \
  tarwin_aarch64_icc_read_iar1 tarwin_aarch64_icc_read_pmr tarwin_aarch64_icc_read_ctlr_el1 \
  tarwin_aarch64_icc_write_sgi1r \
  tarwin_aarch64_gic_cpu_init \
  tarwin_aarch64_read_gcscr \
  tarwin_aarch64_write_gcscr \
  tarwin_aarch64_read_gcscre0 \
  tarwin_aarch64_write_gcscre0 \
  tarwin_aarch64_read_gcspr \
  tarwin_aarch64_write_gcspr \
  tarwin_aarch64_gcsb_dsync \
  tarwin_aarch64_gcs_enter \
  tarwin_aarch64_read_cntpct \
  tarwin_aarch64_read_cnthctl \
  tarwin_aarch64_write_cnthctl \
  tarwin_aarch64_read_cntvoff \
  tarwin_aarch64_write_cntvoff \
  tarwin_aarch64_read_cntv_ctl \
  tarwin_aarch64_write_cntv_ctl \
  tarwin_aarch64_read_cntv_cval \
  tarwin_aarch64_write_cntv_cval \
  tarwin_aarch64_read_cntv_tval \
  tarwin_aarch64_write_cntv_tval \
  tarwin_aarch64_read_cntp_ctl \
  tarwin_aarch64_write_cntp_ctl \
  tarwin_aarch64_read_cntp_cval \
  tarwin_aarch64_write_cntp_cval \
  tarwin_aarch64_read_cntp_tval \
  tarwin_aarch64_write_cntp_tval \
  tarwin_aarch64_read_cnthp_ctl \
  tarwin_aarch64_write_cnthp_ctl \
  tarwin_aarch64_read_cnthp_cval \
  tarwin_aarch64_write_cnthp_cval \
  tarwin_aarch64_write_cnthp_tval \
  tarwin_aarch64_rndr_checked \
  tarwin_aarch64_rndrrs_checked \
  tarwin_aarch64_smccc_call \
  tarwin_aarch64_read_vtcr \
  tarwin_aarch64_write_vtcr \
  tarwin_aarch64_read_vttbr \
  tarwin_aarch64_write_vttbr \
  tarwin_aarch64_read_s2pir \
  tarwin_aarch64_write_s2pir \
  tarwin_aarch64_read_s2por \
  tarwin_aarch64_write_s2por \
  tarwin_aarch64_read_hdbssbr \
  tarwin_aarch64_write_hdbssbr \
  tarwin_aarch64_read_hdbssprod \
  tarwin_aarch64_write_hdbssprod \
  tarwin_aarch64_read_amcgcr \
  tarwin_aarch64_read_amevcntr00 \
  tarwin_aarch64_read_amevcntr01 \
  tarwin_aarch64_read_amevcntr02 \
  tarwin_aarch64_read_amevcntr03 \
  tarwin_aarch64_guest_run \
  tarwin_aarch64_guest_vectors \
  tarwin_aarch64_guest_system_capture \
  tarwin_aarch64_guest_system_publish \
  tarwin_aarch64_cache_clean_poc \
  tarwin_aarch64_read_ctr \
  tarwin_aarch64_cache_clean_poc_range \
  tarwin_aarch64_cache_flush_poc_range \
  tarwin_aarch64_cache_invalidate_poc_range \
  tarwin_aarch64_instruction_cache_sync \
  tarwin_aarch64_read_id_aa64dfr0 \
  tarwin_aarch64_read_mdscr \
  tarwin_aarch64_write_mdscr \
  tarwin_aarch64_debug_unlock \
  tarwin_aarch64_read_dbgbvr tarwin_aarch64_write_dbgbvr \
  tarwin_aarch64_read_dbgbcr tarwin_aarch64_write_dbgbcr \
  tarwin_aarch64_read_dbgwvr tarwin_aarch64_write_dbgwvr \
  tarwin_aarch64_read_dbgwcr tarwin_aarch64_write_dbgwcr \
  tarwin_aarch64_read_cpacr \
  tarwin_aarch64_write_cpacr \
  tarwin_aarch64_read_por \
  tarwin_aarch64_write_por \
  tarwin_aarch64_read_zcr \
  tarwin_aarch64_write_zcr \
  tarwin_aarch64_read_smcr \
  tarwin_aarch64_write_smcr \
  tarwin_aarch64_mmio_load8 \
  tarwin_aarch64_mmio_load16 \
  tarwin_aarch64_mmio_load32 \
  tarwin_aarch64_mmio_load64 \
  tarwin_aarch64_mmio_store8 \
  tarwin_aarch64_mmio_store16 \
  tarwin_aarch64_mmio_store32 \
  tarwin_aarch64_mmio_store64 \
  tarwin_aarch64_mmio_order \
  tarwin_aarch64_mmio_sync \
  tarwin_w1_switch_user_root \
  tarwin_w1_switch_user_root_tagged \
  tarwin_w1_switch_guarded_root \
  tarwin_w1_switch_guarded_root_tagged; do
  grep -q " $symbol\$" "$defined"
done

# Lower-level timer primitives are exact system-register accesses, not
# pseudo-operations that drop the architectural TVAL frame or confuse the
# virtual and physical timers. Each register has exactly one read and one
# write entry point in this object.
for register in cntv_ctl_el0 cntv_cval_el0 cntv_tval_el0 cntp_ctl_el0 cntp_cval_el0 cntp_tval_el0 cntkctl_el1; do
  test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi "mrs[[:space:]]+x0,[[:space:]]*$register")" -eq 1
  test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi "msr[[:space:]]+$register,[[:space:]]*x0")" -eq 1
done

undefined="$out/undefined"
aarch64_swiftq_compile llvm-nm -u "$out/Entry.o" | awk '{print $2}' | sort >"$undefined"
cat >"$out/expected-undefined" <<'EOF'
tarwin_aarch64_exception_dispatch
tarwin_aarch64_thread_work
tarwin_kernel_bootstrap
tarwin_kernel_secondary_bootstrap
tarwin_kernel_thread_exit
EOF
cmp "$out/expected-undefined" "$undefined"

# The public assembly header is the link contract for composition code. Every
# exported primitive must be named there, and every primitive named there must
# exist in the object apart from the composition-supplied entry points.
grep '^.globl' "$root/Sources/TarwinArchAarch64Asm/Entry.S" | awk '{print $2}' | sort \
  >"$out/object-symbols"
grep -oE 'tarwin_[A-Za-z0-9_]+' \
  "$root/Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Asm.h" \
  | grep -vE '^tarwin_(kernel_bootstrap|aarch64_exception_dispatch|aarch64_thread_work)$' | sort -u \
  >"$out/header-symbols"
cmp "$out/object-symbols" "$out/header-symbols"

# Kernel entry validates the observable §6.6 state before trusting x0: all
# DAIF bits masked, EL2, MMU off, little-endian system control and a nonzero
# 4 KiB-aligned TBIB. Mandatory PAN is then established before any kernel data
# access; bootstrap still proves the feature register.
entry=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_kernel_entry>:/,/^$/p')
printf '%s\n' "$entry" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*daif'
printf '%s\n' "$entry" | grep -Eq 'cmp[[:space:]]+x10,[[:space:]]*#0x3c0'
printf '%s\n' "$entry" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*sctlr_el2'
printf '%s\n' "$entry" | grep -Eq 'tst[[:space:]]+x10,[[:space:]]*#0x1'
printf '%s\n' "$entry" | grep -Eq 'tst[[:space:]]+x10,[[:space:]]*#0x2000000'
printf '%s\n' "$entry" | grep -Eq 'tst[[:space:]]+x0,[[:space:]]*#0xfff'
printf '%s\n' "$entry" | grep -Eiq 'msr[[:space:]]+pan,[[:space:]]*#0x1'
printf '%s\n' "$entry" | grep -Eiq 'msr[[:space:]]+ssbs,[[:space:]]*#0x1'

# Secondary entry validates the same local translation/security state, consumes
# the fixed handoff and passes raw MPIDR_EL1 to composition.
secondary=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_secondary_entry>:/,/^$/p')
printf '%s\n' "$secondary" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*sctlr_el2'
printf '%s\n' "$secondary" | grep -Eq 'tst[[:space:]]+x0,[[:space:]]*#0x1f'
printf '%s\n' "$secondary" | grep -Eq 'tst[[:space:]]+x20,[[:space:]]*#0xf'
printf '%s\n' "$secondary" | grep -Eiq 'mrs[[:space:]]+x1,[[:space:]]*mpidr_el1'
printf '%s\n' "$secondary" | grep -Eiq 'msr[[:space:]]+ssbs,[[:space:]]*#0x1'
aarch64_swiftq_compile llvm-objdump -r "$out/Entry.o" | grep -q 'tarwin_kernel_secondary_bootstrap'

# Configured ASID-aware root replacement proves the architectural execution
# contract at the assembly boundary: all DAIF masks, PAN, the exact TCR/MAIR
# witnesses, optional TCR2/PIR banks, the live TTBR1 host witness and high-half
# kernel state. A witness mismatch must fail before writing TTBR0.
configured=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_w1_switch_configured_common>:/,/<tarwin_w1_switch_user_root_configured>:/p')
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x9,[[:space:]]*hcr_el2'
printf '%s\n' "$configured" | grep -Eq 'cmp[[:space:]]+x7,[[:space:]]*#0x3c0'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(pan|PAN)'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(tcr_el2|TCR_EL2)'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(mair_el2|MAIR_EL2)'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(tcr2_el2|TCR2_EL2)'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(pir_el2|PIR_EL2)'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(pire0_el2|PIRE0_EL2)'
printf '%s\n' "$configured" | grep -Eiq 'mrs[[:space:]]+x7,[[:space:]]*(ttbr1_el2|TTBR1_EL2)'
printf '%s\n' "$configured" | grep -Eiq 'msr[[:space:]]+(ttbr0_el2|TTBR0_EL2),[[:space:]]*x0'
test "$(printf '%s\n' "$configured" | grep -cEi 'msr[[:space:]]+(ttbr0_el2|TTBR0_EL2)')" -eq 1

# The trap dispatcher cannot re-read FAR_EL2 reliably after nested exceptions.
# The entry itself must capture it into the frame allocation's metadata word.
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eiq 'mrs[[:space:]]+x9,[[:space:]]*far_el2'
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'str[[:space:]]+x9,[[:space:]]*\[sp,[[:space:]]*#0x358\]'
# POR_EL0 is user-writable architectural state on FEAT_S1POE machines. Its
# save and both return-path restores sit behind bit 2 of the same per-CPU
# optional-state gate, and the frame word is at 0x140.
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi '(mrs|msr).*(por_el0|s3_3_c10_c2_4)')" -ge 5
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'str[[:space:]]+x11,[[:space:]]*\[sp,[[:space:]]*#0x140\]'
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE 'ldr[[:space:]]+x12,[[:space:]]*\[(x9|x18),[[:space:]]*#0x140\]')" -eq 2
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE 'tbz[[:space:]]+[wx]1[0-9],[[:space:]]*#0x2,')" -ge 3
# Process PAC key separation is a reference, never key material copied into
# the frame: both lower-EL return forms load the pinned bank word at 0x148,
# the entry and both returns install all five architectural key pairs behind
# bit 3 of the per-CPU optional-state gate. Entry copies this CPU's active
# bank reference into the frame; validated lower-EL returns republish it.
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi 'msr[[:space:]]+(apiakeylo_el1|s3_0_c2_c1_0),')" -ge 4
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi 'msr[[:space:]]+(apibkeylo_el1|s3_0_c2_c1_2),')" -ge 4
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi 'msr[[:space:]]+(apdakeylo_el1|s3_0_c2_c2_0),')" -ge 4
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi 'msr[[:space:]]+(apdbkeylo_el1|s3_0_c2_c2_2),')" -ge 4
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi 'msr[[:space:]]+(apgakeylo_el1|s3_0_c2_c2_4),')" -ge 4
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE 'ldr[[:space:]]+x11,[[:space:]]*\[(x9|x18),[[:space:]]*#0x148\]')" -eq 2
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE 'tbz[[:space:]]+[wx]1[0-9],[[:space:]]*#0x3,')" -ge 3
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'ldr[[:space:]]+x11,[[:space:]]*\[x9,[[:space:]]*#0x40\]'
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE 'str[[:space:]]+x11,[[:space:]]*\[sp,[[:space:]]*#0x148\]')" -eq 1
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE 'str[[:space:]]+x11,[[:space:]]*\[x14,[[:space:]]*#0x40\]')" -eq 2
# GCSPR_EL0 is user control-flow state: exception save and both return paths
# must access it only behind the machine-wide per-CPU GCS publication gate.
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi '(mrs|msr).*gcspr_el0')" -ge 3
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'str[[:space:]]+x11,[[:space:]]*\[sp,[[:space:]]*#0x130\]'
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'ldr[[:space:]]+x12,[[:space:]]*\[(x9|x18),[[:space:]]*#0x130\]'
# The machine-context layout uses offset 0x78 for GCSPR_EL2.  Only the
# opt-in GCS switch form may read or write that architected register; the
# ordinary form must remain usable on hardware without FEAT_GCS.
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi '(mrs|msr).*gcspr_el2')" -ge 4
# GCSCR_EL2 has its two accessors, in the suspend path one save and one
# restore behind the block's guarded-control-stack bank bit, and the one
# write that turns the kernel's guarded control stack on. GCSCRE0_EL1 has
# its two accessors and one save/restore pair in the suspend path; exception
# entry and exit do not rewrite user control policy.
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi '(mrs|msr).*gcscr_el2' | grep -qx 5
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | grep -cEi '(mrs|msr).*(gcscre0_el1|s3_0_c2_c5_2)' | grep -qx 4
gcs_enter=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_aarch64_gcs_enter>:/,/^$/p')
test "$(printf '%s\n' "$gcs_enter" | grep -cEi 'msr.*gcscr_el2')" -eq 1
# It publishes the exception shadow stack (offset 0x38) before the gate bit
# (offset 0x10), and enters the continuation on its own stack by a jump: no
# instruction of the routine pushes a control-stack entry.
printf '%s\n' "$gcs_enter" | grep -Eq 'str[[:space:]]+x1,[[:space:]]*\[x9,[[:space:]]*#0x38\]'
printf '%s\n' "$gcs_enter" | grep -Eq 'orr[[:space:]]+x11,[[:space:]]*x11,[[:space:]]*#0x2'
printf '%s\n' "$gcs_enter" | grep -Eq 'mov[[:space:]]+sp,[[:space:]]*x4'
printf '%s\n' "$gcs_enter" | grep -Eq 'br[[:space:]]+x16'
! printf '%s\n' "$gcs_enter" | grep -Eq '[[:space:]](bl|blr)[[:space:]]'
# Kernel GCS in the exception path (Tarwin section 8.3): the entry keeps the
# interrupted GCSPR_EL2 in the frame word at 0x138 and the exit and the
# thread-work path load it back, every access behind bit 1 of the per-CPU
# gate word. No path may test that word for zero: bit 0 alone is user GCS.
vector=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_vector_common>:/,/<tarwin_aarch64_eret_frame>:/p')
printf '%s\n' "$vector" | grep -Eq 'str[[:space:]]+x14,[[:space:]]*\[sp,[[:space:]]*#0x138\]'
test "$(printf '%s\n' "$vector" | grep -cE 'ldr[[:space:]]+x12,[[:space:]]*\[(x9|sp),[[:space:]]*#0x138\]')" -eq 2
test "$(printf '%s\n' "$vector" | grep -cE 'tbz[[:space:]]+[wx]1[0-9],[[:space:]]*#0x1,')" -ge 3
test "$(printf '%s\n' "$vector" | grep -cEi 'msr[[:space:]]+gcspr_el2')" -eq 3
printf '%s\n' "$vector" | grep -Eq 'ldr[[:space:]]+x13,[[:space:]]*\[x9,[[:space:]]*#0x38\]'
suspend=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_aarch64_cpu_suspend>:/,/<tarwin_aarch64_suspend_resume_entry_address>:/p')
test "$(printf '%s\n' "$suspend" | grep -cEi '(mrs|msr).*gcscr_el2')" -eq 2
# POR_EL2 has one read and one write accessor, and a power-down suspend saves
# and restores it behind the block's permission-overlay bank bit.
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | grep -cEi '(mrs|msr).*(por_el2|s3_4_c10_c2_4)')" -eq 4
test "$(printf '%s\n' "$suspend" \
  | grep -cEi '(mrs|msr).*(por_el2|s3_4_c10_c2_4)')" -eq 2
test "$(printf '%s\n' "$suspend" \
  | grep -cEi '(mrs|msr).*(por_el0|s3_3_c10_c2_4)')" -eq 2
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi '[[:space:]]gcsb[[:space:]]+dsync' | grep -qx 2
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'str[[:space:]]+x13,[[:space:]]*\[x0,[[:space:]]*#0x78\]'
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'ldr[[:space:]]+x13,[[:space:]]*\[x1,[[:space:]]*#0x78\]'
# A first GCS context enters through ret, so initialization must seed both
# the shadow-stack entry at the initial GCSPR and the matching x30 slot.
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'str[[:space:]]+x10,[[:space:]]*\[x4\]'
aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -Eq 'str[[:space:]]+x10,[[:space:]]*\[x0,[[:space:]]*#0x58\]'

# The same-machine-context implementation backs four entry policies. Its mode
# word must test GCS and process-boundary bits independently; a plain zero
# test would turn a barrier-only switch into an undefined GCSPR access on a
# machine without FEAT_GCS. The barrier is the final operation before ret.
context_common=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_aarch64_context_switch_common>:/,/<tarwin_aarch64_fp_save>:/p')
printf '%s\n' "$context_common" | grep -Eq 'tbz[[:space:]]+[wx]12,[[:space:]]*#0x0'
printf '%s\n' "$context_common" | grep -Eq 'tbz[[:space:]]+[wx]12,[[:space:]]*#0x1'
process_tail=$(printf '%s\n' "$context_common" | tail -12)
printf '%s\n' "$process_tail" | grep -Eiq '^[[:space:]]*[0-9a-f]+:[[:space:]].*[[:space:]]sb$'
printf '%s\n' "$process_tail" | grep -Eiq '^[[:space:]]*[0-9a-f]+:[[:space:]].*[[:space:]]isb$'

# The @KernelFloatingPoint save/restore boundary is a complete exact copy:
# sixteen quad-register pairs in order plus FPCR/FPSR at the fixed word pair.
fpsave=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_fp_save>:/,/<tarwin_aarch64_fp_restore>:/p')
fprestore=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_fp_restore>:/,/<tarwin_aarch64_ldtr8>:/p')
test "$(printf '%s\n' "$fpsave" | grep -cE '^[[:space:]]+[0-9a-f]+:.*[[:space:]]stp[[:space:]]+q')" -eq 16
test "$(printf '%s\n' "$fprestore" | grep -cE '^[[:space:]]+[0-9a-f]+:.*[[:space:]]ldp[[:space:]]+q')" -eq 16
printf '%s\n' "$fpsave" | grep -Eq 'stp[[:space:]]+q30,[[:space:]]*q31,[[:space:]]*\[x0,[[:space:]]*#0x1e0\]'
printf '%s\n' "$fpsave" | grep -Eiq 'mrs[[:space:]]+x9,[[:space:]]*fpcr'
printf '%s\n' "$fpsave" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*fpsr'
printf '%s\n' "$fpsave" | grep -Eq 'str[[:space:]]+x9,[[:space:]]*\[x0,[[:space:]]*#0x200\]'
printf '%s\n' "$fpsave" | grep -Eq 'str[[:space:]]+x10,[[:space:]]*\[x0,[[:space:]]*#0x208\]'
printf '%s\n' "$fprestore" | grep -Eq 'ldr[[:space:]]+x9,[[:space:]]*\[x0,[[:space:]]*#0x200\]'
printf '%s\n' "$fprestore" | grep -Eq 'ldr[[:space:]]+x10,[[:space:]]*\[x0,[[:space:]]*#0x208\]'
printf '%s\n' "$fprestore" | grep -Eq 'ldp[[:space:]]+q30,[[:space:]]*q31,[[:space:]]*\[x0,[[:space:]]*#0x1e0\]'
# Kernel floating-point code starts from zero control and status words.
fpdefaults=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_fp_kernel_defaults>:/,/[[:space:]]ret$/p')
printf '%s\n' "$fpdefaults" | grep -Eiq 'msr[[:space:]]+fpcr,[[:space:]]*xzr'
printf '%s\n' "$fpdefaults" | grep -Eiq 'msr[[:space:]]+fpsr,[[:space:]]*xzr'

# Every vector stub starts with the baseline speculation barrier required at
# the user-to-kernel boundary before model-specific mitigation policy can run.
# One additional SB is the process-boundary context-switch transition. Slot
# zero is representative of the macro-generated stubs: masking must close the
# exception-stack nesting window before the first entry-store to memory.
# The shared entry adds one more: the join point of the §25.8 branch-history
# mitigation, which every form and the same-EL bypass reach.
test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cE '[[:space:]]sb$')" -ge 18
vector0=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_vector_stub_0>:/,/^$/p')
printf '%s\n' "$vector0" | grep -Eiq 'msr[[:space:]]+daifset,[[:space:]]*#0xf'
printf '%s\n' "$vector0" | grep -Eiq 'msr[[:space:]]+ssbs,[[:space:]]*#0x1'

# §18.4/§25.8: the shared entry selects the per-CPU branch-history mitigation
# from the control word at offset 32 for lower-EL slots only. The clearing
# instruction is followed by ISB, the loop is a taken branch per iteration,
# the firmware form loads SMCCC_ARCH_WORKAROUND_3 into w0 and issues SMC, and
# the selection happens before the entry's first BL.
common=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_vector_common>:/,/<tarwin_vector_no_percpu>:/p')
mitigation=$(printf '%s\n' "$common" | sed -n '/ldr[[:space:]]*x13, \[x9, #0x20\]/,/[[:space:]]sb$/p')
test -n "$mitigation"
printf '%s\n' "$mitigation" | grep -Eq 'and[[:space:]]+x14,[[:space:]]*x13,[[:space:]]*#0xff'
printf '%s\n' "$mitigation" | grep -Eq 'clrbhb|hint[[:space:]]+#0x16'
printf '%s\n' "$mitigation" | grep -Eq '[[:space:]]isb$'
printf '%s\n' "$mitigation" | grep -Eq 'ubfx[[:space:]]+x14,[[:space:]]*x13,[[:space:]]*#(0x)?8,[[:space:]]*#(16|0x10)'
printf '%s\n' "$mitigation" | grep -Eq 'subs[[:space:]]+x14,[[:space:]]*x14,[[:space:]]*#0x1'
printf '%s\n' "$mitigation" | grep -Eq 'movk[[:space:]]+w0,[[:space:]]*#0x8000,[[:space:]]*lsl[[:space:]]*#16'
printf '%s\n' "$mitigation" | grep -Eq 'smc[[:space:]]+#0'
if printf '%s\n' "$mitigation" | grep -Eq '[[:space:]](bl|blr|br|ret)([[:space:]]|$)'; then exit 1; fi
before=$(printf '%s\n' "$common" | sed -n '1,/ldr[[:space:]]*x13, \[x9, #0x20\]/p')
if printf '%s\n' "$before" | grep -Eq '[[:space:]](bl|blr|br|ret)([[:space:]]|$)'; then exit 1; fi

# Bulk user copies must use unprivileged accesses on the user side in every
# byte, head, chunk and tail shape. Their fixup symbols are exact branches out
# of the same function; losing one would turn a §10.3 user fault into a panic.
for symbol in \
  tarwin_aarch64_copyin_head_access tarwin_aarch64_copyin_chunk_access \
  tarwin_aarch64_copyin_tail_access tarwin_aarch64_copyin_byte_access \
  tarwin_aarch64_copyin_fixup tarwin_aarch64_copyout_head_access \
  tarwin_aarch64_copyout_chunk_access tarwin_aarch64_copyout_tail_access \
  tarwin_aarch64_copyout_byte_access tarwin_aarch64_copyout_fixup; do
  grep -q " $symbol\$" "$defined"
done
copyin=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_copyin>:/,/<tarwin_aarch64_copyout>:/p')
copyout=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_copyout>:/,/<tarwin_aarch64_install_exception_vectors>:/p')
test "$(printf '%s\n' "$copyin" | grep -cE '[[:space:]]ldtrb[[:space:]]')" -eq 3
test "$(printf '%s\n' "$copyin" | grep -cE '[[:space:]]ldtr[[:space:]]')" -eq 1
test "$(printf '%s\n' "$copyout" | grep -cE '[[:space:]]sttrb[[:space:]]')" -eq 3
test "$(printf '%s\n' "$copyout" | grep -cE '[[:space:]]sttr[[:space:]]')" -eq 1
! printf '%s\n' "$copyin" | grep -Eq '[[:space:]]sttrb?[[:space:]]'
! printf '%s\n' "$copyout" | grep -Eq '[[:space:]]ldtrb?[[:space:]]'

# The assembly publisher writes the exact access/fixup link addresses in the
# order decoded by ArmExpectedUserCopyFaults. Relocation order is the real
# cross-language contract here; objdump prints zeros before linking.
aarch64_swiftq_compile llvm-objdump -r "$out/Entry.o" \
  | awk '$2 == "R_AARCH64_ADR_PREL_PG_HI21" && $3 ~ /^tarwin_aarch64_(ldtr8|sttr8|copyin|copyout)/ { print $3 }' \
  >"$out/fault-order"
cat >"$out/expected-fault-order" <<'EOF'
tarwin_aarch64_ldtr8_access
tarwin_aarch64_ldtr8_fixup
tarwin_aarch64_sttr8_access
tarwin_aarch64_sttr8_fixup
tarwin_aarch64_copyin_head_access
tarwin_aarch64_copyin_chunk_access
tarwin_aarch64_copyin_tail_access
tarwin_aarch64_copyin_byte_access
tarwin_aarch64_copyin_fixup
tarwin_aarch64_copyout_head_access
tarwin_aarch64_copyout_chunk_access
tarwin_aarch64_copyout_tail_access
tarwin_aarch64_copyout_byte_access
tarwin_aarch64_copyout_fixup
EOF
cmp "$out/expected-fault-order" "$out/fault-order"
publisher=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
  | sed -n '/<tarwin_aarch64_populate_user_copy_faults>:/,/<tarwin_aarch64_install_exception_vectors>:/p')
test "$(printf '%s\n' "$publisher" | grep -cE '[[:space:]]str[[:space:]]+x1,[[:space:]]*\[x0')" -eq 14

# Section 6.7 control-flow integrity: the key-install subroutine probes the
# mandatory BTI and pointer-authentication ID encodings, validates nonzero key
# material, installs every key register and publishes the SCTLR_EL2 enable
# bits. The boot path derives ten words from the TBIB seed with the splitmix64
# finalizer (two multiply rounds per word) before the bootstrap call.
cfi=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_install_cfi>:/,/^$/p')
printf '%s\n' "$cfi" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*id_aa64pfr1_el1'
printf '%s\n' "$cfi" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*id_aa64isar1_el1'
printf '%s\n' "$cfi" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*id_aa64isar2_el1'
for key in apiakeylo_el1 apiakeyhi_el1 apibkeylo_el1 apibkeyhi_el1 \
  apdakeylo_el1 apdakeyhi_el1 apdbkeylo_el1 apdbkeyhi_el1 \
  apgakeylo_el1 apgakeyhi_el1; do
  printf '%s\n' "$cfi" | grep -Eiq "msr[[:space:]]+$key,"
done
printf '%s\n' "$cfi" | grep -Eiq 'msr[[:space:]]+sctlr_el2,'
test "$(printf '%s\n' "$cfi" | grep -cE '^[[:space:]]+[0-9a-f]+:[[:space:]].*cbz[[:space:]]+x8,')" -ge 1

test "$(printf '%s\n' "$entry" | grep -cE 'mul[[:space:]]+x8,')" -eq 20
printf '%s\n' "$entry" | grep -Eq 'ldp[[:space:]]+x8,[[:space:]]*x9,[[:space:]]*\[x19,[[:space:]]*#0x60\]'
printf '%s\n' "$entry" | grep -Eq 'ldp[[:space:]]+x14,[[:space:]]*x15,[[:space:]]*\[x19,[[:space:]]*#0x90\]'
aarch64_swiftq_compile llvm-nm --defined-only "$out/Entry.o" | grep -q ' tarwin_aarch64_pac_key_storage$'

# Secondary entry validates the key-block handoff word: nonzero and 8-aligned.
printf '%s\n' "$secondary" | grep -Eq 'cbz[[:space:]]+x22,'
printf '%s\n' "$secondary" | grep -Eq 'tst[[:space:]]+x22,[[:space:]]*#0x7'

# Stage-one invalidation dispatch includes the optional range forms behind
# distinct selectors, inside the same leading store barrier and trailing
# completion barrier as the mandatory single-page operations.
tlbi=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_tlbi>:/,/^$/p')
printf '%s\n' "$tlbi" | grep -Eq 'tlbi[[:space:]]+rvae1is,[[:space:]]*x1'
printf '%s\n' "$tlbi" | grep -Eq 'tlbi[[:space:]]+rvale1is,[[:space:]]*x1'
printf '%s\n' "$tlbi" | grep -Eq 'tlbi[[:space:]]+vaae1is,[[:space:]]*x1'
printf '%s\n' "$tlbi" | grep -Eq 'tlbi[[:space:]]+vaale1is,[[:space:]]*x1'
printf '%s\n' "$tlbi" | grep -Eq 'tlbi[[:space:]]+rvaae1is,[[:space:]]*x1'
printf '%s\n' "$tlbi" | grep -Eq 'tlbi[[:space:]]+rvaale1is,[[:space:]]*x1'
printf '%s\n' "$tlbi" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0x5'
printf '%s\n' "$tlbi" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0x6'
printf '%s\n' "$tlbi" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0x7'
printf '%s\n' "$tlbi" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0x8'
printf '%s\n' "$tlbi" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0x9'
printf '%s\n' "$tlbi" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0xa'
test "$(printf '%s\n' "$tlbi" | grep -cE 'dsb[[:space:]]+ishst')" -eq 1
test "$(printf '%s\n' "$tlbi" | grep -cE 'dsb[[:space:]]+ish$')" -eq 1

# Stage-two invalidation dispatch includes the leaf-exact and optional range
# forms behind distinct selectors, inside the same barrier pair as the
# all-levels and VM-wide operations.
tlbi2=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_tlbi_stage2>:/,/^$/p')
printf '%s\n' "$tlbi2" | grep -Eq 'tlbi[[:space:]]+ipas2e1is,[[:space:]]*x1'
printf '%s\n' "$tlbi2" | grep -Eq 'tlbi[[:space:]]+ipas2le1is,[[:space:]]*x1'
printf '%s\n' "$tlbi2" | grep -Eq 'tlbi[[:space:]]+ripas2e1is,[[:space:]]*x1'
printf '%s\n' "$tlbi2" | grep -Eq 'tlbi[[:space:]]+ripas2le1is,[[:space:]]*x1'
printf '%s\n' "$tlbi2" | grep -Eq 'tlbi[[:space:]]+vmalls12e1is'
printf '%s\n' "$tlbi2" | grep -Eq 'cmp[[:space:]]+x0,[[:space:]]*#0x5'
test "$(printf '%s\n' "$tlbi2" | grep -cE 'dsb[[:space:]]+ishst')" -eq 1
test "$(printf '%s\n' "$tlbi2" | grep -cE 'dsb[[:space:]]+ish$')" -eq 1

# Local GIC CPU-interface initialization proves the system-register enable and
# separate-deactivation control by read-back, rejects reserved priority widths
# and noncanonical PMR bytes before enabling Group 1, clears exactly the
# width-implied active-priority registers, and verifies both the enable and PMR.
gicinit=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_gic_cpu_init>:/,/^$/p')
printf '%s\n' "$gicinit" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*ICC_SRE_EL2'
printf '%s\n' "$gicinit" | grep -Eiq 'msr[[:space:]]+ICC_SRE_EL2,[[:space:]]*x10'
printf '%s\n' "$gicinit" | grep -Eq 'cmp[[:space:]]+x11,[[:space:]]*#0x4'
printf '%s\n' "$gicinit" | grep -Eiq 'msr[[:space:]]+ICC_CTLR_EL1,[[:space:]]*x10'
printf '%s\n' "$gicinit" | grep -Eiq 'msr[[:space:]]+ICC_AP1R0_EL1,[[:space:]]*xzr'
printf '%s\n' "$gicinit" | grep -Eq 'cmp[[:space:]]+x11,[[:space:]]*#0x6'
printf '%s\n' "$gicinit" | grep -Eq 'cmp[[:space:]]+x11,[[:space:]]*#0x7'
printf '%s\n' "$gicinit" | grep -Eiq 'msr[[:space:]]+ICC_AP1R3_EL1,[[:space:]]*xzr'
printf '%s\n' "$gicinit" | grep -Eiq 'msr[[:space:]]+ICC_BPR1_EL1,[[:space:]]*xzr'
printf '%s\n' "$gicinit" | grep -Eiq 'msr[[:space:]]+ICC_PMR_EL1,[[:space:]]*x9'
printf '%s\n' "$gicinit" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*ICC_IGRPEN1_EL1'
printf '%s\n' "$gicinit" | grep -Eiq 'mrs[[:space:]]+x10,[[:space:]]*ICC_PMR_EL1'

# LPI property publication uses a real point-of-coherency cache clean with
# system barriers on both sides; a normal store alone is not architectural
# evidence that a redistributor can observe the updated byte.
cacheclean=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_cache_clean_poc>:/,/^$/p')
printf '%s\n' "$cacheclean" | grep -Eiq 'dc[[:space:]]+cvac,[[:space:]]*x0'
test "$(printf '%s\n' "$cacheclean" | grep -cE 'dsb[[:space:]]+sy')" -eq 2

# Exact-range data-cache maintenance discovers CTR_EL0 rather than assuming a
# line size, emits each architectural operation in its own ascending loop and
# brackets the loop with system barriers.  The common body is internal; the
# public wrappers remain separate link symbols with landing pads.
ctrread=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_read_ctr>:/,/^$/p')
printf '%s\n' "$ctrread" | grep -Eiq 'mrs[[:space:]]+x0,[[:space:]]*ctr_el0'
for symbol in \
  tarwin_aarch64_cache_clean_poc_range \
  tarwin_aarch64_cache_flush_poc_range \
  tarwin_aarch64_cache_invalidate_poc_range; do
  body=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n "/<$symbol>:/,/^$/p")
  printf '%s\n' "$body" | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]bti[[:space:]]+c'
  printf '%s\n' "$body" | grep -q '<tarwin_aarch64_cache_range_common>'
done
cacherange=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_cache_range_common>:/,/^$/p')
printf '%s\n' "$cacherange" | grep -Eiq 'mrs[[:space:]]+x3,[[:space:]]*ctr_el0'
printf '%s\n' "$cacherange" | grep -Eq 'ubfx[[:space:]]+x3,[[:space:]]*x3,[[:space:]]*#16,[[:space:]]*#4'
printf '%s\n' "$cacherange" | grep -Eiq 'dc[[:space:]]+cvac,[[:space:]]*x5'
printf '%s\n' "$cacherange" | grep -Eiq 'dc[[:space:]]+civac,[[:space:]]*x5'
printf '%s\n' "$cacherange" | grep -Eiq 'dc[[:space:]]+ivac,[[:space:]]*x5'
test "$(printf '%s\n' "$cacherange" | grep -cE 'dsb[[:space:]]+sy')" -eq 2

# Written instructions become executable only through the architecture's
# data-clean/instruction-invalidate sequence. The primitive reads CTR_EL0
# rather than assuming one cache-line size, uses both cache-maintenance
# operations, completes each phase in the inner-shareable domain and finishes
# with instruction synchronization.
icachesync=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_instruction_cache_sync>:/,/^$/p')
printf '%s\n' "$icachesync" | grep -Eiq 'mrs[[:space:]]+x2,[[:space:]]*ctr_el0'
printf '%s\n' "$icachesync" | grep -Eiq 'dc[[:space:]]+cvau,[[:space:]]*x4'
printf '%s\n' "$icachesync" | grep -Eiq 'ic[[:space:]]+ivau,[[:space:]]*x4'
test "$(printf '%s\n' "$icachesync" | grep -cE 'dsb[[:space:]]+ish')" -eq 2
printf '%s\n' "$icachesync" | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]isb$'

# The architected PMU cycle counter is not an indexed PMEVCNTRn access. Each
# value/filter register has exactly one read and one write primitive, with
# instruction synchronization after writes so subsequent ownership evidence is
# not sampled before the control transfer is architecturally visible.
for register in pmccntr_el0 pmccfiltr_el0; do
  test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi "mrs[[:space:]]+x0,[[:space:]]*$register")" -eq 1
  test "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | grep -cEi "msr[[:space:]]+$register,[[:space:]]*x0")" -eq 1
done
printf '%s\n' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_pmu_write_pmccntr>:/,/^$/p')" \
  | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]isb$'
printf '%s\n' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_pmu_write_pmccfiltr>:/,/^$/p')" \
  | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]isb$'

# CPACR_EL1, not CPTR_EL2, is the lower-exception-level lazy floating-point
# and vector trap control used for user threads in the VHE host regime.
cpacrread=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_read_cpacr>:/,/^$/p')
cpacrwrite=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_write_cpacr>:/,/^$/p')
printf '%s\n' "$cpacrread" | grep -Eiq 'mrs[[:space:]]+x0,[[:space:]]*cpacr_el1'
printf '%s\n' "$cpacrwrite" | grep -Eiq 'msr[[:space:]]+cpacr_el1,[[:space:]]*x0'
printf '%s\n' "$cpacrwrite" | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]isb$'

# Optional scalable-vector control uses the host EL2 registers. The numeric
# encodings are required because the baseline assembler target does not enable
# the optional SVE/SME register names merely for control access.
for pair in 'read_zcr ZCR_EL2' 'write_zcr ZCR_EL2' 'read_smcr SMCR_EL2' 'write_smcr SMCR_EL2'; do
  set -- $pair
  body=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n "/<tarwin_aarch64_$1>:/,/^$/p")
  printf '%s\n' "$body" | grep -Eiq "[[:space:]]$2"
done
printf '%s\n' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_write_zcr>:/,/^$/p')" \
  | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]isb$'
printf '%s\n' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_write_smcr>:/,/^$/p')" \
  | grep -Eiq '^[[:space:]]+[0-9a-f]+:[[:space:]].*[[:space:]]isb$'

# Optional MTE primitives and fault synchronization are exact architectural
# operations. Context switch consumes asynchronous tag-fault state only behind
# per-CPU control bit one, orders indirect TFSR writes with DSB+ISB before the
# reads, clears both status registers and stores the snapshot at context word
# 640 (#0x280). Save/restore use one packed byte per two 16-byte granules.
context=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o"   | sed -n '/<tarwin_aarch64_context_switch_common>:/,/^$/p')
printf '%s
' "$context" | grep -Eiq 'mrs[[:space:]]+x15,[[:space:]]*tpidr_el1'
printf '%s
' "$context" | grep -Eq 'ldr[[:space:]]+x15,[[:space:]]*\[x15,[[:space:]]*#0x18\]'
printf '%s
' "$context" | grep -Eiq 'tbz[[:space:]]+w15,[[:space:]]*#0x1'
printf '%s
' "$context" | grep -Eiq 'dsb[[:space:]]+sy'
printf '%s
' "$context" | grep -Eiq 'mrs[[:space:]]+x14,[[:space:]]*tfsre0_el1'
printf '%s
' "$context" | grep -Eiq 'mrs[[:space:]]+x16,[[:space:]]*tfsr_el2'
printf '%s
' "$context" | grep -Eiq 'msr[[:space:]]+tfsre0_el1,[[:space:]]*xzr'
printf '%s
' "$context" | grep -Eiq 'msr[[:space:]]+tfsr_el2,[[:space:]]*xzr'
printf '%s
' "$context" | grep -Eq 'str[[:space:]]+x14,[[:space:]]*\[x0,[[:space:]]*#0x280\]'
printf '%s
' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_mte_irg>:/,/^$/p')"   | grep -Eq 'irg[[:space:]]+x0,[[:space:]]*x0'
mtesave=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_mte_save_page_tags>:/,/^$/p')
mterestore=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_mte_restore_page_tags>:/,/^$/p')
test "$(printf '%s
' "$mtesave" | grep -cE '^[[:space:]]+[0-9a-f]+:[[:space:]].*ldg[[:space:]]')" -eq 2
test "$(printf '%s
' "$mterestore" | grep -cE '^[[:space:]]+[0-9a-f]+:[[:space:]].*stg[[:space:]]')" -eq 2
printf '%s
' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_mte_zero_and_tag>:/,/^$/p')"   | grep -Eq 'stz2g[[:space:]]+x2,'
printf '%s
' "$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_vector_common>:/,/^$/p')"   | grep -Eiq 'msr[[:space:]]+tco,[[:space:]]*#0x0'

# Every callable exported function carries a branch-target pad so composition
# may map kernel text guarded: forward-edge integrity must not depend on how
# a call site is constructed.  Data symbols, the vector table itself and the
# exact access/fixup boundary labels are exported for layout or exception
# evidence but are not callable entries, so they are excluded. install_cfi
# is a custom-x16-ABI helper reached by direct assembly branches, never an
# indirect C-callable boundary.
missing_bti="$out/missing-bti"
: >"$missing_bti"
for symbol in $(grep '^.globl' "$root/Sources/TarwinArchAarch64Asm/Entry.S" \
  | awk '{print $2}' \
  | grep -vE '^tarwin_aarch64_(boot_stack_(bottom|top)|pac_key_storage|vectors|guest_vectors|install_cfi)$' \
  | grep -vE '^tarwin_aarch64_.*_(access|fixup)$'); do
  first=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" \
    | sed -n "/<$symbol>:/,/^\$/p" \
    | awk '$1 ~ /^[0-9a-f]+:$/ { print; exit }')
  if ! printf '%s\n' "$first" | grep -Eq '[[:space:]]bti[[:space:]]+c'; then
    printf '%s: %s\n' "$symbol" "$first" >>"$missing_bti"
  fi
done
if [ -s "$missing_bti" ]; then
  cat "$missing_bti" >&2
  echo "exported callable aarch64 primitive lacks bti c" >&2
  exit 1
fi


# RNDR/RNDRRS carry success in NZCV, not in a reserved output value. The
# primitives must consume the flags before any flag-changing instruction and
# publish the random word only on success.
rndr=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_rndr_checked>:/,/^$/p')
printf '%s
' "$rndr" | grep -Eiq 'mrs[[:space:]]+x2,[[:space:]]*rndr'
printf '%s
' "$rndr" | grep -Eq 'cset[[:space:]]+x1,[[:space:]]*ne'
printf '%s
' "$rndr" | grep -Eq 'str[[:space:]]+x2,[[:space:]]*\[x0\]'
printf '%s
' "$rndr" | grep -Eq 'mov[[:space:]]+x0,[[:space:]]*x1'
rndrrs=$(aarch64_swiftq_compile llvm-objdump -d "$out/Entry.o" | sed -n '/<tarwin_aarch64_rndrrs_checked>:/,/^$/p')
printf '%s
' "$rndrrs" | grep -Eiq 'mrs[[:space:]]+x2,[[:space:]]*rndrrs'
printf '%s
' "$rndrrs" | grep -Eq 'cset[[:space:]]+x1,[[:space:]]*ne'

echo "aarch64 entry assembly: cross-assembled and link boundary checked"
