#ifndef XREF_CRYPTO_H
#define XREF_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

int xref_aes256_crypt_block(int decrypt, const uint8_t key[32], const uint8_t input[16], uint8_t output[16]);
int xref_sha256(const uint8_t *input, size_t length, uint8_t output[32]);

#endif
