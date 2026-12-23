#include "base/sha1.hpp"

#include <cstdint>
#include <cstring>

namespace blunted {

namespace {

inline uint32_t rol32(uint32_t value, unsigned int bits) {
  return (value << bits) | (value >> (32u - bits));
}

void process_block(const uint8_t block[64], uint32_t h[5]) {
  uint32_t w[80];
  for (int i = 0; i < 16; ++i) {
    w[i] = (static_cast<uint32_t>(block[i * 4 + 0]) << 24) |
           (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
           (static_cast<uint32_t>(block[i * 4 + 2]) << 8) |
           (static_cast<uint32_t>(block[i * 4 + 3]));
  }
  for (int i = 16; i < 80; ++i) {
    w[i] = rol32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
  }

  uint32_t a = h[0];
  uint32_t b = h[1];
  uint32_t c = h[2];
  uint32_t d = h[3];
  uint32_t e = h[4];

  for (int i = 0; i < 80; ++i) {
    uint32_t f = 0;
    uint32_t k = 0;
    if (i < 20) {
      f = (b & c) | ((~b) & d);
      k = 0x5A827999u;
    } else if (i < 40) {
      f = b ^ c ^ d;
      k = 0x6ED9EBA1u;
    } else if (i < 60) {
      f = (b & c) | (b & d) | (c & d);
      k = 0x8F1BBCDCu;
    } else {
      f = b ^ c ^ d;
      k = 0xCA62C1D6u;
    }
    const uint32_t temp = rol32(a, 5) + f + e + k + w[i];
    e = d;
    d = c;
    c = rol32(b, 30);
    b = a;
    a = temp;
  }

  h[0] += a;
  h[1] += b;
  h[2] += c;
  h[3] += d;
  h[4] += e;
}

} // namespace

std::string Sha1Hex(const void *data, std::size_t size) {
  uint32_t h[5] = {
    0x67452301u,
    0xEFCDAB89u,
    0x98BADCFEu,
    0x10325476u,
    0xC3D2E1F0u
  };

  const uint8_t *bytes = static_cast<const uint8_t *>(data);
  std::size_t offset = 0;
  while (size - offset >= 64) {
    process_block(bytes + offset, h);
    offset += 64;
  }

  uint8_t tail[128];
  std::memset(tail, 0, sizeof(tail));
  const std::size_t rem = size - offset;
  if (rem > 0) {
    std::memcpy(tail, bytes + offset, rem);
  }
  tail[rem] = 0x80u;

  const std::size_t padded_len = (rem < 56) ? 64u : 128u;
  const uint64_t bit_len = static_cast<uint64_t>(size) * 8u;
  for (int i = 0; i < 8; ++i) {
    tail[padded_len - 1 - i] = static_cast<uint8_t>((bit_len >> (i * 8)) & 0xFFu);
  }

  process_block(tail, h);
  if (padded_len == 128u) {
    process_block(tail + 64, h);
  }

  static const char kHex[] = "0123456789abcdef";
  std::string out(40, '0');
  for (int i = 0; i < 5; ++i) {
    for (int j = 0; j < 8; ++j) {
      out[i * 8 + j] = kHex[(h[i] >> ((7 - j) * 4)) & 0xFu];
    }
  }
  return out;
}

}
