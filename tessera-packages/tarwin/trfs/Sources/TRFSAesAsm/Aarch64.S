/*
 * AES-256 and XTS with the FEAT_AES instructions. See include/TRFSAesAsm.h.
 * Empty on other architectures. Registers that held key or data are cleared
 * on return; v8...v15 are not used.
 */
#if defined(__aarch64__)
#ifdef __APPLE__
#define SYM(name) _##name
#else
#define SYM(name) name
#endif
.arch armv8-a+crypto
.text

.macro trfs_load_schedule
  ld1 {v16.16b, v17.16b, v18.16b, v19.16b}, [x0], #64
  ld1 {v20.16b, v21.16b, v22.16b, v23.16b}, [x0], #64
  ld1 {v24.16b, v25.16b, v26.16b, v27.16b}, [x0], #64
  ld1 {v28.16b, v29.16b, v30.16b}, [x0]
.endm

.macro trfs_clear_schedule
.irp k, v16.16b, v17.16b, v18.16b, v19.16b, v20.16b, v21.16b, v22.16b, v23.16b, v24.16b, v25.16b, v26.16b, v27.16b, v28.16b, v29.16b, v30.16b
  movi \k, #0
.endr
.endm

.macro trfs_take_tweak low, high
  fmov \low, x9
  mov \high, x10
  and x11, x12, x10, asr #63
  extr x10, x10, x9, #63
  eor x9, x11, x9, lsl #1
.endm

.globl SYM(trfs_aes_instructions_probe)
.p2align 2
SYM(trfs_aes_instructions_probe):
  hint #34
#ifdef __APPLE__
  mov x0, #1
#else
  mrs x0, ID_AA64ISAR0_EL1
  ubfx x0, x0, #4, #4
  cmp x0, #0
  cset x0, ne
#endif
  ret

.globl SYM(trfs_aes_sub_word)
.p2align 2
SYM(trfs_aes_sub_word):
  hint #34
  dup v0.4s, w0
  movi v1.16b, #0
  aese v0.16b, v1.16b
  umov w0, v0.s[0]
  movi v0.16b, #0
  ret

.globl SYM(trfs_aes256_inverse_schedule)
.p2align 2
SYM(trfs_aes256_inverse_schedule):
  hint #34
  ld1 {v0.16b}, [x0], #16
  st1 {v0.16b}, [x1], #16
  mov x9, #13
1:
  ld1 {v0.16b}, [x0], #16
  aesimc v0.16b, v0.16b
  st1 {v0.16b}, [x1], #16
  subs x9, x9, #1
  b.ne 1b
  ld1 {v0.16b}, [x0]
  st1 {v0.16b}, [x1]
  movi v0.16b, #0
  ret

.globl SYM(trfs_aes256_encrypt_block)
.p2align 2
SYM(trfs_aes256_encrypt_block):
  hint #34
  trfs_load_schedule
  ld1 {v0.16b}, [x1]
.irp k, v16.16b, v17.16b, v18.16b, v19.16b, v20.16b, v21.16b, v22.16b, v23.16b, v24.16b, v25.16b, v26.16b, v27.16b, v28.16b
  aese v0.16b, \k
  aesmc v0.16b, v0.16b
.endr
  aese v0.16b, v29.16b
  eor v0.16b, v0.16b, v30.16b
  st1 {v0.16b}, [x1]
  movi v0.16b, #0
  trfs_clear_schedule
  ret

/* x0 schedule, x1 source, x2 destination, x3 blocks, x4 tweak, x5 decrypt.
 * The tweak lives in x10:x9. */
.globl SYM(trfs_aes256_xts)
.p2align 2
SYM(trfs_aes256_xts):
  hint #34
  trfs_load_schedule
  ldp x9, x10, [x4]
  mov x12, #0x87
1:
  cmp x3, #4
  b.lo 5f
  trfs_take_tweak d4, v4.d[1]
  trfs_take_tweak d5, v5.d[1]
  trfs_take_tweak d6, v6.d[1]
  trfs_take_tweak d7, v7.d[1]
  ld1 {v0.16b, v1.16b, v2.16b, v3.16b}, [x1], #64
  eor v0.16b, v0.16b, v4.16b
  eor v1.16b, v1.16b, v5.16b
  eor v2.16b, v2.16b, v6.16b
  eor v3.16b, v3.16b, v7.16b
  cbnz x5, 2f
.irp k, v16.16b, v17.16b, v18.16b, v19.16b, v20.16b, v21.16b, v22.16b, v23.16b, v24.16b, v25.16b, v26.16b, v27.16b, v28.16b
  aese v0.16b, \k
  aesmc v0.16b, v0.16b
  aese v1.16b, \k
  aesmc v1.16b, v1.16b
  aese v2.16b, \k
  aesmc v2.16b, v2.16b
  aese v3.16b, \k
  aesmc v3.16b, v3.16b
.endr
  aese v0.16b, v29.16b
  aese v1.16b, v29.16b
  aese v2.16b, v29.16b
  aese v3.16b, v29.16b
  eor v0.16b, v0.16b, v30.16b
  eor v1.16b, v1.16b, v30.16b
  eor v2.16b, v2.16b, v30.16b
  eor v3.16b, v3.16b, v30.16b
  b 3f
2:
.irp k, v30.16b, v29.16b, v28.16b, v27.16b, v26.16b, v25.16b, v24.16b, v23.16b, v22.16b, v21.16b, v20.16b, v19.16b, v18.16b
  aesd v0.16b, \k
  aesimc v0.16b, v0.16b
  aesd v1.16b, \k
  aesimc v1.16b, v1.16b
  aesd v2.16b, \k
  aesimc v2.16b, v2.16b
  aesd v3.16b, \k
  aesimc v3.16b, v3.16b
.endr
  aesd v0.16b, v17.16b
  aesd v1.16b, v17.16b
  aesd v2.16b, v17.16b
  aesd v3.16b, v17.16b
  eor v0.16b, v0.16b, v16.16b
  eor v1.16b, v1.16b, v16.16b
  eor v2.16b, v2.16b, v16.16b
  eor v3.16b, v3.16b, v16.16b
3:
  eor v0.16b, v0.16b, v4.16b
  eor v1.16b, v1.16b, v5.16b
  eor v2.16b, v2.16b, v6.16b
  eor v3.16b, v3.16b, v7.16b
  st1 {v0.16b, v1.16b, v2.16b, v3.16b}, [x2], #64
  sub x3, x3, #4
  b 1b
5:
  cbz x3, 9f
  trfs_take_tweak d4, v4.d[1]
  ld1 {v0.16b}, [x1], #16
  eor v0.16b, v0.16b, v4.16b
  cbnz x5, 6f
.irp k, v16.16b, v17.16b, v18.16b, v19.16b, v20.16b, v21.16b, v22.16b, v23.16b, v24.16b, v25.16b, v26.16b, v27.16b, v28.16b
  aese v0.16b, \k
  aesmc v0.16b, v0.16b
.endr
  aese v0.16b, v29.16b
  eor v0.16b, v0.16b, v30.16b
  b 7f
6:
.irp k, v30.16b, v29.16b, v28.16b, v27.16b, v26.16b, v25.16b, v24.16b, v23.16b, v22.16b, v21.16b, v20.16b, v19.16b, v18.16b
  aesd v0.16b, \k
  aesimc v0.16b, v0.16b
.endr
  aesd v0.16b, v17.16b
  eor v0.16b, v0.16b, v16.16b
7:
  eor v0.16b, v0.16b, v4.16b
  st1 {v0.16b}, [x2], #16
  sub x3, x3, #1
  b 5b
9:
  stp x9, x10, [x4]
.irp k, v0.16b, v1.16b, v2.16b, v3.16b, v4.16b, v5.16b, v6.16b, v7.16b
  movi \k, #0
.endr
  trfs_clear_schedule
  mov x9, #0
  mov x10, #0
  mov x11, #0
  ret

#if defined(__ELF__)
.section .note.GNU-stack, "", %progbits
#endif
#endif
