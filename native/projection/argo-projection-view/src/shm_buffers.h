#pragma once

#include <ihs/ihs_version.h>
#include <ihs/platform_view.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <array>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>

namespace argo::projection {

// Each mapping belongs to one grant. A worker can still have the old grant
// while the platform thread enters Resize, so keep our own copies of its fds.
class ShmBuffers {
 public:
  ShmBuffers() = default;
  ShmBuffers(const ShmBuffers&) = delete;
  ShmBuffers& operator=(const ShmBuffers&) = delete;
  ~ShmBuffers() { Reset(); }

  void Reset() {
    for (auto& slot : slots_) {
      if (slot.pixels != MAP_FAILED) munmap(slot.pixels, size_);
      if (slot.fd >= 0) close(slot.fd);
      if (slot.release >= 0) close(slot.release);
      slot = {};
    }
    stride_ = size_ = count_ = next_ = 0;
  }

  bool Map(IhsPlatformView* view, double width, double height) {
    Reset();
    // Match IhsPluginView::Pixels when the logical extent is fractional.
    if (!(width > 0 && width <= 16384 && height > 0 && height <= 16384)) return false;
    width_ = static_cast<std::uint32_t>(std::ceil(width));
    height_ = static_cast<std::uint32_t>(std::ceil(height));
    std::array<int, 2> fds{-1, -1};
#if IHS_SHARED_ABI_MINOR >= 19
    count_ = ihs_pv_grant_shm_slots(view, fds.data(), fds.size(), &stride_);
    const auto rows = height_ + 1;  // The host reserves a guard row for samplers.
#else
    fds[0] = ihs_pv_grant_shm_fd(view, &stride_);
    count_ = fds[0] >= 0 ? 1 : 0;
    const auto rows = height_;
#endif
    if (count_ == 0 || count_ > fds.size() || stride_ < width_ * 4 ||
        stride_ > std::numeric_limits<std::uint32_t>::max() ||
        stride_ > std::numeric_limits<std::size_t>::max() / rows) {
      Reset();
      return false;
    }
    size_ = stride_ * rows;
    for (std::size_t i = 0; i < count_; ++i) {
      auto& slot = slots_[i];
      slot.fd = fcntl(fds[i], F_DUPFD_CLOEXEC, 0);
      if (slot.fd >= 0) {
        slot.pixels = mmap(nullptr, size_, PROT_READ | PROT_WRITE, MAP_SHARED, slot.fd, 0);
      }
      if (slot.pixels == MAP_FAILED) {
        Reset();
        return false;
      }
    }
    return true;
  }

  int Submit(IhsPlatformView* view, IhsFrame& frame, const std::uint8_t* pixels,
             std::size_t stride, std::uint32_t width, std::uint32_t height) {
    if (!width || !height || stride < static_cast<std::size_t>(width) * 4) {
      return IHS_PV_ERR_INVALID;
    }
    for (std::size_t i = 0; i < count_; ++i) {
      const auto index = (next_ + i) % count_;
      auto& slot = slots_[index];
      if (!slot.Ready()) continue;
      if (!slot.Sync(DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE)) return IHS_PV_ERR_INVALID;
      for (std::uint32_t y = 0; y < height_; ++y) {
        auto* dst = static_cast<std::uint8_t*>(slot.pixels) + y * stride_;
        const auto* src = pixels + (std::uint64_t{y} * height / height_) * stride;
        if (width == width_) {
          std::memcpy(dst, src, static_cast<std::size_t>(width) * 4);
        } else {
          for (std::uint32_t x = 0; x < width_; ++x) {
            std::memcpy(dst + x * 4, src + (std::uint64_t{x} * width / width_) * 4, 4);
          }
        }
      }
      if (!slot.Sync(DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE)) return IHS_PV_ERR_INVALID;
      frame.width = width_;
      frame.height = height_;
      frame.plane_count = 1;
      frame.plane_stride[0] = static_cast<std::uint32_t>(stride_);
      frame.buffer_id = static_cast<std::uint32_t>(index);
      // IHS consumes this fd, including on a rejected valid-sized frame.
      frame.plane_fd[0] = fcntl(slot.fd, F_DUPFD_CLOEXEC, 0);
      if (frame.plane_fd[0] < 0) return IHS_PV_ERR_INVALID;
      next_ = (index + 1) % count_;
      const int result = ihs_pv_submit(view, &frame, -1, &slot.release);
#if IHS_SHARED_ABI_MINOR >= 19
      // A successful ref-counted grant always returns a release fence. If the
      // host violates that contract, quarantine the slot until renegotiation.
      if (result == IHS_PV_OK && slot.release < 0) {
        slot.quarantined = true;
        return IHS_PV_ERR_INVALID;
      }
#endif
      return result;
    }
    // The compositor still owns both slots, or a resize revoked the grant.
    return IHS_PV_ERR_UNSUPPORTED;
  }

 private:
  struct Slot {
    int fd = -1;
    int release = -1;
    void* pixels = MAP_FAILED;
    bool quarantined = false;

    bool Ready() {
      if (quarantined) return false;
      if (release < 0) return true;
      pollfd pfd{release, POLLIN, 0};
      if (poll(&pfd, 1, 0) != 1 || pfd.revents != POLLIN) return false;
      close(release);
      release = -1;
      return true;
    }

    bool Sync(std::uint64_t flags) const {
#if IHS_SHARED_ABI_MINOR >= 19
      dma_buf_sync sync{flags};
      int result;
      do {
        result = ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync);
      } while (result < 0 && (errno == EINTR || errno == EAGAIN));
      return result == 0;
#else
      (void)flags;  // Older hosts expose a single shared-memory mapping.
      return true;
#endif
    }
  };

  std::array<Slot, 2> slots_{};
  std::size_t count_ = 0, next_ = 0, size_ = 0, stride_ = 0;
  std::uint32_t width_ = 0, height_ = 0;
};

}  // namespace argo::projection
