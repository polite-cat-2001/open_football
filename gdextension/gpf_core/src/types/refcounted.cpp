// written by bastiaan konings schuiling 2008 - 2014
// this work is public domain. the code is undocumented, scruffy, untested, and should generally not be used for anything important.
// i do not offer support, so don't ask. to be used for inspiration :)

#include "refcounted.hpp"

namespace blunted {

  RefCounted::RefCounted() : refCount(0) {
  }

  RefCounted::~RefCounted() {
  }

  RefCounted::RefCounted(const RefCounted &src) : refCount(0) {
    (void)src;
  }

  RefCounted& RefCounted::operator=(const RefCounted &src) {
    (void)src;
    return *this;
  }

  unsigned long RefCounted::GetRefCount() {
    return static_cast<unsigned long>(refCount.load(std::memory_order_relaxed));
  }

  void intrusive_ptr_add_ref(RefCounted *p) {
    assert(p);
    p->refCount.fetch_add(1, std::memory_order_relaxed);
  }

  void intrusive_ptr_release(RefCounted *p) {
    assert(p);
    if (p->refCount.fetch_sub(1, std::memory_order_acq_rel) == 1) {
      delete p;
    }
  }

}
