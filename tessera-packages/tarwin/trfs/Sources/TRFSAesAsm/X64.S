/*
 * AES-256 and XTS with AES-NI. See include/TRFSAesAsm.h. Empty on other
 * architectures. Registers that held key or data are cleared on return.
 */
#if defined(__x86_64__)
#ifdef __APPLE__
#define SYM(name) _##name
#else
#define SYM(name) name
#endif
.intel_syntax noprefix
.text

.globl SYM(trfs_aes_instructions_probe)
.p2align 4
SYM(trfs_aes_instructions_probe):
  endbr64
  push rbx
  mov eax, 1
  xor ecx, ecx
  cpuid
  xor eax, eax
  bt ecx, 25
  setc al
  pop rbx
  ret

.globl SYM(trfs_aes_sub_word)
.p2align 4
SYM(trfs_aes_sub_word):
  endbr64
  movd xmm0, edi
  pshufd xmm0, xmm0, 0
  aeskeygenassist xmm0, xmm0, 0
  movd eax, xmm0
  pxor xmm0, xmm0
  ret

.globl SYM(trfs_aes256_inverse_schedule)
.p2align 4
SYM(trfs_aes256_inverse_schedule):
  endbr64
  movdqu xmm0, [rdi]
  movdqu [rsi], xmm0
  movdqu xmm0, [rdi + 224]
  movdqu [rsi + 224], xmm0
.irp o, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208
  movdqu xmm0, [rdi + \o]
  aesimc xmm0, xmm0
  movdqu [rsi + \o], xmm0
.endr
  pxor xmm0, xmm0
  ret

.globl SYM(trfs_aes256_encrypt_block)
.p2align 4
SYM(trfs_aes256_encrypt_block):
  endbr64
  movdqu xmm0, [rsi]
  movdqu xmm1, [rdi]
  pxor xmm0, xmm1
.irp o, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208
  movdqu xmm1, [rdi + \o]
  aesenc xmm0, xmm1
.endr
  movdqu xmm1, [rdi + 224]
  aesenclast xmm0, xmm1
  movdqu [rsi], xmm0
  pxor xmm0, xmm0
  pxor xmm1, xmm1
  ret

/* rdi schedule, rsi source, rdx destination, rcx blocks, r8 tweak,
 * r9 decrypt. The tweak lives in r11:r10; four at a time are laid on the
 * stack for the interleaved rounds. */
.globl SYM(trfs_aes256_xts)
.p2align 4
SYM(trfs_aes256_xts):
  endbr64
  sub rsp, 72
  mov r10, [r8]
  mov r11, [r8 + 8]
1:
  cmp rcx, 4
  jb 5f
.irp o, 0, 16, 32, 48
  mov [rsp + \o], r10
  mov [rsp + \o + 8], r11
  mov rax, r11
  sar rax, 63
  and eax, 0x87
  shld r11, r10, 1
  shl r10, 1
  xor r10, rax
.endr
  movdqu xmm0, [rsi]
  movdqu xmm1, [rsi + 16]
  movdqu xmm2, [rsi + 32]
  movdqu xmm3, [rsi + 48]
  movdqa xmm4, [rsp]
  movdqa xmm5, [rsp + 16]
  movdqa xmm6, [rsp + 32]
  movdqa xmm7, [rsp + 48]
  pxor xmm0, xmm4
  pxor xmm1, xmm5
  pxor xmm2, xmm6
  pxor xmm3, xmm7
  test r9, r9
  jnz 2f
  movdqu xmm8, [rdi]
  pxor xmm0, xmm8
  pxor xmm1, xmm8
  pxor xmm2, xmm8
  pxor xmm3, xmm8
.irp o, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208
  movdqu xmm8, [rdi + \o]
  aesenc xmm0, xmm8
  aesenc xmm1, xmm8
  aesenc xmm2, xmm8
  aesenc xmm3, xmm8
.endr
  movdqu xmm8, [rdi + 224]
  aesenclast xmm0, xmm8
  aesenclast xmm1, xmm8
  aesenclast xmm2, xmm8
  aesenclast xmm3, xmm8
  jmp 3f
2:
  movdqu xmm8, [rdi + 224]
  pxor xmm0, xmm8
  pxor xmm1, xmm8
  pxor xmm2, xmm8
  pxor xmm3, xmm8
.irp o, 208, 192, 176, 160, 144, 128, 112, 96, 80, 64, 48, 32, 16
  movdqu xmm8, [rdi + \o]
  aesdec xmm0, xmm8
  aesdec xmm1, xmm8
  aesdec xmm2, xmm8
  aesdec xmm3, xmm8
.endr
  movdqu xmm8, [rdi]
  aesdeclast xmm0, xmm8
  aesdeclast xmm1, xmm8
  aesdeclast xmm2, xmm8
  aesdeclast xmm3, xmm8
3:
  pxor xmm0, xmm4
  pxor xmm1, xmm5
  pxor xmm2, xmm6
  pxor xmm3, xmm7
  movdqu [rdx], xmm0
  movdqu [rdx + 16], xmm1
  movdqu [rdx + 32], xmm2
  movdqu [rdx + 48], xmm3
  add rsi, 64
  add rdx, 64
  sub rcx, 4
  jmp 1b
5:
  test rcx, rcx
  jz 9f
  mov [rsp], r10
  mov [rsp + 8], r11
  mov rax, r11
  sar rax, 63
  and eax, 0x87
  shld r11, r10, 1
  shl r10, 1
  xor r10, rax
  movdqu xmm0, [rsi]
  movdqa xmm4, [rsp]
  pxor xmm0, xmm4
  test r9, r9
  jnz 6f
  movdqu xmm8, [rdi]
  pxor xmm0, xmm8
.irp o, 16, 32, 48, 64, 80, 96, 112, 128, 144, 160, 176, 192, 208
  movdqu xmm8, [rdi + \o]
  aesenc xmm0, xmm8
.endr
  movdqu xmm8, [rdi + 224]
  aesenclast xmm0, xmm8
  jmp 7f
6:
  movdqu xmm8, [rdi + 224]
  pxor xmm0, xmm8
.irp o, 208, 192, 176, 160, 144, 128, 112, 96, 80, 64, 48, 32, 16
  movdqu xmm8, [rdi + \o]
  aesdec xmm0, xmm8
.endr
  movdqu xmm8, [rdi]
  aesdeclast xmm0, xmm8
7:
  pxor xmm0, xmm4
  movdqu [rdx], xmm0
  add rsi, 16
  add rdx, 16
  dec rcx
  jmp 5b
9:
  mov [r8], r10
  mov [r8 + 8], r11
  pxor xmm0, xmm0
  pxor xmm1, xmm1
  pxor xmm2, xmm2
  pxor xmm3, xmm3
  pxor xmm4, xmm4
  pxor xmm5, xmm5
  pxor xmm6, xmm6
  pxor xmm7, xmm7
  pxor xmm8, xmm8
  movdqa [rsp], xmm0
  movdqa [rsp + 16], xmm0
  movdqa [rsp + 32], xmm0
  movdqa [rsp + 48], xmm0
  xor eax, eax
  xor r10d, r10d
  xor r11d, r11d
  add rsp, 72
  ret

#if defined(__ELF__)
.section .note.GNU-stack, "", @progbits
#endif
#endif
