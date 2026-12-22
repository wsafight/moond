#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <moonbit.h>

#ifdef _WIN32
#include <process.h>
#include <windows.h>
#include <psapi.h>
#include <tlhelp32.h>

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

static int win_descendant_alive(DWORD parent_pid);

static int win_descendant_alive(DWORD parent_pid) {
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap == INVALID_HANDLE_VALUE) return 0;
  PROCESSENTRY32 pe;
  pe.dwSize = sizeof(pe);
  int alive = 0;
  if (Process32First(snap, &pe)) {
    do {
      if (pe.th32ParentProcessID == parent_pid && pe.th32ProcessID != parent_pid) {
        if (moond_kill((int32_t)pe.th32ProcessID, 0) == 0 ||
            win_descendant_alive(pe.th32ProcessID)) {
          alive = 1;
          break;
        }
      }
    } while (Process32Next(snap, &pe));
  }
  CloseHandle(snap);
  return alive;
}

static int win_process_tree_alive(DWORD root_pid) {
  if (moond_kill((int32_t)root_pid, 0) == 0) return 1;
  return win_descendant_alive(root_pid);
}

static void win_kill_tree(DWORD root_pid) {
  HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snap != INVALID_HANDLE_VALUE) {
    PROCESSENTRY32 pe;
    pe.dwSize = sizeof(pe);
    if (Process32First(snap, &pe)) {
      do {
        if (pe.th32ParentProcessID == root_pid && pe.th32ProcessID != root_pid) {
          win_kill_tree(pe.th32ProcessID);
        }
      } while (Process32Next(snap, &pe));
    }
    CloseHandle(snap);
  }
  HANDLE h = OpenProcess(PROCESS_TERMINATE, FALSE, root_pid);
  if (h) {
    TerminateProcess(h, 1);
    CloseHandle(h);
  }
}

MOONBIT_FFI_EXPORT
int32_t moond_kill_group(int32_t pid, int32_t sig) {
  if (pid <= 0) return -1;
  if (sig == 0) return win_process_tree_alive((DWORD)pid) ? 0 : -1;
  // The root may already have exited while orphaned descendants remain. Their
  // parent PID still identifies the tree, so do not require a live root here.
  if (!win_process_tree_alive((DWORD)pid)) return -1;
  win_kill_tree((DWORD)pid);
  return 0;
}

MOONBIT_FFI_EXPORT
int32_t moond_process_group_alive(int32_t pid) {
  if (pid <= 0) return 0;
  return win_process_tree_alive((DWORD)pid) ? 1 : 0;
}

MOONBIT_FFI_EXPORT
void moond_exec_process(moonbit_bytes_t data, int32_t count) {
  (void)data;
  (void)count;
  ExitProcess(127);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t moond_current_exe_bytes(void) {
  moonbit_bytes_t empty = moonbit_make_bytes_raw(0);
  return empty;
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
  pid_t self_pgid = getpgrp();
  // The group leader may already have exited while a descendant retains the
  // group. Signal the group by its ID even when getpgid(pid) no longer works.
  if ((pid_t)pid != self_pgid && kill(-(pid_t)pid, (int)sig) == 0) {
    return 0;
  }
  return (int32_t)kill((pid_t)pid, (int)sig);
}

MOONBIT_FFI_EXPORT
int32_t moond_process_group_alive(int32_t pid) {
  if (pid <= 0 || (pid_t)pid == getpgrp()) return 0;
  if (kill(-(pid_t)pid, 0) == 0) return 1;
  return 0;
}

MOONBIT_FFI_EXPORT
void moond_exec_process(moonbit_bytes_t data, int32_t count) {
  if (count <= 0) {
    _exit(127);
  }
  char *buffer = (char *)data;
  char **argv = (char **)calloc((size_t)count + 1, sizeof(char *));
  if (argv == NULL) {
    _exit(127);
  }
  size_t offset = 0;
  for (int32_t i = 0; i < count; i++) {
    argv[i] = buffer + offset;
    offset += strlen(buffer + offset) + 1;
  }
  argv[count] = NULL;
  // The launcher is still the direct child here, before exec. Creating its
  // own group makes all descendants manageable without changing the PID.
  (void)setpgid(0, 0);
  execvp(argv[0], argv);
  perror("moond: exec worker");
  free(argv);
  _exit(127);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t moond_current_exe_bytes(void) {
  char path[4096];
  ssize_t len = -1;
#if defined(__APPLE__)
  int ret = proc_pidpath(getpid(), path, sizeof(path));
  if (ret > 0) {
    len = (ssize_t)ret;
  }
#elif defined(__linux__)
  len = readlink("/proc/self/exe", path, sizeof(path) - 1);
  if (len > 0) {
    path[len] = '\0';
  }
#endif
  if (len <= 0) {
    return moonbit_make_bytes_raw(0);
  }
  moonbit_bytes_t result = moonbit_make_bytes_raw((int32_t)len);
  memcpy(result, path, (size_t)len);
  return result;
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

#ifndef _WIN32
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>

static volatile int g_uds_listen_fd = -1;
static volatile int g_uds_running = 0;
static int g_uds_target_port = 0;

typedef struct {
  int client_fd;
  int target_port;
} uds_conn_arg_t;

static void *uds_relay_thread(void *raw) {
  uds_conn_arg_t *arg = (uds_conn_arg_t *)raw;
  int cfd = arg->client_fd;
  int port = arg->target_port;
  free(arg);

  int ufd = socket(AF_INET, SOCK_STREAM, 0);
  if (ufd < 0) {
    close(cfd);
    return NULL;
  }
  struct sockaddr_in addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_port = htons((uint16_t)port);
  addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  if (connect(ufd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    close(ufd);
    close(cfd);
    return NULL;
  }

  struct pollfd fds[2];
  fds[0].fd = cfd;
  fds[0].events = POLLIN;
  fds[1].fd = ufd;
  fds[1].events = POLLIN;
  int c_eof = 0, u_eof = 0;
  char buf[8192];

  while (!c_eof || !u_eof) {
    fds[0].events = c_eof ? 0 : POLLIN;
    fds[1].events = u_eof ? 0 : POLLIN;
    int rc = poll(fds, 2, 15000);
    if (rc <= 0) break;
    if (!c_eof && (fds[0].revents & (POLLIN | POLLHUP | POLLERR))) {
      ssize_t n = recv(cfd, buf, sizeof(buf), 0);
      if (n <= 0) {
        c_eof = 1;
        shutdown(ufd, SHUT_WR);
      } else {
        ssize_t off = 0;
        while (off < n) {
#ifdef MSG_NOSIGNAL
          ssize_t w = send(ufd, buf + off, (size_t)(n - off), MSG_NOSIGNAL);
#else
          ssize_t w = send(ufd, buf + off, (size_t)(n - off), 0);
#endif
          if (w <= 0) { c_eof = 1; u_eof = 1; break; }
          off += w;
        }
      }
    }
    if (!u_eof && (fds[1].revents & (POLLIN | POLLHUP | POLLERR))) {
      ssize_t n = recv(ufd, buf, sizeof(buf), 0);
      if (n <= 0) {
        u_eof = 1;
        shutdown(cfd, SHUT_WR);
      } else {
        ssize_t off = 0;
        while (off < n) {
#ifdef MSG_NOSIGNAL
          ssize_t w = send(cfd, buf + off, (size_t)(n - off), MSG_NOSIGNAL);
#else
          ssize_t w = send(cfd, buf + off, (size_t)(n - off), 0);
#endif
          if (w <= 0) { c_eof = 1; u_eof = 1; break; }
          off += w;
        }
      }
    }
  }
  close(ufd);
  close(cfd);
  return NULL;
}

static void *uds_accept_thread(void *unused) {
  (void)unused;
  while (g_uds_running) {
    int lfd = g_uds_listen_fd;
    if (lfd < 0) break;
    struct pollfd pfd;
    pfd.fd = lfd;
    pfd.events = POLLIN;
    int rc = poll(&pfd, 1, 200);
    if (rc <= 0) continue;
    int cfd = accept(lfd, NULL, NULL);
    if (cfd < 0) continue;
#ifdef SO_NOSIGPIPE
    int one = 1;
    setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    uds_conn_arg_t *arg = (uds_conn_arg_t *)malloc(sizeof(uds_conn_arg_t));
    if (!arg) {
      close(cfd);
      continue;
    }
    arg->client_fd = cfd;
    arg->target_port = g_uds_target_port;
    pthread_t th;
    if (pthread_create(&th, NULL, uds_relay_thread, arg) == 0) {
      pthread_detach(th);
    } else {
      free(arg);
      close(cfd);
    }
  }
  return NULL;
}

MOONBIT_FFI_EXPORT
int32_t moond_uds_start_bridge(const uint8_t *sock_path, int32_t tcp_port) {
  if (!sock_path || tcp_port <= 0) return -1;
  const char *path = (const char *)sock_path;
  if (strlen(path) == 0 || strlen(path) >= sizeof(((struct sockaddr_un *)0)->sun_path)) {
    return -1;
  }
  unlink(path);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return -1;
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    close(fd);
    return -1;
  }
  chmod(path, 0600);
  if (listen(fd, 64) != 0) {
    close(fd);
    unlink(path);
    return -1;
  }
  g_uds_target_port = (int)tcp_port;
  g_uds_listen_fd = fd;
  g_uds_running = 1;
  pthread_t th;
  if (pthread_create(&th, NULL, uds_accept_thread, NULL) != 0) {
    g_uds_running = 0;
    g_uds_listen_fd = -1;
    close(fd);
    unlink(path);
    return -1;
  }
  pthread_detach(th);
  return 0;
}

MOONBIT_FFI_EXPORT
void moond_uds_stop_bridge(const uint8_t *sock_path) {
  g_uds_running = 0;
  int fd = g_uds_listen_fd;
  g_uds_listen_fd = -1;
  if (fd >= 0) {
    shutdown(fd, SHUT_RDWR);
    close(fd);
  }
  if (sock_path && sock_path[0] != '\0') {
    unlink((const char *)sock_path);
  }
}
#else
MOONBIT_FFI_EXPORT
int32_t moond_uds_start_bridge(const uint8_t *sock_path, int32_t tcp_port) {
  (void)sock_path;
  (void)tcp_port;
  return -1;
}

MOONBIT_FFI_EXPORT
void moond_uds_stop_bridge(const uint8_t *sock_path) {
  (void)sock_path;
}
#endif

/* OS-native file watching (macOS kqueue / Linux inotify) */
#if defined(__APPLE__)
#include <fcntl.h>
#include <sys/event.h>
#include <sys/time.h>

#define MOOND_MAX_WATCH_FDS 64
static int g_kq_fd = -1;
static int g_watch_fds[MOOND_MAX_WATCH_FDS];
static int g_watch_fd_count = 0;
static uint64_t g_watch_paths_sig = 0;

static uint64_t hash_cstr(const char *s) {
  uint64_t h = 14695981039346656037ULL;
  while (*s) {
    h ^= (uint8_t)(*s++);
    h *= 1099511628211ULL;
  }
  return h;
}

static void reset_kq_watchers(void) {
  for (int i = 0; i < g_watch_fd_count; i++) {
    if (g_watch_fds[i] >= 0) close(g_watch_fds[i]);
  }
  g_watch_fd_count = 0;
  if (g_kq_fd >= 0) {
    close(g_kq_fd);
    g_kq_fd = -1;
  }
}

MOONBIT_FFI_EXPORT
int32_t moond_watch_poll(const uint8_t *paths_nl) {
  if (!paths_nl || paths_nl[0] == '\0') return -1;
  const char *raw = (const char *)paths_nl;
  uint64_t sig = hash_cstr(raw);
  if (g_kq_fd < 0 || sig != g_watch_paths_sig) {
    reset_kq_watchers();
    g_kq_fd = kqueue();
    if (g_kq_fd < 0) return -1;
    g_watch_paths_sig = sig;
    const char *p = raw;
    while (*p && g_watch_fd_count < MOOND_MAX_WATCH_FDS) {
      const char *nl = strchr(p, '\n');
      size_t len = nl ? (size_t)(nl - p) : strlen(p);
      if (len > 0 && len < 1024) {
        char pathbuf[1024];
        memcpy(pathbuf, p, len);
        pathbuf[len] = '\0';
        int fd = open(pathbuf, O_EVTONLY);
        if (fd >= 0) {
          struct kevent ev;
          EV_SET(&ev, fd, EVFILT_VNODE, EV_ADD | EV_CLEAR,
                 NOTE_WRITE | NOTE_EXTEND | NOTE_DELETE | NOTE_RENAME | NOTE_ATTRIB,
                 0, NULL);
          if (kevent(g_kq_fd, &ev, 1, NULL, 0, NULL) == 0) {
            g_watch_fds[g_watch_fd_count++] = fd;
          } else {
            close(fd);
          }
        }
      }
      if (!nl) break;
      p = nl + 1;
    }
    if (g_watch_fd_count == 0) {
      reset_kq_watchers();
      return -1;
    }
    return 1; /* initial sync */
  }
  struct kevent events[8];
  struct timespec ts;
  ts.tv_sec = 0;
  ts.tv_nsec = 0;
  int n = kevent(g_kq_fd, NULL, 0, events, 8, &ts);
  if (n < 0) {
    reset_kq_watchers();
    return -1;
  }
  return n > 0 ? 1 : 0;
}
#elif defined(__linux__)
#include <sys/inotify.h>

static int g_inotify_fd = -1;
static uint64_t g_watch_paths_sig = 0;

static uint64_t hash_cstr(const char *s) {
  uint64_t h = 14695981039346656037ULL;
  while (*s) {
    h ^= (uint8_t)(*s++);
    h *= 1099511628211ULL;
  }
  return h;
}

MOONBIT_FFI_EXPORT
int32_t moond_watch_poll(const uint8_t *paths_nl) {
  if (!paths_nl || paths_nl[0] == '\0') return -1;
  const char *raw = (const char *)paths_nl;
  uint64_t sig = hash_cstr(raw);
  if (g_inotify_fd < 0 || sig != g_watch_paths_sig) {
    if (g_inotify_fd >= 0) {
      close(g_inotify_fd);
      g_inotify_fd = -1;
    }
    g_inotify_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (g_inotify_fd < 0) return -1;
    g_watch_paths_sig = sig;
    int added = 0;
    const char *p = raw;
    while (*p) {
      const char *nl = strchr(p, '\n');
      size_t len = nl ? (size_t)(nl - p) : strlen(p);
      if (len > 0 && len < 1024) {
        char pathbuf[1024];
        memcpy(pathbuf, p, len);
        pathbuf[len] = '\0';
        int wd = inotify_add_watch(
            g_inotify_fd, pathbuf,
            IN_MODIFY | IN_CLOSE_WRITE | IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MOVED_FROM);
        if (wd >= 0) added++;
      }
      if (!nl) break;
      p = nl + 1;
    }
    if (added == 0) {
      close(g_inotify_fd);
      g_inotify_fd = -1;
      return -1;
    }
    return 1;
  }
  char buf[4096];
  ssize_t n = read(g_inotify_fd, buf, sizeof(buf));
  if (n > 0) {
    while (read(g_inotify_fd, buf, sizeof(buf)) > 0) {}
    return 1;
  }
  return 0;
}
#else
MOONBIT_FFI_EXPORT
int32_t moond_watch_poll(const uint8_t *paths_nl) {
  (void)paths_nl;
  return -1;
}
#endif

/* Interactive TTY helpers for moond monit */
#ifndef _WIN32
#include <termios.h>

static struct termios g_saved_termios;
static int g_tty_raw_active = 0;

MOONBIT_FFI_EXPORT
int32_t moond_tty_enable_raw(void) {
  if (!isatty(STDIN_FILENO)) return 0;
  if (g_tty_raw_active) return 1;
  if (tcgetattr(STDIN_FILENO, &g_saved_termios) != 0) return 0;
  struct termios raw = g_saved_termios;
  raw.c_lflag &= ~(unsigned long)(ECHO | ICANON);
  raw.c_cc[VMIN] = 0;
  raw.c_cc[VTIME] = 0;
  if (tcsetattr(STDIN_FILENO, TCSANOW, &raw) != 0) return 0;
  g_tty_raw_active = 1;
  return 1;
}

MOONBIT_FFI_EXPORT
void moond_tty_restore(void) {
  if (g_tty_raw_active) {
    tcsetattr(STDIN_FILENO, TCSANOW, &g_saved_termios);
    g_tty_raw_active = 0;
  }
}

MOONBIT_FFI_EXPORT
int32_t moond_tty_read_key(void) {
  if (!g_tty_raw_active) return 0;
  struct pollfd pfd;
  pfd.fd = STDIN_FILENO;
  pfd.events = POLLIN;
  if (poll(&pfd, 1, 0) <= 0) return 0;
  unsigned char ch = 0;
  if (read(STDIN_FILENO, &ch, 1) != 1) return 0;
  if (ch == 27) {
    /* Escape sequence (arrow keys): map Up -> 'k', Down -> 'j' */
    if (poll(&pfd, 1, 10) > 0) {
      unsigned char seq[2] = {0, 0};
      if (read(STDIN_FILENO, &seq[0], 1) == 1 && seq[0] == '[' &&
          poll(&pfd, 1, 10) > 0 && read(STDIN_FILENO, &seq[1], 1) == 1) {
        if (seq[1] == 'A') return 'k';
        if (seq[1] == 'B') return 'j';
      }
    }
    return 0;
  }
  return (int32_t)ch;
}
#else
MOONBIT_FFI_EXPORT
int32_t moond_tty_enable_raw(void) { return 0; }
MOONBIT_FFI_EXPORT
void moond_tty_restore(void) {}
MOONBIT_FFI_EXPORT
int32_t moond_tty_read_key(void) { return 0; }
#endif
