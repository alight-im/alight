#include "XrefCrypto.h"

#if defined(__APPLE__)
#include <CommonCrypto/CommonCrypto.h>
#else
#include <openssl/evp.h>
#include <openssl/sha.h>
#endif

int xref_aes256_crypt_block(int decrypt, const uint8_t key[32], const uint8_t input[16], uint8_t output[16]) {
#if defined(__APPLE__)
  size_t moved = 0;
  CCCryptorStatus status = CCCrypt(
    decrypt ? kCCDecrypt : kCCEncrypt, kCCAlgorithmAES, kCCOptionECBMode,
    key, 32, NULL, input, 16, output, 16, &moved);
  return status == kCCSuccess && moved == 16;
#else
  EVP_CIPHER_CTX *context = EVP_CIPHER_CTX_new();
  if (context == NULL) { return 0; }
  int produced = 0;
  int final = 0;
  int ok = EVP_CipherInit_ex(context, EVP_aes_256_ecb(), NULL, key, NULL, decrypt ? 0 : 1);
  if (ok) {
    EVP_CIPHER_CTX_set_padding(context, 0);
    ok = EVP_CipherUpdate(context, output, &produced, input, 16);
  }
  if (ok) { ok = EVP_CipherFinal_ex(context, output + produced, &final); }
  EVP_CIPHER_CTX_free(context);
  return ok && produced + final == 16;
#endif
}

int xref_sha256(const uint8_t *input, size_t length, uint8_t output[32]) {
  static const uint8_t empty = 0;
  if (input == NULL) { input = &empty; }
#if defined(__APPLE__)
  CC_SHA256(input, (CC_LONG)length, output);
  return 1;
#else
  return SHA256(input, length, output) != NULL;
#endif
}
