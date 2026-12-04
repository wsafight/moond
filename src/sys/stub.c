#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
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

MOONBIT_FFI_EXPORT
int32_t moond_kill_group(int32_t pid, int32_t sig) {
  return moond_kill(pid, sig);
}

MOONBIT_FFI_EXPORT
int64_t moond_process_rss_bytes(int32_t pid) {
  (void)pid;
  return 0;
}

MOONBIT_FFI_EXPORT
int64_t moond_process_cpu_ms(int32_t pid) {
  (void)pid;
  return 0;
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

MOONBIT_FFI_EXPORT
int64_t moond_process_rss_bytes(int32_t pid) {
  if (pid <= 0) return 0;
#if defined(__APPLE__)
  struct proc_taskinfo info;
  int ret = proc_pidinfo((int)pid, PROC_PIDTASKINFO, 0, &info, (int)sizeof(info));
  if (ret == (int)sizeof(info)) {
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
  int ret = proc_pidinfo((int)pid, PROC_PIDTASKINFO, 0, &info, (int)sizeof(info));
  if (ret == (int)sizeof(info)) {
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) == KERN_SUCCESS && tb.denom > 0) {
      uint64_t total_ticks = info.pti_total_user + info.pti_total_system;
      uint64_t ns = (total_ticks / tb.denom) * tb.numer +
                    ((total_ticks % tb.denom) * tb.numer) / tb.denom;
      return (int64_t)(ns / 1000000ULL);
    }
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
int64_t moond_unix_seconds(void) {
  return (int64_t)time(NULL);
}
