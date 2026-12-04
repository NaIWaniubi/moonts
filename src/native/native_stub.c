#ifdef __cplusplus
extern "C" {
#endif

#include "moonbit.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <errno.h>
#endif

MOONBIT_FFI_EXPORT int32_t moonts_sync_directory(const char *path, int32_t path_length) {
  if (path == NULL || path_length < 0) return 1;
  char *copy = (char *)malloc((size_t)path_length + 1);
  if (copy == NULL) return 1;
  memcpy(copy, path, (size_t)path_length);
  copy[path_length] = '\0';
  int32_t result = 1;
#ifdef _WIN32
  int needed = MultiByteToWideChar(CP_UTF8, 0, copy, path_length, NULL, 0);
  if (needed > 0) {
    wchar_t *wide = (wchar_t *)malloc(((size_t)needed + 1) * sizeof(wchar_t));
    if (wide != NULL) {
      if (MultiByteToWideChar(CP_UTF8, 0, copy, path_length, wide, needed) == needed) {
        wide[needed] = L'\0';
        HANDLE handle = CreateFileW(wide, GENERIC_READ | GENERIC_WRITE,
                                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                    NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (handle != INVALID_HANDLE_VALUE) {
          if (FlushFileBuffers(handle)) result = 0;
          CloseHandle(handle);
        }
      }
      free(wide);
    }
  }
#else
  int flags = O_RDONLY;
#ifdef O_DIRECTORY
  flags |= O_DIRECTORY;
#endif
  int fd = open(copy, flags);
  if (fd >= 0) {
    if (fsync(fd) == 0) result = 0;
    close(fd);
  }
#endif
  free(copy);
  return result;
}

#ifdef __cplusplus
}
#endif
