#ifndef CAIRN_LZFSE_H
#define CAIRN_LZFSE_H

#include <stddef.h>
#include <stdint.h>

typedef enum {
    cairn_lzfse_decoded,
    cairn_lzfse_needs_output,
    cairn_lzfse_truncated,
    cairn_lzfse_invalid,
    cairn_lzfse_trailing,
    cairn_lzfse_unavailable
} cairn_lzfse_status;

size_t cairn_lzfse_encode(uint8_t *output, size_t output_size,
                         const uint8_t *input, size_t input_size);

cairn_lzfse_status cairn_lzfse_decode(uint8_t *output, size_t output_size,
                                     const uint8_t *input, size_t input_size,
                                     size_t *written);

#endif
