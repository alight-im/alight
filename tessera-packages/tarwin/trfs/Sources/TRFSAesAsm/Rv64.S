/*
 * AES-256 and XTS with the Zkne and Zknd scalar instructions. See
 * include/TRFSAesAsm.h. Empty on other architectures. Integer registers
 * only; the ones that held key or data are cleared on return.
 */
#if defined(__riscv) && __riscv_xlen == 64
.option arch, +zkne, +zknd
.text

.macro trfs_next_tweak
  srai t2, a7, 63
  and t2, t2, t6
  srli t3, a6, 63
  slli a7, a7, 1
  or a7, a7, t3
  slli a6, a6, 1
  xor a6, a6, t2
.endm

.macro trfs_encrypt_state
  ld t2, 0(a0)
  ld t3, 8(a0)
  xor t0, t0, t2
  xor t1, t1, t3
.irp o, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208
  aes64esm t2, t0, t1
  aes64esm t3, t1, t0
  ld t4, \o(a0)
  ld t5, \o + 8(a0)
  xor t0, t2, t4
  xor t1, t3, t5
.endr
  aes64es t2, t0, t1
  aes64es t3, t1, t0
  ld t4, 224(a0)
  ld t5, 232(a0)
  xor t0, t2, t4
  xor t1, t3, t5
.endm

.macro trfs_decrypt_state
  ld t2, 224(a0)
  ld t3, 232(a0)
  xor t0, t0, t2
  xor t1, t1, t3
.irp o, 208, 192, 176, 160, 144, 128, 112, 96, 80, 64, 48, 32, 16
  aes64dsm t2, t0, t1
  aes64dsm t3, t1, t0
  ld t4, \o(a0)
  ld t5, \o + 8(a0)
  xor t0, t2, t4
  xor t1, t3, t5
.endr
  aes64ds t2, t0, t1
  aes64ds t3, t1, t0
  ld t4, 0(a0)
  ld t5, 8(a0)
  xor t0, t2, t4
  xor t1, t3, t5
.endm

.macro trfs_clear_temporaries
  li t0, 0
  li t1, 0
  li t2, 0
  li t3, 0
  li t4, 0
  li t5, 0
.endm

.globl trfs_aes_instructions_probe
.p2align 2
trfs_aes_instructions_probe:
  li a0, 0
  ret

.globl trfs_aes_sub_word
.p2align 2
trfs_aes_sub_word:
  slli a0, a0, 32
  aes64ks1i a0, a0, 10
  sext.w a0, a0
  ret

.globl trfs_aes256_inverse_schedule
.p2align 2
trfs_aes256_inverse_schedule:
  ld t0, 0(a0)
  ld t1, 8(a0)
  sd t0, 0(a1)
  sd t1, 8(a1)
  ld t0, 224(a0)
  ld t1, 232(a0)
  sd t0, 224(a1)
  sd t1, 232(a1)
.irp o, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208
  ld t0, \o(a0)
  ld t1, \o + 8(a0)
  aes64im t0, t0
  aes64im t1, t1
  sd t0, \o(a1)
  sd t1, \o + 8(a1)
.endr
  li t0, 0
  li t1, 0
  ret

.globl trfs_aes256_encrypt_block
.p2align 2
trfs_aes256_encrypt_block:
  ld t0, 0(a1)
  ld t1, 8(a1)
  trfs_encrypt_state
  sd t0, 0(a1)
  sd t1, 8(a1)
  trfs_clear_temporaries
  ret

/* a0 schedule, a1 source, a2 destination, a3 blocks, a4 tweak, a5 decrypt.
 * The tweak lives in a7:a6. */
.globl trfs_aes256_xts
.p2align 2
trfs_aes256_xts:
  ld a6, 0(a4)
  ld a7, 8(a4)
  li t6, 0x87
1:
  beqz a3, 9f
  ld t0, 0(a1)
  ld t1, 8(a1)
  xor t0, t0, a6
  xor t1, t1, a7
  bnez a5, 2f
  trfs_encrypt_state
  j 3f
2:
  trfs_decrypt_state
3:
  xor t0, t0, a6
  xor t1, t1, a7
  sd t0, 0(a2)
  sd t1, 8(a2)
  trfs_next_tweak
  addi a1, a1, 16
  addi a2, a2, 16
  addi a3, a3, -1
  j 1b
9:
  sd a6, 0(a4)
  sd a7, 8(a4)
  trfs_clear_temporaries
  li a6, 0
  li a7, 0
  ret

.section .note.GNU-stack, "", @progbits
#endif
