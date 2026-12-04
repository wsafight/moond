#include <stdint.h>
#include <moonbit.h>

#ifdef _WIN32
#include <process.h>
#include <windows.h>

MOONBIT_FFI_EXPORT
int32_t moond_getpid(void) {
  return (int32_t)_getpid();
}

MOONBIT_FFI_EXPORT
int32_t moond_setsid(void) {
  return 0;
}

MOONBIT_FFI_EXPORT
int32_t moond_kill(int32_t pid, int32_t sig) {
  HANDLE h = OpenProcess(PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
  if (!h) return -1;
  if (sig == 0) {
    DWORD code = 0;
    BOOL ok = GetExitCodeProcess(h, &code);
    CloseHandle(h);
    return (ok && code == STILL_ACTIVE) ? 0 : -1;
  }
  BOOL ok = TerminateProcess(h, 1);
  CloseHandle(h);
  return ok ? 0 : -1;
}

#else
#include <signal.h>
#include <unistd.h>
#include <sys/stat.h>

MOONBIT_FFI_EXPORT
int32_t moond_getpid(void) {
  return (int32_t)getpid();
}

MOONBIT_FFI_EXPORT
int32_t moond_setsid(void) {
  umask(022);
  return (int32_t)setsid();
}

MOONBIT_FFI_EXPORT
int32_t moond_kill(int32_t pid, int32_t sig) {
  return (int32_t)kill((pid_t)pid, (int)sig);
}

#endif
