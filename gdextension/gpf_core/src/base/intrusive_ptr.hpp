#ifndef _HPP_BASE_INTRUSIVE_PTR
#define _HPP_BASE_INTRUSIVE_PTR

#include <cstddef>
#include <functional>
#include <type_traits>
#include <utility>

namespace blunted {

  template <typename T>
  class IntrusivePtr {
    public:
      using element_type = T;

      IntrusivePtr() noexcept : px(nullptr) {}

      IntrusivePtr(T *p, bool add_ref = true) : px(p) {
        if (px != nullptr && add_ref) {
          intrusive_ptr_add_ref(px);
        }
      }

      template <typename U, typename = typename std::enable_if<std::is_convertible<U*, T*>::value>::type>
      IntrusivePtr(const IntrusivePtr<U> &rhs) : px(rhs.get()) {
        if (px != nullptr) {
          intrusive_ptr_add_ref(px);
        }
      }

      IntrusivePtr(const IntrusivePtr &rhs) : px(rhs.px) {
        if (px != nullptr) {
          intrusive_ptr_add_ref(px);
        }
      }

      IntrusivePtr(IntrusivePtr &&rhs) noexcept : px(rhs.px) {
        rhs.px = nullptr;
      }

      template <typename U, typename = typename std::enable_if<std::is_convertible<U*, T*>::value>::type>
      IntrusivePtr(IntrusivePtr<U> &&rhs) noexcept : px(rhs.detach()) {}

      ~IntrusivePtr() {
        if (px != nullptr) {
          intrusive_ptr_release(px);
        }
      }

      IntrusivePtr &operator=(const IntrusivePtr &rhs) {
        IntrusivePtr(rhs).swap(*this);
        return *this;
      }

      template <typename U, typename = typename std::enable_if<std::is_convertible<U*, T*>::value>::type>
      IntrusivePtr &operator=(const IntrusivePtr<U> &rhs) {
        IntrusivePtr(rhs).swap(*this);
        return *this;
      }

      IntrusivePtr &operator=(IntrusivePtr &&rhs) noexcept {
        IntrusivePtr(std::move(rhs)).swap(*this);
        return *this;
      }

      IntrusivePtr &operator=(T *rhs) {
        IntrusivePtr(rhs).swap(*this);
        return *this;
      }

      void reset() noexcept {
        IntrusivePtr().swap(*this);
      }

      void reset(T *rhs, bool add_ref = true) {
        IntrusivePtr(rhs, add_ref).swap(*this);
      }

      T *get() const noexcept { return px; }

      T *detach() noexcept {
        T *ret = px;
        px = nullptr;
        return ret;
      }

      T &operator*() const noexcept { return *px; }
      T *operator->() const noexcept { return px; }

      explicit operator bool() const noexcept { return px != nullptr; }
      bool operator!() const noexcept { return px == nullptr; }

      void swap(IntrusivePtr &rhs) noexcept {
        T *tmp = px;
        px = rhs.px;
        rhs.px = tmp;
      }

    private:
      T *px;
  };

  template <typename T, typename U>
  inline bool operator==(const IntrusivePtr<T> &a, const IntrusivePtr<U> &b) noexcept {
    return a.get() == b.get();
  }

  template <typename T, typename U>
  inline bool operator!=(const IntrusivePtr<T> &a, const IntrusivePtr<U> &b) noexcept {
    return a.get() != b.get();
  }

  template <typename T, typename U>
  inline bool operator==(const IntrusivePtr<T> &a, U *b) noexcept {
    return a.get() == b;
  }

  template <typename T, typename U>
  inline bool operator!=(const IntrusivePtr<T> &a, U *b) noexcept {
    return a.get() != b;
  }

  template <typename T, typename U>
  inline bool operator==(T *a, const IntrusivePtr<U> &b) noexcept {
    return a == b.get();
  }

  template <typename T, typename U>
  inline bool operator!=(T *a, const IntrusivePtr<U> &b) noexcept {
    return a != b.get();
  }

  template <typename T>
  inline bool operator==(const IntrusivePtr<T> &a, std::nullptr_t) noexcept {
    return a.get() == nullptr;
  }

  template <typename T>
  inline bool operator!=(const IntrusivePtr<T> &a, std::nullptr_t) noexcept {
    return a.get() != nullptr;
  }

  template <typename T>
  inline bool operator==(std::nullptr_t, const IntrusivePtr<T> &b) noexcept {
    return b.get() == nullptr;
  }

  template <typename T>
  inline bool operator!=(std::nullptr_t, const IntrusivePtr<T> &b) noexcept {
    return b.get() != nullptr;
  }

  template <typename T, typename U>
  inline bool operator<(const IntrusivePtr<T> &a, const IntrusivePtr<U> &b) noexcept {
    return std::less<const void*>()(a.get(), b.get());
  }

  template <typename T, typename U>
  inline IntrusivePtr<T> static_pointer_cast(const IntrusivePtr<U> &p) {
    return IntrusivePtr<T>(static_cast<T*>(p.get()));
  }

  template <typename T, typename U>
  inline IntrusivePtr<T> dynamic_pointer_cast(const IntrusivePtr<U> &p) {
    return IntrusivePtr<T>(dynamic_cast<T*>(p.get()));
  }

}

#endif
