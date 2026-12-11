# B4-2 시스템 장애 분석 및 이슈 리포트

제공 애플리케이션 `agent-leak-app`을 운영 환경에서 실행하며 발생하는 세 가지 장애(OOM, CPU 과점유, Deadlock)를 관제 데이터와 로그로 분석하고, 환경변수 조정 전후를 비교한 기술 리포트입니다.

## 목차

1. 실행 환경
2. 관제 스크립트 monitor.sh
3. Issue 1. OOM Crash
4. Issue 2. CPU Latency
5. Issue 3. Deadlock
6. 결과 요약

---

## 실행 환경

| 항목 | 내용 |
|---|---|
| OS | Ubuntu 26.04 LTS (WSL2, kernel 6.18.58.1-microsoft-standard-WSL2) |
| 실행 계정 | `agent-admin` (일반 사용자, uid=1001) |
| 실행 파일 | `$AGENT_HOME/agent-leak-app-x86` |
| 앱 로그 | `/var/log/agent-app/agent_app.log` |
| 관제 로그 | `/var/log/agent-app/monitor.log` |

B4-1에서 구성한 계정·디렉터리·권한 구조를 그대로 사용하고, 환경변수 3개를 추가했습니다. 기본값은 정상 동작 값으로 두고, 장애를 재현할 때만 실행 명령 앞에 값을 붙여 해당 실행에만 덮어썼습니다.

```bash
# /home/agent-admin/.bashrc
export AGENT_HOME=/home/agent-admin/agent-app
export AGENT_PORT=15034
export AGENT_UPLOAD_DIR=$AGENT_HOME/upload_files
export AGENT_KEY_PATH=$AGENT_HOME/api_keys
export AGENT_LOG_DIR=/var/log/agent-app
export MEMORY_LIMIT=512
export CPU_MAX_OCCUPY=50
export MULTI_THREAD_ENABLE=false
```

```bash
# 장애 재현 예시 (이번 실행에만 100이 적용됨)
MEMORY_LIMIT=100 ./agent-leak-app-x86; echo "exit code: $?"
```

---

## 관제 스크립트 monitor.sh

대상 프로세스 하나의 CPU 사용률과 물리 메모리(RSS)를 2초 간격으로 기록합니다.

```bash
$AGENT_HOME/bin/monitor.sh      # 2초 간격 (기본값)
$AGENT_HOME/bin/monitor.sh 5    # 5초 간격
```

| 설계 | 이유 |
|---|---|
| 스크립트 안에서 `while` + `sleep`으로 반복 | OOM은 약 12초, CPU 장애는 약 28초 만에 종료되어 최소 1분 간격인 cron으로는 증가 과정을 기록할 수 없음 |
| `pgrep -n -f agent-leak-app` | PyInstaller 앱은 부모(껍데기)와 자식(실제 작업) 프로세스 2개로 실행됨. 메모리가 실제로 늘어나는 자식(가장 나중에 뜬 프로세스)을 선택 |
| CPU는 `top -b -n 2 -d 0.5 -p PID` | `ps`의 %CPU는 프로세스 시작 이후 평균이라 급상승이 묻힘. top으로 0.5초 간격 2회 측정 후 두 번째 값 사용 |
| 메모리는 `ps -o rss=` | 실제 물리 메모리 사용량(KB) |
| 앱이 사라지면 `PROCESS GONE` 기록 후 종료 | 종료 시점을 시각과 함께 남김 |

기록 형식:

```
[YYYY-MM-DD HH:MM:SS] PID:<pid> CPU:<cpu>% MEM:<rss>MB
```

---

## [Bug] OOM Crash - 메모리 누수로 MemoryGuard가 프로세스를 강제 종료함

### 1. Description (현상 설명)

- **무엇이**: `agent-leak-app`이 실행 약 12초 만에 예고 없이 종료되었다.
- **언제**: 2026-12-09 21:33:37 시작, 21:33:49 종료
- **어떤 조건에서**: `MEMORY_LIMIT=100` (권장값 256MB 미만)
- **어떻게 관측했나**: monitor.sh에서 메모리가 3초마다 약 25MB씩 증가하다가 `PROCESS GONE`이 기록되었고, 셸에는 `Killed`, 종료 코드 `137`이 출력되었다.

### 2. Evidence & Logs (증거 자료)

**monitor.sh 관제 로그 (Before)**

```
===== MONITOR START (every 2s) =====
[2026-12-09 21:33:37] PID:70468 CPU:0.0% MEM:17MB
[2026-12-09 21:33:40] PID:70468 CPU:0.0% MEM:42MB
[2026-12-09 21:33:43] PID:70468 CPU:0.0% MEM:67MB
[2026-12-09 21:33:46] PID:70468 CPU:0.0% MEM:92MB
[2026-12-09 21:33:51] PROCESS GONE
```

![OOM Before monitor](images/oom-01-before-monitor.png)

**프로그램 실행 로그 핵심 구간**

```
[6/6] Verifying Mission Environment       [OK]
   ... MEMORY_LIMIT=100MB, CPU_MAX_OCCUPY=50%, MULTI_THREAD_ENABLE=False
 [ MEMORY ] Limit: 100MB           [ WARNING: Recommend Over 256MB ]

2026-12-09 21:33:39,911 [INFO] [MemoryWorker] Current Heap: 25MB
2026-12-09 21:33:43,061 [INFO] [MemoryWorker] Current Heap: 50MB
2026-12-09 21:33:46,184 [INFO] [MemoryWorker] Current Heap: 75MB
2026-12-09 21:33:49,304 [INFO] [MemoryWorker] Current Heap: 100MB
2026-12-09 21:33:49,304 [CRITICAL] [MemoryGuard] Memory limit exceeded (100MB >= 100MB) / (Recommend Over 256MB)
2026-12-09 21:33:49,304 [CRITICAL] [MemoryGuard] Self-terminating process 70468 to prevent system instability.

>>> [SYSTEM] SELF-TERMINATED (Memory Limit Exceeded) <<<

Killed                     MEMORY_LIMIT=100 ./agent-leak-app-x86
exit code: 137
```

![OOM Before app log](images/oom-02-before-applog.png)

### 3. Root Cause Analysis (원인 분석)

- **메모리 누수 패턴**: 앱의 `MemoryWorker`가 3초마다 Heap을 25MB씩 할당하고 해제하지 않았다. monitor.sh의 RSS도 17 → 42 → 67 → 92MB로 같은 간격과 폭으로 증가해, 앱 내부 수치와 OS가 관측한 실제 물리 메모리가 일치했다.
- **종료 주체**: Heap이 한도(100MB)에 도달하자 앱의 메모리 보호 정책 `MemoryGuard`가 프로세스를 스스로 종료했다. monitor.sh가 추적한 `PID:70468`과 로그의 `Self-terminating process 70468`이 같아, 관측한 프로세스가 바로 종료된 프로세스임을 확인했다.
- **종료 방식**: 종료 코드 `137 = 128 + 9`는 SIGKILL을 뜻한다. 정상 종료(0)나 일반 오류(1)가 아니라 kill 신호에 의한 강제 종료다. 앱이 이미 죽어 스스로 기록할 수 없으므로 셸이 `Killed`를 출력했다.
- **관련 OS 동작**: 프로세스가 해제하지 않은 메모리는 계속 물리 메모리를 점유한다. 제한이 없으면 시스템 전체 메모리가 고갈되어 커널의 OOM Killer가 임의의 프로세스를 종료하거나 스왑으로 인해 시스템 전체가 느려진다. `MemoryGuard`는 이를 막기 위해 앱 스스로 한도를 두고 먼저 종료하는 보호 장치다.

### 4. Workaround & Verification (조치 및 검증)

**조치**: `MEMORY_LIMIT`를 100에서 권장값 이상인 512로 올렸다(`.bashrc` 기본값으로 실행).

**After 실행 로그**

```
2026-12-11 14:54:12,258 [INFO] [MemoryWorker] Current Heap: 500MB
2026-12-11 14:54:15,307 [INFO] [MemoryWorker] Current Heap: 525MB
2026-12-11 14:54:15,307 [WARNING] [MemoryWorker] Memory Usage Reached Limit (525MB). Starting cleanup...
2026-12-11 14:54:15,339 [INFO] [System] Memory Cache Flushed. Process Stabilized.

>>> [SYSTEM] MEMORY RECOVERED (Cache Cleared) <<<
```

![OOM After monitor](images/oom-03-after-monitor.png)
![OOM After app log](images/oom-04-after-applog.png)

**Before & After 비교**

| 항목 | Before | After |
|---|---|---|
| 설정 | `MEMORY_LIMIT=100` | `MEMORY_LIMIT=512` |
| 메모리 추이 | 17 → 92MB 증가 후 종료 | 525MB 도달 시 캐시 정리 후 다시 작은 값부터 증가 (반복) |
| 결과 | 약 12초 만에 MemoryGuard 강제 종료 (exit 137) | 종료 없이 정상 동작, 수동 종료 |

한도를 충분히 확보하자 MemoryGuard가 종료시키기 전에 애플리케이션의 캐시 정리 로직이 먼저 동작해 프로세스가 생존했다.

**근본적 해결을 위한 추가 제안**

- 한도 상향은 **임시 조치**다. 메모리가 해제되지 않고 쌓이는 원인(누수) 자체는 그대로 남는다.
- 다 쓴 객체를 제때 해제하고, 캐시에는 크기 상한과 만료 정책을 둔다.
- 메모리 사용량을 지속적으로 관제해 한도의 일정 비율(예: 80%)에서 미리 경고한다.

---

## [Bug] CPU Latency - CPU 부하 상승으로 Watchdog이 프로세스를 종료함

### 1. Description (현상 설명)

- **무엇이**: `agent-leak-app`이 실행 약 28초 만에 종료되었다.
- **언제**: 2026-12-11 14:59:24 CpuWorker 시작, 14:59:52 종료
- **어떤 조건에서**: `CPU_MAX_OCCUPY=100` (권장값 50% 초과)
- **어떻게 관측했나**: 앱 로그에서 CPU Load가 3초마다 상승하다가 `CPU Threshold Violated!`와 `WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM)`이 출력되었고, 셸에는 `Terminated`, 종료 코드 `143`이 출력되었다.

### 2. Evidence & Logs (증거 자료)

**monitor.sh 관제 로그 (Before)**

```
[2026-12-11 14:59:22] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:25] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:28] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:31] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:33] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:36] PID:79489 CPU:4.0% MEM:18MB
[2026-12-11 14:59:39] PID:79489 CPU:8.0% MEM:18MB
[2026-12-11 14:59:42] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:44] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:47] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:50] PID:79489 CPU:0.0% MEM:18MB
[2026-12-11 14:59:53] PROCESS GONE
```

![CPU Before monitor](images/cpu-01-before-monitor.png)

**프로그램 실행 로그 핵심 구간**

```
 [ CPU    ] Limit: 100%  [ WARNING: Recommend Under 50% ]

2026-12-11 14:59:24,369 [INFO] [CpuWorker] Started. Maximum CPU Limit: 100%
2026-12-11 14:59:24,369 [INFO] [CpuWorker] Current Load: 5.00%
2026-12-11 14:59:27,485 [INFO] [CpuWorker] Current Load: 14.95%
2026-12-11 14:59:30,599 [INFO] [CpuWorker] Current Load: 16.61%
2026-12-11 14:59:33,716 [INFO] [CpuWorker] Current Load: 22.26%
2026-12-11 14:59:36,832 [INFO] [CpuWorker] Current Load: 24.98%
2026-12-11 14:59:39,949 [INFO] [CpuWorker] Current Load: 28.69%
2026-12-11 14:59:43,072 [INFO] [CpuWorker] Current Load: 35.94%
2026-12-11 14:59:46,188 [INFO] [CpuWorker] Current Load: 44.30%
2026-12-11 14:59:49,301 [INFO] [CpuWorker] Current Load: 45.52%
2026-12-11 14:59:52,417 [INFO] [CpuWorker] Current Load: 54.91%
2026-12-11 14:59:52,518 [CRITICAL] [CpuWorker] CPU Threshold Violated! (54.91%).

>>> [SYSTEM] WATCHDOG: INITIATING EMERGENCY ABORT (SIGTERM) <<<

Terminated                 CPU_MAX_OCCUPY=100 ./agent-leak-app-x86
exit code: 143
```

![CPU Before app log](images/cpu-02-before-applog.png)

### 3. Root Cause Analysis (원인 분석)

- **부하 상승 구간**: 앱 지표 `[CpuWorker] Current Load`가 28초 동안 5.00%에서 54.91%로 상승했다. 한도를 100%로 열어 두었기 때문에 앱 스스로 부하를 줄이지 않았다.
- **종료 주체**: 부하가 Watchdog 기준(약 50%)을 넘자 과점유 방지 정책 `Watchdog`이 SIGTERM으로 프로세스를 종료했다. 로그에 `CPU Threshold Violated!`와 `WATCHDOG ... (SIGTERM)`이 명시되어 있어, 오류로 인한 비정상 종료가 아니라 **의도된 시스템 보호 조치**임을 알 수 있다.
- **종료 방식**: 종료 코드 `143 = 128 + 15`는 SIGTERM이다. OOM 케이스의 SIGKILL(137)과 달리, 프로세스에 정리할 기회를 주는 종료 요청 신호다.
- **앱 지표와 OS 관측값의 차이**: 앱 로그의 Load는 55%까지 올랐지만 monitor.sh가 top으로 측정한 실제 CPU 사용률은 0~8%에 머물렀다. OOM의 Heap은 RSS와 일치했던 것과 달리, 이 앱의 CPU 부하는 실제 연산이 아닌 **시뮬레이션 지표**다. 따라서 이번 종료 판단은 OS 관측값이 아니라 앱 내부 지표를 기준으로 이루어졌다.
- **관련 OS 동작**: 실제 운영 환경에서 한 프로세스가 CPU를 과점유하면 스케줄러가 다른 프로세스에 줄 수 있는 CPU 시간이 줄어 시스템 전체의 응답이 느려진다. 이 앱은 시작 시 `nice=10`으로 우선순위를 낮추고(`ps`의 STAT에 `N` 표시), Watchdog으로 상한을 두어 다른 프로세스를 보호한다.

### 4. Workaround & Verification (조치 및 검증)

**조치**: `CPU_MAX_OCCUPY`를 100에서 권장값인 50으로 낮췄다(`.bashrc` 기본값으로 실행).

**After 실행 로그 (CpuWorker만 발췌)**

```
2026-12-11 15:03:43,820 [INFO] [CpuWorker] Started. Maximum CPU Limit: 50%
2026-12-11 15:03:43,821 [INFO] [CpuWorker] Current Load: 5.00%
2026-12-11 15:03:46,937 [INFO] [CpuWorker] Current Load: 11.56%
...
2026-12-11 15:04:11,880 [INFO] [CpuWorker] Current Load: 46.42%
2026-12-11 15:04:13,991 [INFO] [CpuWorker] Peak reached (50.00%). Starting cooldown...
2026-12-11 15:04:15,008 [INFO] [CpuWorker] Current Load: 50.00%
2026-12-11 15:04:18,125 [INFO] [CpuWorker] Current Load: 47.85%
...
2026-12-11 15:04:49,292 [INFO] [CpuWorker] Current Load: 5.12%
2026-12-11 15:04:51,395 [INFO] [CpuWorker] Cooldown complete (5.00%). Resuming load increase...
2026-12-11 15:04:52,400 [INFO] [CpuWorker] Current Load: 5.00%
2026-12-11 15:04:55,517 [INFO] [CpuWorker] Current Load: 14.72%
```

**After monitor.sh 로그 (발췌)**

```
[2026-12-11 15:03:41] PID:80307 CPU:0.0% MEM:17MB
[2026-12-11 15:03:52] PID:80307 CPU:11.8% MEM:118MB
[2026-12-11 15:04:22] PID:80307 CPU:14.0% MEM:368MB
[2026-12-11 15:04:42] PID:80307 CPU:0.0% MEM:518MB
[2026-12-11 15:04:44] PID:80307 CPU:0.0% MEM:18MB
[2026-12-11 15:04:55] PID:80307 CPU:4.0% MEM:93MB
[2026-12-11 15:04:58] PROCESS GONE    ← 수동 종료 (Ctrl + C)
```

![CPU After monitor](images/cpu-03-after-monitor.png)
![CPU After app log](images/cpu-04-after-applog.png)

**Before & After 비교**

| 항목 | Before | After |
|---|---|---|
| 설정 | `CPU_MAX_OCCUPY=100` | `CPU_MAX_OCCUPY=50` |
| 앱 Load 추이 | 5% → 54.91%로 계속 상승 | 50%에서 상승을 멈추고 5%까지 쿨다운 후 반복 |
| 결과 | 약 28초 만에 Watchdog이 SIGTERM으로 종료 (exit 143) | 1분 17초 동안 정상 동작, 수동 종료 |
| OS 관측 CPU | 0~8% | 0~14% |

한도를 Watchdog 기준 이하로 설정하자 앱이 스스로 부하를 조절(쿨다운)해 Watchdog이 개입하지 않았다.

**근본적 해결을 위한 추가 제안**

- 한도 조정은 **임시 조치**다. CPU를 많이 쓰는 작업 자체를 줄여야 한다.
- 무거운 연산은 작은 단위로 나눠 중간에 양보하거나, 별도 작업 큐로 분리해 처리 속도를 제한한다.
- 운영 환경에서는 cgroup(`systemd`의 `CPUQuota` 등)으로 프로세스 CPU 상한을 OS 수준에서 강제한다.
- 앱 내부 지표만 믿지 말고 OS 관측값(top 등)과 함께 관제해, 이번처럼 두 값이 어긋나는 경우를 찾아낸다.

---

## [Bug] Deadlock - 두 워커 스레드가 서로의 락을 기다리며 무응답 상태에 빠짐

### 1. Description (현상 설명)

- **무엇이**: `agent-leak-app`이 종료되지 않고 살아 있으나(PID 존재) CPU·메모리 변화가 없고 로그 기록도 멈춘 무응답 상태가 되었다.
- **언제**: 2026-12-11 16:24 실행, 16:24:12 이후 로그 기록 없음 (16:26:49 확인 시점까지 2분 37초간 정지)
- **어떤 조건에서**: `MULTI_THREAD_ENABLE=true`
- **어떻게 관측했나**: monitor.sh에서 같은 PID의 CPU 0.0%, MEM 값이 변하지 않고 반복 기록되었다. 프로세스가 죽지 않았으므로 `PROCESS GONE`은 기록되지 않았다.

### 2. Evidence & Logs (증거 자료)

**monitor.sh 관제 로그**: PID·CPU·MEM이 30초 이상 동일한 값으로 반복

![Deadlock Before monitor](images/dl-01-before-monitor.png)

**프로그램 실행 로그 (마지막 기록 지점)**

```
 [ THREAD ] Concurrency: True     [ WARNING ]
 >>> SYSTEM WARNING: POTENTIAL DEADLOCK IN CONCURRENT MODE.

[WARNING] [AgentWorker] Initializing concurrent transaction processors...
[WARNING] [System] CAUTION: Strict resource locking is enabled.
[INFO] [Worker-Thread-1] Process Started. Attempting to lock [Shared_Memory_A]...
[INFO] [AgentWorker][Worker-Thread-1] LOCK ACQUIRED: [Shared_Memory_A]. (Holding...)
[INFO] [AgentWorker][Worker-Thread-2] Process Started. Attempting to lock [Socket_Pool_B]...
[INFO] [AgentWorker] Waiting for worker threads to complete transactions...
[INFO] [AgentWorker][Worker-Thread-2] LOCK ACQUIRED: [Socket_Pool_B]. (Holding...)
[INFO] [AgentWorker][Worker-Thread-1] Need resource [Socket_Pool_B] to finish job.
[INFO] [AgentWorker][Worker-Thread-2] Need resource [Shared_Memory_A] to write logs.
2026-12-11 16:24:12,946 [INFO] [AgentWorker][Worker-Thread-2] WAITING for [Shared_Memory_A]... (Status: BLOCKED)
2026-12-11 16:24:12,947 [INFO] [AgentWorker][Worker-Thread-1] WAITING for [Socket_Pool_B]... (Status: BLOCKED)
```

![Deadlock Before app log](images/dl-02-before-applog.png)

**PID 존재 확인 (`ps -ef`)**

```
$ ps -ef | grep agent-leak
agent-a+   82397   77428  0 16:24 pts/7    00:00:00 ./agent-leak-app-x86
agent-a+   82398   82397  0 16:24 pts/7    00:00:00 ./agent-leak-app-x86
agent-a+   83515   77336  0 16:26 pts/6    00:00:00 grep --color=auto agent-leak
```

**스레드 상태 및 로그 정지 확인 (`ps -L`, `date`, `tail`)**

```
$ ps -L -o pid,lwp,stat,pcpu,rss,cmd -p 82398
    PID     LWP STAT %CPU   RSS CMD
  82398   82398 SNl+  0.0 18352 ./agent-leak-app-x86
  82398   82505 SNl+  0.0 18352 ./agent-leak-app-x86
  82398   82506 SNl+  0.0 18352 ./agent-leak-app-x86

$ date; tail -n 2 /var/log/agent-app/agent_app.log
Fri Dec 11 16:26:49 KST 2026
2026-12-11 16:24:12,946 [INFO] [AgentWorker][Worker-Thread-2] WAITING for [Shared_Memory_A]... (Status: BLOCKED)
2026-12-11 16:24:12,947 [INFO] [AgentWorker][Worker-Thread-1] WAITING for [Socket_Pool_B]... (Status: BLOCKED)
```

![Deadlock ps and threads](images/dl-04-before-threads.png)

### 3. Root Cause Analysis (원인 분석)

**증거 정리**

| 관찰 | 의미 |
|---|---|
| `ps -ef`에 PID 82397(부모), 82398(작업 프로세스) 존재 | 프로세스는 죽지 않고 살아 있음 |
| `ps -L`에 스레드 3개 (LWP 82398, 82505, 82506) | 메인 스레드 + 워커 스레드 2개 |
| 세 스레드 모두 STAT `S`, %CPU 0.0 | 모두 무언가를 **기다리며 잠든 상태**. 무한 루프였다면 `R`과 높은 CPU가 나왔을 것 |
| RSS 18352KB 고정, monitor.sh 값 반복 | 메모리 변화 없음 |
| 마지막 로그 16:24:12, 현재 16:26:49 | 2분 37초간 로그 기록 정지 |

STAT `SNl+`는 S(Sleeping, 대기), N(nice로 우선순위 낮춤), l(멀티스레드), +(포그라운드 실행)를 뜻한다.

**서로를 기다리는 구조 (로그 기반 추론)**

```
Worker-Thread-1:  [Shared_Memory_A] 보유  ──요청──▶  [Socket_Pool_B]
                          ▲                                  │
                          │                                보유
                        요청                                 │
                          │                                  ▼
Worker-Thread-2:  [Shared_Memory_A]  ◀──요청──  [Socket_Pool_B] 보유
```

- Thread-1은 `Shared_Memory_A`의 락을 쥔 채 `Socket_Pool_B`를 기다린다.
- Thread-2는 `Socket_Pool_B`의 락을 쥔 채 `Shared_Memory_A`를 기다린다.
- 메인 스레드는 `Waiting for worker threads to complete transactions...` 이후 두 워커가 끝나기를 기다린다.
- 어느 쪽도 락을 놓지 않으므로 아무도 진행하지 못한다. 락을 기다리는 스레드는 OS가 재워 두기 때문에 CPU를 쓰지 않고 `S` 상태로 남는다.

**교착상태 4대 조건 충족 여부**

| 조건 | 이번 상황 |
|---|---|
| 상호 배제 (Mutual Exclusion) | 각 자원의 락은 한 번에 한 스레드만 획득 가능 (`Strict resource locking is enabled`) |
| 점유 대기 (Hold and Wait) | 각 스레드가 락 하나를 쥔 채(`Holding...`) 다른 락을 요청 |
| 비선점 (No Preemption) | 다른 스레드가 쥔 락을 강제로 빼앗을 수 없음 |
| 순환 대기 (Circular Wait) | Thread-1 → B → Thread-2 → A → Thread-1 |

네 조건이 모두 성립해 교착상태가 발생했다.

### 4. Workaround & Verification (조치 및 검증)

**조치**: `MULTI_THREAD_ENABLE`을 true에서 false로 바꿨다(`.bashrc` 기본값으로 실행).

**After 실행 로그**: 스케줄러가 작업을 하나씩 순서대로 실행해 모두 완료

```
 [ THREAD ] Concurrency: False     [ OK ]

[INFO] [Scheduler] Task Scheduler Initialized.
[INFO] [Scheduler] Registered Tasks: ['Thread-A', 'Thread-B', 'Thread-C']
[INFO] [Scheduler] Starting task execution...
[INFO] [Thread-B] Task Started. Calculating... (20%)
...
[INFO] [Thread-B] Task Completed. (100%)
[INFO] [Thread-C] Task Started. Calculating... (20%)
...
[INFO] [Thread-C] Task Completed. (100%)
[INFO] [Thread-A] Task Started. Calculating... (20%)
...
[INFO] [Thread-A] Task Completed. (100%)
[INFO] [Scheduler] All tasks completed.
```

![Deadlock After monitor](images/dl-05-after-monitor.png)
![Deadlock After app log](images/dl-06-after-applog.png)

**Before & After 비교**

| 항목 | Before | After |
|---|---|---|
| 설정 | `MULTI_THREAD_ENABLE=true` | `MULTI_THREAD_ENABLE=false` |
| 작업 방식 | 워커 2개가 동시에 락을 하나씩 획득 | 작업을 하나씩 순서대로 실행 |
| 로그 | 16:24:12 `BLOCKED` 이후 정지 | `All tasks completed` 후 계속 기록 |
| monitor.sh | CPU·MEM 값 고정 | MEM 값이 계속 변화 |
| 결과 | 무응답 상태로 계속 대기 | 정상 동작, 수동 종료 |

작업을 순차 실행하면 두 스레드가 락을 엇갈려 쥐는 상황 자체가 생기지 않아 순환 대기가 사라졌다.

**근본적 해결을 위한 추가 제안**

- 단일 스레드 전환은 동시성의 이점을 포기하는 **임시 조치**다.
- **락 획득 순서 통일**: 모든 스레드가 `Shared_Memory_A → Socket_Pool_B` 순서로만 락을 잡도록 하면 순환 대기 조건이 깨져 멀티스레드를 유지하면서 교착상태를 막을 수 있다.
- **타임아웃과 재시도**: 순서를 맞추기 어려운 구간은 락 획득에 타임아웃을 두고, 실패하면 보유한 락을 놓은 뒤 다시 시도한다.
- **락 범위 최소화**: 락을 쥔 채 다른 락을 기다리는 구조를 피하고, 꼭 필요한 짧은 구간에만 락을 건다.

---

## 결과 요약

| 장애 | 재현 설정 | 종료/정지 방식 | 조치 | 조치 후 |
|---|---|---|---|---|
| OOM | `MEMORY_LIMIT=100` | 약 12초 후 MemoryGuard 자가 종료 (SIGKILL, 137) | `MEMORY_LIMIT=512` | 캐시 정리 후 생존 |
| CPU | `CPU_MAX_OCCUPY=100` | 약 28초 후 Watchdog 종료 (SIGTERM, 143) | `CPU_MAX_OCCUPY=50` | 쿨다운하며 생존 |
| Deadlock | `MULTI_THREAD_ENABLE=true` | 프로세스 생존, 스레드 전부 대기(S), 로그 정지 | `MULTI_THREAD_ENABLE=false` | 작업 순차 완료 |

세 조치 모두 환경변수로 증상을 막는 **임시 조치**이며, 근본 해결은 각각 메모리 해제, 부하 분산, 락 순서 통일처럼 코드 수준에서 이루어져야 한다.