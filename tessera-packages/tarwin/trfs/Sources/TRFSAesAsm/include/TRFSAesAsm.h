/*
 * AES-256 with the CPU's AES instructions (Tarwin section 20.3 item 2).
 * Implemented in X64.S (AES-NI), Aarch64.S (FEAT_AES) and Rv64.S (Zkne and
 * Zknd). A schedule is 15 round keys of 16 bytes; round r starts at byte
 * 16 * r. Callers hold the section 12.10 kernel floating-point bracket on
 * x64 and aarch64; the rv64 routines use integer registers only.
 */
#ifndef TRFS_AES_ASM_H
#define TRFS_AES_ASM_H
#include <stddef.h>
#include <stdint.h>

/* 1 when the processor reports the instructions. x64: CPUID. aarch64:
 * ID_AA64ISAR0_EL1. rv64 has no register to ask and always answers 0; the
 * port reads the ISA string. */
uint64_t trfs_aes_instructions_probe(void);
/* SubWord of the AES key expansion. */
uint32_t trfs_aes_sub_word(uint32_t word);
/* Round keys 1...13 through InvMixColumns, 0 and 14 copied. */
void trfs_aes256_inverse_schedule(const uint8_t *encryption, uint8_t *decryption);
/* Encrypt one block in place. */
void trfs_aes256_encrypt_block(const uint8_t *encryption, uint8_t *block);
/* XTS over whole blocks. `tweak` holds the encrypted tweak of the first
 * block and is left at the tweak after the last. `schedule` is the
 * encryption schedule, or the inverse schedule when `decrypt` is nonzero.
 * `source` and `destination` are equal or disjoint, 8-byte aligned on rv64. */
void trfs_aes256_xts(const uint8_t *schedule, const uint8_t *source, uint8_t *destination,
                     size_t blocks, uint8_t *tweak, size_t decrypt);
#endif
