#ifndef _HPP_BASE_SHA1
#define _HPP_BASE_SHA1

#include <cstddef>
#include <string>

namespace blunted {

  // RFC 3174 SHA-1 returning 40 lowercase hex characters.
  std::string Sha1Hex(const void *data, std::size_t size);

}

#endif
