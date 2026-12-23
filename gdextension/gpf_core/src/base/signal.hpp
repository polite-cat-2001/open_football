#ifndef _HPP_BASE_SIGNAL
#define _HPP_BASE_SIGNAL

#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <vector>

namespace blunted {

  namespace detail {
    struct SignalStateBase {
      virtual ~SignalStateBase() = default;
      virtual void disconnect_id(uint64_t id) = 0;
      virtual bool is_connected(uint64_t id) const = 0;
    };
  }

  class Connection {
    public:
      Connection() = default;
      Connection(std::weak_ptr<detail::SignalStateBase> state, uint64_t id)
          : state(std::move(state)), id(id) {}

      void disconnect() {
        if (auto s = state.lock()) {
          s->disconnect_id(id);
        }
        state.reset();
        id = 0;
      }

      bool connected() const {
        if (auto s = state.lock()) {
          return s->is_connected(id);
        }
        return false;
      }

    private:
      std::weak_ptr<detail::SignalStateBase> state;
      uint64_t id = 0;
  };

  template <typename Signature>
  class Signal;

  template <typename... Args>
  class Signal<void(Args...)> {
    public:
      using slot_type = std::function<void(Args...)>;

      Signal() : state(std::make_shared<State>()) {}
      ~Signal() { disconnect_all_slots(); }

      Signal(const Signal &) = delete;
      Signal &operator=(const Signal &) = delete;

      Connection connect(const slot_type &slot) {
        std::lock_guard<std::mutex> lock(state->mutex);
        const uint64_t id = ++state->nextId;
        state->slots.push_back(SlotEntry{id, slot});
        return Connection(state, id);
      }

      void disconnect_all_slots() {
        std::lock_guard<std::mutex> lock(state->mutex);
        state->slots.clear();
      }

      void operator()(Args... args) const {
        std::vector<slot_type> snapshot;
        {
          std::lock_guard<std::mutex> lock(state->mutex);
          snapshot.reserve(state->slots.size());
          for (const auto &entry : state->slots) {
            snapshot.push_back(entry.fn);
          }
        }
        for (const auto &fn : snapshot) {
          if (fn) fn(args...);
        }
      }

    private:
      struct SlotEntry {
        uint64_t id;
        slot_type fn;
      };

      struct State : detail::SignalStateBase {
        mutable std::mutex mutex;
        uint64_t nextId = 0;
        std::vector<SlotEntry> slots;

        void disconnect_id(uint64_t id) override {
          std::lock_guard<std::mutex> lock(mutex);
          for (auto it = slots.begin(); it != slots.end(); ++it) {
            if (it->id == id) {
              slots.erase(it);
              return;
            }
          }
        }

        bool is_connected(uint64_t id) const override {
          std::lock_guard<std::mutex> lock(mutex);
          for (const auto &entry : slots) {
            if (entry.id == id) return true;
          }
          return false;
        }
      };

      std::shared_ptr<State> state;
  };

}

#endif
