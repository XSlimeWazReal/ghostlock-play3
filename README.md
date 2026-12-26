# HONOR Play3 (ASK-AL00x) — GhostLock/IonStack fops root

针对 **HONOR Play3 / ASK-AL00x（Android 10，内核 4.14.116）** 的运行时 root
项目，提供可编译源码和脚本运行方式（USB / Termux），不做 APK。

已验证的 build fingerprint：

```
HONOR/ASK-AL00x/HWASK-H:10/HONORASK-AL00x/103.0.0.168C00:user/release-keys
```

> 仅用于自己的设备 / 安全研究。偏移与 4.14.116 的这个 kernel build 绑定；
> 不要在其他机型、其他内核或其他固件上运行。
>
> root 是**运行时 root**：payload holder（`ll_root_child`）和 su daemon 一直
> 活着，重启即失效，每次重启后要重新跑 exploit。

## 当前已验证链路

- `IONSTACK_STAGE=fops`：slide 自泄漏 KASLR + fops/asher 写原语；
- SELinux：patch `policydb.permissive_map`（所有 type permissive）并关闭
  `audit_enabled`（本机 `CONFIG_SECURITY_SELINUX_DEVELOP=n`，没有运行时
  enforcing 变量；`getenforce` 仍显示 `Enforcing` 是正常的）；
- HKIP：root child 先只拿 `cap_effective=0xc0`，自己走 `setgid(0)`/`setuid(0)`
  让 `commit_creds` 更新 HKIP 的 per-PID root 位，父进程再补全 caps；
- 嵌入式 su（由 `ionx-core` 编译提供）写到 `/data/local/tmp/.ionx`，daemon 监听
  `/data/local/tmp/.ionxsock`（0666，协议向后兼容 ionx）。

`PORT_4.14.md`、`PROGRESS_*.md` 是更早的移植记录，部分内容已过时；当前可直接
使用的配置在 `scripts/run_in_shell.sh` 中。

## 目录

```
src/exploit/           exploit 源码（slide/fops/root/su_blob 等）
src/device/            ionstack_perf_target 目标程序
vendor/ionx-core       ionx-core（git submodule）：su daemon/client 与相关脚本源码
scripts/build.sh       构建 preload .so + target + su blob
scripts/run_in_shell.sh 在设备上以 shell（uid 2000）身份执行
scripts/run_usb.sh     主机端 USB 运行 + 实时进度过滤
scripts/run_termux.sh  Termux 端运行（走本地 adb shell）
scripts/enable_adb_tcp.sh  当前 root 下设置 persist.adb.tcp.port=5555
scripts/lib.sh         设备检查 / 进度过滤 / root 检查
scripts/ionx-su        termux-sudo 兼容 shim（薄包装，委托 vendor/ionx-core）
scripts/setup_termux_sudo.sh  Termux 端安装 sudo 集成并更新 ~/ionx（委托 ionx-core）
scripts/setup_termux_su.sh    Termux 端把普通 su 接到 ionx-su（薄包装委托 ionx-core）
scripts/setup_swap.sh         root 侧幂等启用 /data/swapfile（薄包装委托 ionx-core）
scripts/activate_swap.sh      Termux 侧 watcher（可挂 tmux service，委托 ionx-core）
scripts/upgrade_su_daemon.sh  Termux 端热升级 su daemon（委托 ionx-core 热升级脚本）
prebuilt/ionx          新 su 客户端/daemon 独立二进制（热升级用）
usb_watchdog.sh        可选的 USB/adb 掉线自动恢复（在主机跑）
logs/                  每次运行的完整日志
```

## 构建

su daemon/client 组件不再内置于本仓库源码，而是依赖 **`ionx-core`**（作为 git
submodule 放在 `vendor/ionx-core`）：`Makefile` 从 `vendor/ionx-core/src/ionx_core.c`
编译出 `build/su_daemon_aarch64_pie`，并通过 `-DIONX_DEFAULT_SOCK` 保持默认监听
`/data/local/tmp/.ionxsock` 不变；`ionx-su`、sudo/su 集成、热升级和 swap 等脚本也
统一委托给 `vendor/ionx-core/scripts/` 中对应的脚本。

克隆时请带上 submodule（若忘记加 `--recursive`，Makefile 在构建时也会自动执行
`git submodule update --init vendor/ionx-core`，或手动运行一次该命令）：

```bash
git clone --recursive https://github.com/XSlimeWazReal/ghostlock-play3.git
# 或在已有仓库中：
git submodule update --init vendor/ionx-core
```

需要 Linux、bash、make、Android NDK（API 35）。默认 NDK 路径是
`/opt/android-ndk`，可用 `NDK_ROOT` 覆盖。

```bash
NDK_ROOT=/opt/android-ndk scripts/build.sh
```

产物：

```
build/ionstack_preload.so
build/ionstack_perf_target
build/su_daemon_aarch64_pie   （已嵌入 .so）
```

底层 make 目标是 `make ... play3`；不要用 `make all`，它还会编译本项目不需要的
host/probe 目标。

仓库中只跟踪 `build/ionstack_preload.so` 和 `build/ionstack_perf_target`
两个预编译产物（方便 Termux 直接 `git clone` 后运行）；
`build/su_daemon_aarch64_pie` 及其他中间产物由 `.gitignore` 排除，
运行 `scripts/build.sh` 可重建。

## 多核利用与 `--fast`

- 设备是 4×Cortex-A73 + 4×Cortex-A53（8 核）。KernelSnitch 的 mm brute-force
  已经用 `IONSTACK_KS_THREADS=8` 启动 8 个 `__mm_leak` 线程，这部分基本吃满
  8 核。
- 两个 65536 次扫描仍然串行，而且是有意串行：
  - `kernelsnitch_find_collisions` 对每个 futex 做 `__measure`：128 次
    `FUTEX_WAKE_PRIVATE` + `sched_yield`，再取最低 8 个样本平均，用 futex
    hash 桶链遍历时间来区分碰撞；
  - `kernelsnitch_validate_candidate` 用一批新 futex 地址重复同样的计时。
  这些计时依赖同一个 hash 桶的时间差；多线程并发唤醒同一个桶会互相争用，
  引入噪声/假碰撞，所以不能简单并行化。
- slide/fops 的 landing 也是用线程 + 微秒级延迟跑 pselect/rt_mutex 竞争；
  多次 attempt 顺序执行、对时序敏感，不能并发跑多个 attempt。
- 安全可调的主要是采样量：
  - 默认（已验证）配置：初始碰撞扫描 65536、brute-force 8 线程、fresh-set
    校验 65536、`IONSTACK_KS_VALIDATE_COLLISIONS=8`；
  - `scripts/run_usb.sh --fast` / `run_termux.sh --fast`：只把 fresh-set
    校验改成 32768 + `VALIDATE_COLLISIONS=4`，初始碰撞扫描和 8 线程
    brute-force 完全不变。这是速度/可靠性折中；如果 fast 校验失败，用默认
    配置再跑。
  - `--fast` 目前只做了采样折中，还没有完整的真机成功率统计；首次 root 或
    追求稳定性时请用默认配置，不要用 `--fast`。
  - 不建议把 `IONSTACK_KS_THREADS` 调到 16+（超过 8 核只会抢占，且不影响
    串行的计时扫描）；更激进地降低 `IONSTACK_KS_SCAN_LIMIT` /
    `IONSTACK_KS_FAST_MATCH`/`IONSTACK_KS_MULTIPLE` 会降低碰撞和 early-stop
    的可靠性。
- 进度行现在带 `[HH:MM:SS]` 时间戳，可以直接看每一段之间的间隔；完整原始
  日志仍在 `logs/`。

## USB 模式（主机上实时看进度）

1. 连接 USB，打开 USB 调试，并在手机上授权这台主机。
2. 如果同时连着多台设备，先指定 Play3：

```bash
export ANDROID_SERIAL=<Play3 的 adb serial>
```

3. 从**干净启动**（没有残留 runtime root）开始运行：

```bash
scripts/run_usb.sh            # 已有 build/ 时直接运行
scripts/run_usb.sh --build    # 先重新编译
scripts/run_usb.sh --fast     # 降低 fresh-set 校验采样（可选，见上）
```

脚本会：

- 检查设备型号 `ASK-AL00*`、内核 `4.14.116`、build fingerprint、adb shell
  是否为 uid 2000；不匹配默认拒绝（`--force` 仅用于确认是同一 kernel build 时）；
- 检查是否已经存在 `ll_root_child` / `ionx`；如果已经 root，会要求先重启，
  避免在旧 payload 上重跑；
- 把 `.so`、target 和 `run_in_shell.sh` 推到 `/data/local/tmp`；
- 运行 `sh /data/local/tmp/run_in_shell.sh`，实时过滤显示关键进度，完整输出
  保存到 `logs/usb-*.log`；
- 最后通过 `/data/local/tmp/.ionx -c "id"` 验证是否 `uid=0(root)`。

root shell 用法：

```bash
adb shell
/data/local/tmp/.ionx

# 或单条命令
adb shell '/data/local/tmp/.ionx -c "id"'
```

## Termux 手机自身模式（不需要 USB 线，但需要本地 adb shell）

exploit **必须运行在 shell 上下文（uid 2000）**；Termux 自己是 app uid
（本机是 10199），不能直接运行。Termux 的做法是先准备一个本地 adb shell：

1. 在 Termux 安装 adb：

```bash
pkg install android-tools
```

2. 让设备的 adbd 在 TCP 上监听（Android 10 没有 Android 11+ 的无线调试配对
   界面，所以需要这一步）：
   - **当前 boot**：USB 连着主机时，在主机跑 `adb tcpip 5555`；
   - **希望重启后仍然可用**：在有 runtime root 时，在 root shell 里执行
     `setprop persist.adb.tcp.port 5555`，或从主机运行
     `scripts/enable_adb_tcp.sh`（仅当前 root 有效时）。某些 ROM 可能不认这个
     属性；不认就每次开机用 USB 主机 `adb tcpip 5555`。
3. 在 Termux 连接并授权：

```bash
adb connect localhost:5555
adb devices                # 应为 device，不是 unauthorized
adb shell id -u            # 应为 2000
```

   第一次连接时，手机应弹出“允许 USB 调试”的授权框；勾选并允许。

4. 把项目（带 `build/` 产物）放到 Termux 可访问的位置。可以在 Termux 里
   `git clone` 仓库，再在主机上把 `build/ionstack_preload.so` 和
   `build/ionstack_perf_target` 传到手机共享存储（`/sdcard/Download`），
   在 Termux 里 `cp` 到项目的 `build/` 目录。
5. 从**干净启动**开始运行：

```bash
cd ~/ghostlock-play3
scripts/run_termux.sh
scripts/run_termux.sh --fast      # 可选
```

`run_termux.sh` 会选择/连接本地 adb target（默认 `localhost:5555`），用
`adb push` 推 payload，再通过本地 adb shell 执行和过滤进度；设备检查、已有
root 检查、root 验证与 USB 脚本相同。它可以先 `--dry-run` 查看会做什么。

也可以手动先准备本地 adb shell，把 payload 和 `scripts/run_in_shell.sh` 推到
`/data/local/tmp`，然后执行 `adb shell 'sh /data/local/tmp/run_in_shell.sh'`；
`run_termux.sh` 只是把这一流程自动化。

成功后，在 Termux 里：

```bash
~/ionx                 # 若之前已把 /data/local/tmp/.ionx 复制到 Termux home
~/ionx -c "id"
# 或通过本地 adb shell：
adb -s localhost:5555 shell /data/local/tmp/.ionx
```

如果 Termux 没有 `~/ionx`，可以在有 root 时复制一次：

```bash
adb shell '/data/local/tmp/.ionx -c "cp /data/local/tmp/.ionx /data/data/com.termux/files/home/ionx; chown 10199:10199 /data/data/com.termux/files/home/ionx; chmod 755 /data/data/com.termux/files/home/ionx"'
```

Termux 的 UID 可能随安装方式变化，以 `stat -c %u /data/data/com.termux` 为准。

## Termux sudo / htop 集成（需要先成功 root）

`ionx` 现已支持 PTY 命令模式（`ionx -t -c ...`）、退出码返回
（`ionx --status -c ...`）和客户端 raw mode；`scripts/ionx-su` 是
termux-sudo（[agnostic-apollo/sudo](https://github.com/agnostic-apollo/sudo)）
兼容 shim。

前提：先用**默认模式**成功 root（`scripts/run_termux.sh`，不要 `--fast`），
root daemon 正在运行；Termux 已 `pkg install sudo`。

这套 PTY/sudo 集成需要把新 su 部署到设备：如果当前已有旧 runtime root，
可用后面的“热升级”不重启替换；否则用新 build 重新 root。首次真机验证以
`sudo id`、`sudo htop` 为准。

```bash
cd ~/ghostlock-play3
git pull
scripts/setup_termux_sudo.sh
sudo id
sudo htop
```

`setup_termux_sudo.sh`（薄包装调用 `vendor/ionx-core/scripts/setup_termux_sudo.sh`）会：

- 如果 `/data/local/tmp/.ionx` 存在，通过当前 root daemon 把它复制成 `~/ionx`（可用 `SKIP_IONX_UPDATE=1` 跳过）；
- 安装 `~/.local/bin/ionx-su`（实际 shim 来自 `ionx-core`）并写 `~/.config/ionx-su.env` 指定客户端路径；
- 在 `~/.config/sudo/sudo.config` 设置
  `SUDO__SU_PATH="$HOME/.local/bin/ionx-su"` 和
  `SUDO__SU_SKIP_OPTIONS_CHECK=1`（修改前会先备份已有 config）。

实现说明：

- termux-sudo 要 Magisk 风格 su（`--shell`、`--preserve-environment`、
  `--mount-master`、`-c`），并把路径命令写到 process-substitution fd
  （`/dev/fd/N` 等）。shim 解析选项，把调用者环境、cwd 和命令交给 root
  daemon；daemon 不继承调用者 fd，所以 shim 会把 fd 内容落到 `$HOME` 下的
  临时文件并替换参数。
- termux-sudo 的内部命令 stdout 不是 TTY，shim 走 `--status` 管道模式并返回
  真实 exit code；最终 `sudo htop` 的 stdin/stdout 都是 TTY，shim 自动使用
  `ionx -t -c` 的 PTY 模式（客户端 raw mode + 初始窗口大小）。
- 不改 `/su/bin`、`/system` 或系统路径；只改 Termux 用户目录。
- 局限：PTY 模式暂不返回 exit code；窗口大小只在启动时传一次（不支持运行中
  resize）；如果 sudo 包改用不同的 su 调用方式，需要相应调整 shim。
- termux-sudo 通过 help 输出是否含 `--interactive` 来决定是否给 `-c` 分配
  PTY；shim 故意不列出它，避免包对内部捕获命令也强制 PTY；shim 自己按
  stdin/stdout 是否 TTY 自动开启。
- `exploit` 的 KernelSnitch 会调用 `pin_to_core(0)`；从旧 daemon/root child
  继承出来的 su 进程可能一直只在 CPU 0 上运行（表现为 core 0 占满、TUI
  刷新很慢）。当前 `prebuilt/ionx` 在 daemon、每个 per-connection 子进程、
  命令子进程和客户端启动时都会把 CPU affinity 重置为所有在线核。热升级后可用
  `sudo grep Cpus_allowed_list /proc/self/status` 确认（应为 `0-7` 或设备实际
  的核列表）。如果 htop 仍慢，再检查 htop 自己的刷新间隔/config（例如
  `sudo htop -d 5`、root 的 `$HOME/.config/htop/htoprc` 里的 `delay`）。

## Termux 普通 `su`

Termux 自带的 `su` 是 `termux-tools` 的一个小 wrapper，只会在
`/debug_ramdisk/su`、`/system/bin/su`、`/system/xbin/su`、`/su/bin/su`
等固定路径里找 su，不会找 ionx，所以直接运行会报
`No su program found on this device`。可以把同一个 `ionx-su` shim 装成
普通 `su`：

```bash
cd ~/ghostlock-play3
git pull
scripts/setup_termux_sudo.sh   # 如果 ~/ionx / ionx-su 还不是新版
scripts/setup_termux_su.sh
su
su -c 'id'
su -s /data/data/com.termux/files/usr/bin/bash
su -m -c 'echo $PATH'          # -m/-p 保留 Termux 环境
```

`setup_termux_su.sh` 会把 `$PREFIX/bin/su` 换成指向
`~/.local/bin/ionx-su` 的链接，原 Termux su 脚本备份为
`$PREFIX/bin/su.termux-backup`。`pkg upgrade` 若把它还原，重新运行本脚本
即可。

shim 支持 `-c`、`-l/--login/-`、`-s/--shell`、`-m/-p`、
`--mount-master` 和 `--interactive`，TTY 下自动 PTY；所以交互式 `su` 和
`su -c htop` 都能用。默认 shell 是 `/system/bin/sh`，要 Termux bash 用
`-s`；不带 `-m` 时环境会重置为 root daemon 的系统环境（和普通 su 类似），
要 Termux 环境就用 `su -m`。

## 从旧 su daemon 热升级（保留当前 root，不重跑 exploit）

如果设备当前已经是旧 build 的 runtime root（`ll_root_child` / payload 还在，
旧 `~/ionx` 能进 root），可以只换 su daemon，不需要重启或重跑 exploit：

```bash
cd ~/ghostlock-play3
git pull
scripts/upgrade_su_daemon.sh
scripts/setup_termux_sudo.sh
sudo htop
```

`upgrade_su_daemon.sh`（薄包装调用 `vendor/ionx-core/scripts/upgrade_su_daemon.sh`）做的是：

- 选择新 daemon 二进制（优先 `build/su_daemon_aarch64_pie`，其次 `prebuilt/ionx`，或用 `SU_BIN` 指定）；
- 通过当前可用的 root 客户端（`~/ionx` 或 `/data/local/tmp/.ionx`，或 adb 回退）把新二进制和热升级脚本
  放入 `/data/local/tmp`（Termux 普通用户本身不能写该目录）；
- 以 root 运行 `ionx-core` 的热升级脚本：原子替换 `/data/local/tmp/.ionx`，通过 socket `'Q'`/pidfile/`/proc/<pid>/exe`
  精确停止旧 daemon listener 并以相同 socket 重新拉起；**不会误杀 `ll_root_child`**，也不依赖进程名猜测祖先链；
- 用 `--ping` 健康检查确认新 daemon 就绪，并把 `~/ionx` 客户端也同步为新版本。

注意：如果旧 `ll_root_child`/daemon 已经不在（设备重启、崩溃或旧 root 失效），
热升级不适用；先按前面的默认模式重新 root。

## 传统 swap 自动激活（挂到 tmux services）

`scripts/setup_swap.sh` 以 root 幂等启用 `/data/swapfile`：已存在就复用、
不重新 `dd`、不重新格式化（检测 swap signature）；直接文件 `swapon` 失败时
自动退回 loop 设备；不加 `-p`，所以按自动优先级排在 zram0 之后。

`scripts/activate_swap.sh` 是 Termux 侧 watcher：等待 `~/ionx` 的 root
daemon 出现，然后以 root 执行 `setup_swap.sh`，之后每 30 秒复查并保持运行，
适合作为 tmux service。

重复运行的保护：

- watcher 用 `flock ~/.swap-activate.lock` 做单实例；重复启动会等待 5 秒后
  退出，不会产生多个轮询器；
- root 侧 `setup_swap.sh` 用 `flock /data/local/tmp/ionx-swap.lock` 串行化；
- 已 active（直接文件或 loop）直接返回，不重新 `dd`/`mkswap`；
- 直接 `swapon` 失败后会重新检查 active/loop，确认不是并发已激活后才走
  loop 回退；loop 分支也不再执行 `mkswap`。

```bash
cd ~/ghostlock-play3
git pull

# 在 ~/services.yaml 里加（缩进与现有服务一致）：
#  - name: swap
#    dir: ~/
#    cmd: ~/ghostlock-play3/scripts/activate_swap.sh

./restart-tmux.sh swap        # 或 ./restart-tmux.sh 全量重启
tail -f ~/swap-activate.log
```

说明：

- 当前设备已有 6 GiB 的 `/data/swapfile`，脚本会原样复用；直接 `swapon`
  成功时不会动它。
- 如果文件不存在，默认按 `SWAP_SIZE_MB=6144`（6 GiB）创建，并在创建
  过程中每 2 秒输出一次写入进度；watcher 会把这些输出同时写到终端和
  `~/swap-activate.log`。
- 这是运行时 root：设备重启后 watcher 会继续等待，直到重新执行 exploit
  获得 root 后才会把 swapfile 激活；zram0 仍由系统启动时配置。
- watcher 依赖新版 `~/ionx` 的 `--status`；如果 `~/ionx` 还是旧客户端，
  先运行 `scripts/setup_termux_sudo.sh` 或热升级。
- 验证：

```bash
sudo swapon --show
free -h
```

`swapon --show` 应看到 zram0 的 PRIO 是 `-2`，`/data/swapfile`（或 loop
设备）是 `-3`，即 zram 先用、磁盘 swap 作为整层溢出。

## 进度和“成功”的标志

过滤后的关键行包括：

```
ks prepare ...
slide-sched-ok ...
stage fops-page ...
pselect returned ... success=1 ...
self-oom ...
selinux-permissive: chain=... nodes=96 highbit=36864 ...
root child result done=1 ... su=... daemon=...
embedded su daemon ready pid=... socket=/data/local/tmp/.ionxsock
pipe-physrw-summary ... done=1 root=1 kaslr=1
```

注意：preload constructor 完成 fops root 后，`ionstack_perf_target` 的 main
还会跑它自己的 perf-target 路径：

```
[perf-target] START ...
[perf-target] SAMPLE ... rc=-1 ...
[perf-target] perf_event_open failed errno=13
```

这是**预期**的（该路径是另一条链的 fallback；本机的 shell 没有 perf 权限），
不代表 fops root 失败。真正的成功判断是 su daemon 和
`/data/local/tmp/.ionx -c "id"` 返回 `uid=0(root)`。

## 之前“root 成功后命令卡住”的根因与修复

之前看起来卡住，主要不是 `hold_sec=900`：日志显示 target 在
`perf_event_open` 失败后已经退出；真正挂着的是长期存活的
`ll_root_child` 继承了 adb shell 的 stdout/stderr，导致 adb shell 等不到
EOF。现在 `src/exploit/root.c` 在 payload holder 进入 `pause()` 前会：

- `signal(SIGHUP, SIG_IGN)` / `signal(SIGPIPE, SIG_IGN)`；
- `setsid()` 脱离 adb shell 会话；
- 把 0/1/2 重定向到 `/dev/null`，不再持有 adb 的 stdout/stderr。

脚本同时给 target 传 `--hold-sec=1`，作为 perf fallback 的安全上限。这样
root 完成后 adb shell 能正常返回，而 payload holder 继续存活。

如果设备上已经有旧 build 的 `ll_root_child`（例如在修复 root child fd 之前
运行过 exploit），它会继续持有旧 adb shell 的输出；不要 kill 它。要使用本项目的
修复脚本，请先重启设备（运行时会失去 root），再按 USB 或 Termux 模式重新
运行。

## 注意事项 / 限制

- **不要 kill `ll_root_child`**（它当前的 cmdline 也显示为
  `ionstack_perf_target`，ppid 1）：它持有 fops payload 和 SELinux
  permissive 的 ebitmap 链，被杀可能让内核崩溃。也不要
  `killall ionstack_perf_target`。
- 不要 kill `ionx --daemon`；它负责 su/shell。
- `getenforce` 仍会显示 `Enforcing`；permissive 由 `policydb.permissive_map`
  生效。不要执行 `setenforce 0`（会失败）。
- 暂时没有 APK：当前链路依赖 shell（uid 2000）上下文；普通 app
  （untrusted_app）的 SELinux/seccomp/CapBnd 不同，不能直接当 APK 运行。
  Termux 模式是通过本地 adb shell 恢复 shell 上下文。
- 设备检查默认要求完全匹配本 build 的 fingerprint；不同固件/内核的偏移可能
  不同。`--force` 只应在确认是同一 kernel build 时使用。
- 已有 `ll_root_child`/`ionx` 时脚本会拒绝重跑；这是有意的。请在重启后的
  干净状态运行，不要叠加多次 exploit。
- landing 有概率失败；失败时查看完整日志、重启/重新插拔 USB 后再试。USB 掉线
  时可以在主机上跑 `usb_watchdog.sh <serial>`（容器里 `/sys` 只读，需在主机执行）。
- 如果要做 Termux 重启后流程，先在有 root 时设置
  `persist.adb.tcp.port=5555`；没有该属性或 ROM 不认时，就每次开机用 USB
  主机 `adb tcpip 5555`。

## License / provenance

本仓库保留原有 `LICENSE`（GPL-3.0）和 `NOTICE`：`src/exploit/` 保留 Apache-2.0
来源和声明，组合工作按 GPL-3.0-or-later 分发。su daemon/client 与相关脚本现在由
外部依赖 `ionx-core`（`vendor/ionx-core` submodule）提供：其 `src/ionx_core.c` 以
Apache-2.0 授权（衍生自本仓库原 `tools/su_daemon.c`），收编的 shell 脚本保留
GPL-3.0-or-later 授权；具体许可见 `ionx-core` 仓库内的 `LICENSE`、`NOTICE` 与
`licenses/`。
