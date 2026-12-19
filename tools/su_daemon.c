// SPDX-License-Identifier: Apache-2.0
// Modifications Copyright (C) 2026 yoyicue

#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#define SOCK_PATH "/data/local/tmp/.ionxsock"
#define LOG_PATH "/data/local/tmp/.ionxlog"
#define MAX_CMD_LEN (1024U * 1024U)

static void reset_cpu_affinity(void) {
  long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
  if (ncpu < 1) {
    ncpu = 1;
  }
  cpu_set_t set;
  CPU_ZERO(&set);
  for (long i = 0; i < ncpu; i++) {
    CPU_SET((int)i, &set);
  }
  (void)sched_setaffinity(0, sizeof(set), &set);
}

static void set_root_env(void) {
  setenv("PATH",
         "/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:"
         "/apex/com.android.virt/bin:/system_ext/bin:/system/bin:/system/xbin:"
         "/odm/bin:/vendor/bin:/vendor/xbin",
         1);
  setenv("HOME", "/data/local/tmp", 1);
  setenv("USER", "root", 1);
  setenv("LOGNAME", "root", 1);
}

static void xwrite(int fd, const void *buf, size_t len) {
  const char *p = (const char *)buf;
  while (len) {
    ssize_t n = write(fd, p, len);
    if (n < 0 && errno == EINTR) {
      continue;
    }
    if (n <= 0) {
      _exit(111);
    }
    p += n;
    len -= (size_t)n;
  }
}

static int read_full(int fd, void *buf, size_t len) {
  char *p = (char *)buf;
  while (len) {
    ssize_t n = read(fd, p, len);
    if (n < 0 && errno == EINTR) {
      continue;
    }
    if (n <= 0) {
      return 0;
    }
    p += n;
    len -= (size_t)n;
  }
  return 1;
}

static int connect_daemon(void) {
  int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd < 0) {
    perror("su: socket");
    return -1;
  }

  struct sockaddr_un sun;
  memset(&sun, 0, sizeof(sun));
  sun.sun_family = AF_UNIX;
  snprintf(sun.sun_path, sizeof(sun.sun_path), "%s", SOCK_PATH);

  if (connect(fd, (struct sockaddr *)&sun, sizeof(sun)) != 0) {
    perror("su: connect daemon");
    close(fd);
    return -1;
  }
  return fd;
}

static int pump_pair(int a, int b) {
  char buf[4096];
  int a_open = 1;
  int b_open = 1;

  while (a_open || b_open) {
    struct pollfd pfd[2];
    int nfd = 0;
    if (a_open) {
      pfd[nfd].fd = a;
      pfd[nfd].events = POLLIN;
      nfd++;
    }
    if (b_open) {
      pfd[nfd].fd = b;
      pfd[nfd].events = POLLIN;
      nfd++;
    }

    int pr = poll(pfd, (nfds_t)nfd, -1);
    if (pr < 0 && errno == EINTR) {
      continue;
    }
    if (pr < 0) {
      return 1;
    }

    int idx = 0;
    if (a_open) {
      short re = pfd[idx++].revents;
      if (re & POLLIN) {
        ssize_t n = read(a, buf, sizeof(buf));
        if (n > 0) {
          xwrite(b, buf, (size_t)n);
        } else {
          a_open = 0;
          shutdown(b, SHUT_WR);
        }
      } else if (re & (POLLHUP | POLLERR | POLLNVAL)) {
        a_open = 0;
        shutdown(b, SHUT_WR);
      }
    }
    if (b_open) {
      short re = pfd[idx++].revents;
      if (re & POLLIN) {
        ssize_t n = read(b, buf, sizeof(buf));
        if (n > 0) {
          xwrite(a, buf, (size_t)n);
        } else {
          b_open = 0;
          shutdown(a, SHUT_WR);
        }
      } else if (re & (POLLHUP | POLLERR | POLLNVAL)) {
        b_open = 0;
        shutdown(a, SHUT_WR);
      }
    }
  }
  return 0;
}

static int write_best(int fd, const void *buf, size_t len) {
  const char *p = (const char *)buf;
  while (len) {
    ssize_t n = write(fd, p, len);
    if (n < 0 && errno == EINTR) {
      continue;
    }
    if (n <= 0) {
      return -1;
    }
    p += n;
    len -= (size_t)n;
  }
  return 0;
}

static int tty_enter_raw(struct termios *saved) {
  if (!isatty(STDIN_FILENO)) {
    return 0;
  }
  if (tcgetattr(STDIN_FILENO, saved) != 0) {
    return 0;
  }
  struct termios raw = *saved;
  cfmakeraw(&raw);
  if (tcsetattr(STDIN_FILENO, TCSANOW, &raw) != 0) {
    return 0;
  }
  return 1;
}

static void tty_restore(const struct termios *saved, int raw) {
  if (raw) {
    (void)tcsetattr(STDIN_FILENO, TCSANOW, saved);
  }
}

static void tty_winsize(uint32_t *rows, uint32_t *cols) {
  struct winsize ws;
  memset(&ws, 0, sizeof(ws));
  if (isatty(STDIN_FILENO)) {
    (void)ioctl(STDIN_FILENO, TIOCGWINSZ, &ws);
  }
  *rows = ws.ws_row ? (uint32_t)ws.ws_row : 24U;
  *cols = ws.ws_col ? (uint32_t)ws.ws_col : 80U;
}

static int pump_tty(int in_fd, int out_fd, int sock) {
  char buf[4096];
  int in_open = 1;
  int sock_open = 1;
  while (in_open || sock_open) {
    struct pollfd pfd[2];
    int nfd = 0;
    if (in_open) {
      pfd[nfd].fd = in_fd;
      pfd[nfd].events = POLLIN;
      nfd++;
    }
    if (sock_open) {
      pfd[nfd].fd = sock;
      pfd[nfd].events = POLLIN;
      nfd++;
    }
    int pr = poll(pfd, (nfds_t)nfd, -1);
    if (pr < 0 && errno == EINTR) {
      continue;
    }
    if (pr < 0) {
      break;
    }
    int idx = 0;
    if (in_open) {
      short re = pfd[idx++].revents;
      if (re & POLLIN) {
        ssize_t n = read(in_fd, buf, sizeof(buf));
        if (n > 0) {
          if (write_best(sock, buf, (size_t)n) != 0) {
            break;
          }
        } else {
          in_open = 0;
          (void)shutdown(sock, SHUT_WR);
        }
      } else if (re & (POLLHUP | POLLERR | POLLNVAL)) {
        in_open = 0;
        (void)shutdown(sock, SHUT_WR);
      }
    }
    if (sock_open) {
      short re = pfd[idx++].revents;
      if (re & POLLIN) {
        ssize_t n = read(sock, buf, sizeof(buf));
        if (n > 0) {
          if (write_best(out_fd, buf, (size_t)n) != 0) {
            break;
          }
        } else {
          sock_open = 0;
        }
      } else if (re & (POLLHUP | POLLERR | POLLNVAL)) {
        sock_open = 0;
      }
    }
    if (!sock_open) {
      break;
    }
  }
  return 0;
}

static int read_status_output(int fd) {
  unsigned char carry[4];
  size_t clen = 0;
  unsigned char buf[4096];
  for (;;) {
    ssize_t n = read(fd, buf, sizeof(buf));
    if (n < 0 && errno == EINTR) {
      continue;
    }
    if (n <= 0) {
      break;
    }
    unsigned char comb[4 + 4096];
    memcpy(comb, carry, clen);
    memcpy(comb + clen, buf, (size_t)n);
    size_t total = clen + (size_t)n;
    if (total > 4) {
      xwrite(STDOUT_FILENO, comb, total - 4);
    }
    if (total >= 4) {
      memcpy(carry, comb + total - 4, 4);
      clen = 4;
    } else {
      memcpy(carry, comb, total);
      clen = total;
    }
  }
  if (clen < 4) {
    if (clen) {
      xwrite(STDOUT_FILENO, carry, clen);
    }
    return 1;
  }
  uint32_t code = 0;
  memcpy(&code, carry, sizeof(code));
  return (int)(code & 0xffU);
}

static int client_main(int argc, char **argv) {
  reset_cpu_affinity();
  if (argc >= 2 && strcmp(argv[1], "--version") == 0) {
    printf("ionx-pty\n");
    return 0;
  }

  int fd = connect_daemon();
  if (fd < 0) {
    return 127;
  }

  if (argc >= 4 &&
      (strcmp(argv[1], "-t") == 0 || strcmp(argv[1], "--pty") == 0) &&
      strcmp(argv[2], "-c") == 0) {
    uint32_t len = (uint32_t)strlen(argv[3]);
    if (len > MAX_CMD_LEN) {
      close(fd);
      return 2;
    }
    uint32_t rows = 0;
    uint32_t cols = 0;
    tty_winsize(&rows, &cols);
    struct termios saved;
    int raw = tty_enter_raw(&saved);
    char mode = 'P';
    xwrite(fd, &mode, 1);
    xwrite(fd, &rows, sizeof(rows));
    xwrite(fd, &cols, sizeof(cols));
    xwrite(fd, &len, sizeof(len));
    xwrite(fd, argv[3], len);
    int rc = pump_tty(STDIN_FILENO, STDOUT_FILENO, fd);
    tty_restore(&saved, raw);
    close(fd);
    return rc;
  }

  if (argc >= 4 && strcmp(argv[1], "--status") == 0 &&
      strcmp(argv[2], "-c") == 0) {
    uint32_t len = (uint32_t)strlen(argv[3]);
    if (len > MAX_CMD_LEN) {
      close(fd);
      return 2;
    }
    char mode = 'S';
    xwrite(fd, &mode, 1);
    xwrite(fd, &len, sizeof(len));
    xwrite(fd, argv[3], len);
    shutdown(fd, SHUT_WR);
    int rc = read_status_output(fd);
    close(fd);
    return rc;
  }

  if (argc >= 3 && strcmp(argv[1], "-c") == 0) {
    uint32_t len = (uint32_t)strlen(argv[2]);
    if (len > MAX_CMD_LEN) {
      close(fd);
      return 2;
    }
    char mode = 'C';
    xwrite(fd, &mode, 1);
    xwrite(fd, &len, sizeof(len));
    xwrite(fd, argv[2], len);
    shutdown(fd, SHUT_WR);

    char buf[4096];
    for (;;) {
      ssize_t n = read(fd, buf, sizeof(buf));
      if (n < 0 && errno == EINTR) {
        continue;
      }
      if (n <= 0) {
        break;
      }
      xwrite(STDOUT_FILENO, buf, (size_t)n);
    }
    close(fd);
    return 0;
  }

  char mode = 'I';
  xwrite(fd, &mode, 1);
  struct termios saved;
  int raw = tty_enter_raw(&saved);
  int rc = pump_tty(STDIN_FILENO, STDOUT_FILENO, fd);
  tty_restore(&saved, raw);
  close(fd);
  return rc;
}

static void exec_command_client(int conn, const char *cmd, int send_status) {
  pid_t pid = fork();
  if (pid == 0) {
    reset_cpu_affinity();
    dup2(conn, STDIN_FILENO);
    dup2(conn, STDOUT_FILENO);
    dup2(conn, STDERR_FILENO);
    close(conn);
    set_root_env();
    execl("/system/bin/sh", "sh", "-c", cmd, (char *)NULL);
    _exit(127);
  }

  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
  }
  if (send_status) {
    int code = 1;
    if (WIFEXITED(status)) {
      code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
      code = 128 + WTERMSIG(status);
    }
    uint32_t ucode = (uint32_t)code;
    xwrite(conn, &ucode, sizeof(ucode));
  }
}

static int open_pty_master(char *slave, size_t slave_len) {
  int master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
  if (master < 0) {
    return -1;
  }
  if (grantpt(master) != 0 || unlockpt(master) != 0) {
    close(master);
    return -1;
  }
  if (ptsname_r(master, slave, slave_len) != 0) {
    close(master);
    return -1;
  }
  return master;
}

static void exec_interactive_client(int conn) {
  char slave_name[128];
  int master = open_pty_master(slave_name, sizeof(slave_name));
  if (master < 0) {
    const char msg[] = "su daemon: failed to open pty\n";
    xwrite(conn, msg, sizeof(msg) - 1);
    return;
  }

  struct winsize init_ws;
  memset(&init_ws, 0, sizeof(init_ws));
  init_ws.ws_row = 24;
  init_ws.ws_col = 80;
  (void)ioctl(master, TIOCSWINSZ, &init_ws);

  pid_t pid = fork();
  if (pid == 0) {
    reset_cpu_affinity();
    setsid();
    int slave = open(slave_name, O_RDWR | O_NOCTTY);
    if (slave < 0) {
      _exit(126);
    }
    ioctl(slave, TIOCSCTTY, 0);
    dup2(slave, STDIN_FILENO);
    dup2(slave, STDOUT_FILENO);
    dup2(slave, STDERR_FILENO);
    if (slave > STDERR_FILENO) {
      close(slave);
    }
    close(master);
    close(conn);
    set_root_env();
    execl("/system/bin/sh", "sh", "-i", (char *)NULL);
    _exit(127);
  }

  pump_pair(conn, master);
  kill(pid, SIGHUP);
  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
  }
  close(master);
}

static void exec_pty_command(int conn, const char *cmd, uint32_t rows,
                             uint32_t cols) {
  char slave_name[128];
  int master = open_pty_master(slave_name, sizeof(slave_name));
  if (master < 0) {
    const char msg[] = "su daemon: failed to open pty\n";
    xwrite(conn, msg, sizeof(msg) - 1);
    return;
  }

  struct winsize ws;
  memset(&ws, 0, sizeof(ws));
  ws.ws_row = rows ? (unsigned short)rows : 24;
  ws.ws_col = cols ? (unsigned short)cols : 80;
  (void)ioctl(master, TIOCSWINSZ, &ws);

  pid_t pid = fork();
  if (pid == 0) {
    reset_cpu_affinity();
    setsid();
    int slave = open(slave_name, O_RDWR | O_NOCTTY);
    if (slave < 0) {
      _exit(126);
    }
    (void)ioctl(slave, TIOCSCTTY, 0);
    dup2(slave, STDIN_FILENO);
    dup2(slave, STDOUT_FILENO);
    dup2(slave, STDERR_FILENO);
    if (slave > STDERR_FILENO) {
      close(slave);
    }
    close(master);
    close(conn);
    set_root_env();
    execl("/system/bin/sh", "sh", "-c", cmd, (char *)NULL);
    _exit(127);
  }

  pump_pair(conn, master);
  kill(pid, SIGHUP);
  int status = 0;
  while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
  }
  close(master);
}

static void serve_one(int conn) {
  reset_cpu_affinity();
  char mode = 0;
  if (!read_full(conn, &mode, 1)) {
    return;
  }

  if (mode == 'C' || mode == 'S' || mode == 'P') {
    uint32_t rows = 0;
    uint32_t cols = 0;
    if (mode == 'P') {
      if (!read_full(conn, &rows, sizeof(rows)) ||
          !read_full(conn, &cols, sizeof(cols))) {
        return;
      }
    }
    uint32_t len = 0;
    if (!read_full(conn, &len, sizeof(len)) || len > MAX_CMD_LEN) {
      return;
    }
    char *cmd = calloc(1, (size_t)len + 1);
    if (!cmd) {
      return;
    }
    if (!read_full(conn, cmd, len)) {
      free(cmd);
      return;
    }
    if (mode == 'P') {
      exec_pty_command(conn, cmd, rows, cols);
    } else {
      exec_command_client(conn, cmd, mode == 'S');
    }
    free(cmd);
  } else if (mode == 'I') {
    exec_interactive_client(conn);
  }
}

static int daemon_main(void) {
  reset_cpu_affinity();
  signal(SIGPIPE, SIG_IGN);
  set_root_env();

  int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd < 0) {
    perror("socket");
    return 1;
  }

  unlink(SOCK_PATH);
  struct sockaddr_un sun;
  memset(&sun, 0, sizeof(sun));
  sun.sun_family = AF_UNIX;
  snprintf(sun.sun_path, sizeof(sun.sun_path), "%s", SOCK_PATH);

  if (bind(fd, (struct sockaddr *)&sun, sizeof(sun)) != 0) {
    perror("bind");
    return 1;
  }
  chmod(SOCK_PATH, 0666);
  if (listen(fd, 16) != 0) {
    perror("listen");
    return 1;
  }

  fprintf(stderr, "su daemon ready pid=%d socket=%s uid=%d euid=%d\n",
          getpid(), SOCK_PATH, getuid(), geteuid());

  for (;;) {
    int conn = accept4(fd, NULL, NULL, SOCK_CLOEXEC);
    if (conn < 0 && errno == EINTR) {
      continue;
    }
    if (conn < 0) {
      perror("accept");
      sleep(1);
      continue;
    }

    pid_t pid = fork();
    if (pid == 0) {
      close(fd);
      serve_one(conn);
      close(conn);
      _exit(0);
    }
    close(conn);
    while (waitpid(-1, NULL, WNOHANG) > 0) {
    }
  }
}

static int daemonize_main(void) {
  pid_t pid = fork();
  if (pid < 0) {
    return 1;
  }
  if (pid > 0) {
    return 0;
  }

  if (setsid() < 0) {
    _exit(1);
  }
  int null_fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
  if (null_fd >= 0) {
    dup2(null_fd, STDIN_FILENO);
  }
  int log_fd = open(LOG_PATH,
                    O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
  if (log_fd >= 0) {
    dup2(log_fd, STDOUT_FILENO);
    dup2(log_fd, STDERR_FILENO);
  }
  long max_fd = sysconf(_SC_OPEN_MAX);
  if (max_fd < 0 || max_fd > 65536) {
    max_fd = 65536;
  }
  for (int fd = STDERR_FILENO + 1; fd < max_fd; fd++) {
    close(fd);
  }
  _exit(daemon_main());
}

int main(int argc, char **argv) {
  if (argc >= 2 && strcmp(argv[1], "--daemonize") == 0) {
    return daemonize_main();
  }
  if (argc >= 2 && strcmp(argv[1], "--daemon") == 0) {
    return daemon_main();
  }
  return client_main(argc, argv);
}
