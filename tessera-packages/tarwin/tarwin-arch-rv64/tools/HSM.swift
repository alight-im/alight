// BASE machine identity/probe_extension and HSM hart_get_status/start/stop.
// Never interpret sbiret.value if sbiret.error is nonzero. Successful
// hart_stop cannot return.
print("""
.text
.global tarwin_sbi_model_identity
tarwin_sbi_model_identity:
  beqz a0, 1f
  andi t0, a0, 7
  bnez t0, 1f
  addi sp, sp, -48
  sd s0, 0(sp)
  sd s1, 8(sp)
  sd s2, 16(sp)
  sd s3, 24(sp)
  mv s0, a0
  li a7, 16
  li a6, 4
  ecall
  bnez a0, 2f
  mv s1, a1
  li a7, 16
  li a6, 5
  ecall
  bnez a0, 2f
  mv s2, a1
  li a7, 16
  li a6, 6
  ecall
  bnez a0, 2f
  mv s3, a1
  sd s1, 0(s0)
  sd s2, 8(s0)
  sd s3, 16(s0)
  li a0, 1
  j 3f
2: li a0, 0
3: ld s0, 0(sp)
  ld s1, 8(sp)
  ld s2, 16(sp)
  ld s3, 24(sp)
  addi sp, sp, 48
  ret
1: li a0, 0
  ret
.global tarwin_sbi_hsm_present
tarwin_sbi_hsm_present:
  li a0, 0x48534d
  li a7, 16
  li a6, 3
  ecall
  seqz a0, a0
  snez a1, a1
  and a0, a0, a1
  ret
.global tarwin_sbi_hsm_status
tarwin_sbi_hsm_status:
  li a7, 0x48534d
  li a6, 2
  ecall
  bnez a0, 1f
  mv a0, a1
  ret
1: li a0, -1
  ret
.global tarwin_sbi_hsm_start
tarwin_sbi_hsm_start:
  fence rw, rw
  li a7, 0x48534d
  li a6, 0
  ecall
  ret
.global tarwin_sbi_hsm_stop
tarwin_sbi_hsm_stop:
  fence rw, rw
  li a7, 0x48534d
  li a6, 1
  ecall
  ret
""")
