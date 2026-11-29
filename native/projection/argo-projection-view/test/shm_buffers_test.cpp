#include "../src/shm_buffers.h"

#include <algorithm>
#include <cassert>
#include <cstdarg>
#include <vector>
#include <sys/eventfd.h>

namespace {
std::array<int, 2> granted{-1, -1}, signals{-1, -1};
std::vector<unsigned> submitted;
std::vector<std::uint64_t> syncs;
}

#if IHS_SHARED_ABI_MINOR >= 19
extern "C" std::size_t ihs_pv_grant_shm_slots(IhsPlatformView*, int* fds,
                                              std::size_t capacity, std::size_t* stride) {
  assert(capacity >= granted.size());
  std::copy(granted.begin(), granted.end(), fds);
  *stride = 8;
  return granted.size();
}
#else
extern "C" int ihs_pv_grant_shm_fd(IhsPlatformView*, std::size_t* stride) {
  *stride = 8;
  return granted[0];
}
#endif

// memfd stands in for a host-granted DMA-BUF. Check the exact CPU ownership
// boundaries without opening a render node or requiring a real compositor.
extern "C" int __wrap_ioctl(int, unsigned long request, ...) {
  assert(request == DMA_BUF_IOCTL_SYNC);
  va_list args;
  va_start(args, request);
  syncs.push_back(va_arg(args, dma_buf_sync*)->flags);
  va_end(args);
  return 0;
}

extern "C" int ihs_pv_submit(IhsPlatformView*, const IhsFrame* frame, int acquire, int* release) {
  assert(acquire == -1 && frame->struct_size == sizeof(*frame));
  assert(frame->width == 2 && frame->height == 2 && frame->plane_stride[0] == 8);
  const auto index = frame->buffer_id;
  assert(index < granted.size() && frame->plane_count == 1);
  assert(frame->plane_fd[0] != granted[index]);
  std::array<std::uint32_t, 4> pixels{};
  assert(pread(frame->plane_fd[0], pixels.data(), sizeof(pixels), 0) == sizeof(pixels));
  assert((pixels == std::array<std::uint32_t, 4>{1, 3, 1, 3}));
  close(frame->plane_fd[0]);
  if (signals[index] >= 0) close(signals[index]);
  signals[index] = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  *release = dup(signals[index]);
  assert(*release >= 0);
  submitted.push_back(index);
  return IHS_PV_OK;
}

int main() {
  for (auto& fd : granted) {
    fd = memfd_create("argo-shm-test", MFD_CLOEXEC);
    assert(fd >= 0 && ftruncate(fd, 24) == 0);
  }
  argo::projection::ShmBuffers buffers;
  assert(buffers.Map(nullptr, 1.5, 2));
  IhsFrame frame{};
  frame.struct_size = sizeof(frame);
  const std::array<std::uint32_t, 4> source{1, 2, 3, 4};
  auto submit = [&] {
    return buffers.Submit(nullptr, frame, reinterpret_cast<const std::uint8_t*>(source.data()),
                          sizeof(source), 4, 1);
  };
  assert(submit() == IHS_PV_OK);
#if IHS_SHARED_ABI_MINOR >= 19
  assert(submit() == IHS_PV_OK);
  assert((submitted == std::vector<unsigned>{0, 1}));
  assert((syncs == std::vector<std::uint64_t>{
      DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE,
      DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE, DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE}));
#endif
  assert(submit() == IHS_PV_ERR_UNSUPPORTED);
  assert(eventfd_write(signals[0], 1) == 0);
  assert(submit() == IHS_PV_OK && submitted.back() == 0);
  buffers.Reset();
  assert(submit() == IHS_PV_ERR_UNSUPPORTED);
  for (int fd : signals) if (fd >= 0) close(fd);
  for (int fd : granted) assert(close(fd) == 0);
}
