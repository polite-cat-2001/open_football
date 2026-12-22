#ifndef _HPP_BASE_CIRCULAR_BUFFER
#define _HPP_BASE_CIRCULAR_BUFFER

#include <cstddef>
#include <deque>

namespace blunted {

  template <typename T>
  class CircularBuffer {
    public:
      using iterator = typename std::deque<T>::iterator;
      using const_iterator = typename std::deque<T>::const_iterator;
      using size_type = std::size_t;

      CircularBuffer() : capacity_(0) {}
      explicit CircularBuffer(size_type capacity) : capacity_(capacity) {}

      void push_back(const T &value) {
        if (capacity_ == 0) return;
        if (data_.size() >= capacity_) {
          data_.pop_front();
        }
        data_.push_back(value);
      }

      void push_back(T &&value) {
        if (capacity_ == 0) return;
        if (data_.size() >= capacity_) {
          data_.pop_front();
        }
        data_.push_back(std::move(value));
      }

      void clear() { data_.clear(); }
      bool empty() const { return data_.empty(); }
      size_type size() const { return data_.size(); }
      size_type capacity() const { return capacity_; }

      T &operator[](size_type index) { return data_[index]; }
      const T &operator[](size_type index) const { return data_[index]; }
      T &at(size_type index) { return data_.at(index); }
      const T &at(size_type index) const { return data_.at(index); }
      T &front() { return data_.front(); }
      const T &front() const { return data_.front(); }
      T &back() { return data_.back(); }
      const T &back() const { return data_.back(); }

      iterator begin() { return data_.begin(); }
      iterator end() { return data_.end(); }
      const_iterator begin() const { return data_.begin(); }
      const_iterator end() const { return data_.end(); }

    private:
      size_type capacity_;
      std::deque<T> data_;
  };

}

#endif
