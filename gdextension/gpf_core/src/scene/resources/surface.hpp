#ifndef _HPP_RESOURCES_SURFACE
#define _HPP_RESOURCES_SURFACE

#include "types/resource.hpp"

namespace blunted {

  class Surface {

    public:
      Surface() = default;
      virtual ~Surface() = default;
      Surface(const Surface &) = default;

      void Resize(int, int) {}
      void GetSize(int &x, int &y) { x = 0; y = 0; }
      void SetAlpha(float) {}

  };

}

#endif
