#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <moonbit.h>

#ifdef _WIN32
#include <process.h>
#include <windows.h>
#include <psapi.h>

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

MOONBIT_FFI_EXPORT
int32_t moond_kill_group(int32_t pid, int32_t sig) {
  return moond_kill(pid, sig);
}

MOONBIT_FFI_EXPORT
int64_t moond_process_rss_bytes(int32_t pid) {
  if (pid <= 0) return 0;
  HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, FALSE, (DWORD)pid);
  if (!h) return 0;
  PROCESS_MEMORY_COUNTERS pmc;
  int64_t rss = 0;
  if (GetProcessMemoryInfo(h, &pmc, sizeof(pmc))) {
    rss = (int64_t)pmc.WorkingSetSize;
  }
  CloseHandle(h);
  return rss;
}

MOONBIT_FFI_EXPORT
int64_t moond_process_cpu_ms(int32_t pid) {
  if (pid <= 0) return 0;
  HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
  if (!h) return 0;
  FILETIME create_t, exit_t, kernel_t, user_t;
  int64_t cpu_ms = 0;
  if (GetProcessTimes(h, &create_t, &exit_t, &kernel_t, &user_t)) {
    ULARGE_INTEGER k, u;
    k.LowPart = kernel_t.dwLowDateTime;
    k.HighPart = kernel_t.dwHighDateTime;
    u.LowPart = user_t.dwLowDateTime;
    u.HighPart = user_t.dwHighDateTime;
    cpu_ms = (int64_t)((k.QuadPart + u.QuadPart) / 10000ULL);
  }
  CloseHandle(h);
  return cpu_ms;
}

MOONBIT_FFI_EXPORT
int32_t moond_platform(void) {
  return 2;
}

#else
#include <signal.h>
#include <unistd.h>
#include <sys/stat.h>

#if defined(__APPLE__)
#include <libproc.h>
#include <mach/mach_time.h>
#endif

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

MOONBIT_FFI_EXPORT
int32_t moond_kill_group(int32_t pid, int32_t sig) {
  if (pid <= 0) return -1;
  pid_t pgid = getpgid((pid_t)pid);
  pid_t self_pgid = getpgrp();
  if (pgid > 0 && pgid == (pid_t)pid && pgid != self_pgid) {
    return (int32_t)kill(-pgid, (int)sig);
  }
  return (int32_t)kill((pid_t)pid, (int)sig);
}

#if defined(__APPLE__)
static int32_t cached_taskinfo_pid = -1;
static uint64_t cached_taskinfo_ns = 0;
static struct proc_taskinfo cached_taskinfo;
static mach_timebase_info_data_t cached_tb = {0, 0};

static int fetch_apple_taskinfo(int32_t pid, struct proc_taskinfo *out) {
  if (cached_tb.denom == 0) {
    if (mach_timebase_info(&cached_tb) != KERN_SUCCESS || cached_tb.denom == 0) {
      return 0;
    }
  }
  uint64_t ticks = mach_absolute_time();
  uint64_t now_ns = (ticks / cached_tb.denom) * cached_tb.numer +
                    ((ticks % cached_tb.denom) * cached_tb.numer) / cached_tb.denom;
  if (pid == cached_taskinfo_pid && now_ns >= cached_taskinfo_ns &&
      (now_ns - cached_taskinfo_ns) < 50000000ULL) {
    *out = cached_taskinfo;
    return 1;
  }
  struct proc_taskinfo info;
  int ret = proc_pidinfo((int)pid, PROC_PIDTASKINFO, 0, &info, (int)sizeof(info));
  if (ret == (int)sizeof(info)) {
    cached_taskinfo_pid = pid;
    cached_taskinfo_ns = now_ns;
    cached_taskinfo = info;
    *out = info;
    return 1;
  }
  return 0;
}
#endif

MOONBIT_FFI_EXPORT
int64_t moond_process_rss_bytes(int32_t pid) {
  if (pid <= 0) return 0;
#if defined(__APPLE__)
  struct proc_taskinfo info;
  if (fetch_apple_taskinfo(pid, &info)) {
    return (int64_t)info.pti_resident_size;
  }
  return 0;
#elif defined(__linux__)
  char path[64];
  snprintf(path, sizeof(path), "/proc/%d/statm", (int)pid);
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  long size_pages = 0;
  long rss_pages = 0;
  int matched = fscanf(f, "%ld %ld", &size_pages, &rss_pages);
  fclose(f);
  if (matched == 2 && rss_pages > 0) {
    long page_size = sysconf(_SC_PAGESIZE);
    if (page_size > 0) {
      return (int64_t)rss_pages * (int64_t)page_size;
    }
  }
  return 0;
#else
  (void)pid;
  return 0;
#endif
}

MOONBIT_FFI_EXPORT
int64_t moond_process_cpu_ms(int32_t pid) {
  if (pid <= 0) return 0;
#if defined(__APPLE__)
  struct proc_taskinfo info;
  if (fetch_apple_taskinfo(pid, &info) && cached_tb.denom > 0) {
    uint64_t total_ticks = info.pti_total_user + info.pti_total_system;
    uint64_t ns = (total_ticks / cached_tb.denom) * cached_tb.numer +
                  ((total_ticks % cached_tb.denom) * cached_tb.numer) / cached_tb.denom;
    return (int64_t)(ns / 1000000ULL);
  }
  return 0;
#elif defined(__linux__)
  char path[64];
  snprintf(path, sizeof(path), "/proc/%d/stat", (int)pid);
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  char buf[2048];
  size_t n = fread(buf, 1, sizeof(buf) - 1, f);
  fclose(f);
  if (n == 0) return 0;
  buf[n] = '\0';
  char *rparen = strrchr(buf, ')');
  if (!rparen) return 0;
  char *p = rparen + 1;
  unsigned long long utime = 0;
  unsigned long long stime = 0;
  int field = 3;
  while (*p) {
    while (*p == ' ') p++;
    if (!*p) break;
    if (field == 14) {
      sscanf(p, "%llu", &utime);
    } else if (field == 15) {
      sscanf(p, "%llu", &stime);
      break;
    }
    while (*p && *p != ' ') p++;
    field++;
  }
  long clk = sysconf(_SC_CLK_TCK);
  if (clk > 0) {
    return (int64_t)(((utime + stime) * 1000ULL) / (unsigned long long)clk);
  }
  return 0;
#else
  (void)pid;
  return 0;
#endif
}

MOONBIT_FFI_EXPORT
int32_t moond_platform(void) {
#if defined(__APPLE__)
  return 1;
#else
  return 0;
#endif
}

#endif

MOONBIT_FFI_EXPORT
int32_t moond_local_time_part(int32_t kind) {
  time_t now = time(NULL);
  struct tm t;
#ifdef _WIN32
  localtime_s(&t, &now);
#else
  localtime_r(&now, &t);
#endif
  switch (kind) {
    case 0: return (int32_t)(t.tm_year + 1900);
    case 1: return (int32_t)(t.tm_mon + 1);
    case 2: return (int32_t)t.tm_mday;
    case 3: return (int32_t)t.tm_hour;
    case 4: return (int32_t)t.tm_min;
    case 5: return (int32_t)t.tm_sec;
    case 6: return (int32_t)t.tm_wday;
    default: return 0;
  }
}

MOONBIT_FFI_EXPORT
int64_t moond_local_time_packed(void) {
  time_t now = time(NULL);
  struct tm t;
#ifdef _WIN32
  localtime_s(&t, &now);
#else
  localtime_r(&now, &t);
#endif
  uint64_t year = (uint64_t)(t.tm_year + 1900) & 0xFFFFULL;
  uint64_t mon = (uint64_t)(t.tm_mon + 1) & 0xFULL;
  uint64_t day = (uint64_t)t.tm_mday & 0x1FULL;
  uint64_t hour = (uint64_t)t.tm_hour & 0x1FULL;
  uint64_t min = (uint64_t)t.tm_min & 0x3FULL;
  uint64_t sec = (uint64_t)t.tm_sec & 0x3FULL;
  uint64_t wday = (uint64_t)t.tm_wday & 0x7ULL;
  uint64_t packed = (year << 29) | (mon << 25) | (day << 20) |
                    (hour << 15) | (min << 9) | (sec << 3) | wday;
  return (int64_t)packed;
}

MOONBIT_FFI_EXPORT
int64_t moond_unix_seconds(void) {
  return (int64_t)time(NULL);
}
