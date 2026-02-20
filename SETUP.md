# Claude Code Windows 11 Taskbar Notification

WSL 환경의 Claude Code에서 작업 완료 시 Windows 11 작업표시줄에 알림을 표시하는 시스템.

## 기능

- **작업표시줄 깜박임**: 알림 발생 시 해당 터미널/IDE 아이콘이 주황색으로 깜박임
- **뱃지 오버레이**: 빨간 원 + 흰색 점 아이콘이 작업표시줄에 표시
- **토스트 알림**: Windows 알림 센터에 Claude 로고와 함께 메시지 표시
- **토스트 클릭 → 포커스 전환**: 클릭하면 알림이 발생한 창이 포그라운드로 이동
- **자동 읽음 처리**: 해당 창을 포그라운드로 가져오면 뱃지/깜박임 자동 해제
- **멀티 윈도우 지원**: 여러 터미널/IDE 창에서 독립적으로 동작

## 지원 환경

| 터미널/IDE | 창 감지 방식 |
|-----------|------------|
| Windows Terminal | 토큰 기반 (타이틀 매칭) |
| VS Code 통합 터미널 | 환경변수 또는 부모 프로세스 체인 |
| IntelliJ 통합 터미널 | 환경변수 또는 부모 프로세스 체인 |
| 기타 터미널 | 부모 프로세스 체인 자동 감지 |

## 필요 조건

- Windows 11 + WSL2
- PowerShell 5.1+ (Windows 기본 포함)
- .NET Framework 4.x (Windows 기본 포함)
- `jq` (WSL 내)
- BurntToast PowerShell 모듈

## 설치 (Claude Code에게 이 섹션을 읽고 실행하도록 요청)

> 아래는 Claude Code가 자동으로 세팅할 수 있도록 작성된 단계별 지침입니다.
> Claude Code에게 "이 SETUP.md를 읽고 자동으로 세팅해줘"라고 요청하세요.

### Step 1: 필수 패키지 설치

**WSL 내:**
```bash
sudo apt install -y jq
```

**Windows PowerShell (관리자 아님):**
```powershell
Install-Module BurntToast -Scope CurrentUser -Force
```

### Step 2: 스크립트 배치

이 레포의 `scripts/` 폴더를 Windows 파일시스템에 복사한다.
권장 위치: `C:\Users\<USERNAME>\claude-notify\scripts\`

```bash
# WSL 내에서 실행 — <USERNAME>을 자신의 Windows 사용자 이름으로 변경
WIN_USER="<USERNAME>"
DEST="/mnt/c/Users/$WIN_USER/claude-notify/scripts"
mkdir -p "$DEST"
cp scripts/* "$DEST/"
```

> Windows 사용자 이름 확인: WSL에서 `cmd.exe /c "echo %USERNAME%" 2>/dev/null | tr -d '\r'`

### Step 3: activate-terminal.exe 컴파일

```bash
WIN_USER="<USERNAME>"
powershell.exe -Command "& \"\$env:windir\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe\" /nologo /optimize /out:'C:\\Users\\$WIN_USER\\claude-notify\\scripts\\activate-terminal.exe' 'C:\\Users\\$WIN_USER\\claude-notify\\scripts\\activate-terminal.cs'"
```

### Step 4: notify-windows.sh 경로 수정 및 배치

`scripts/notify-windows.sh` 파일 상단의 `SCRIPTS_DIR` 변수를 자신의 경로로 수정한다:

```bash
SCRIPTS_DIR='C:\Users\<USERNAME>\claude-notify\scripts'
```

그리고 Claude Code hook 파일로 복사:

```bash
WIN_USER="<USERNAME>"
cp scripts/notify-windows.sh ~/.claude/notify-windows.sh
# SCRIPTS_DIR 경로 수정
sed -i "s/<USERNAME>/$WIN_USER/g" ~/.claude/notify-windows.sh
chmod +x ~/.claude/notify-windows.sh
```

### Step 5: Claude Code 설정

`~/.claude/settings.json`에 Notification hook을 등록한다.

이미 파일이 있다면 `hooks.Notification` 부분만 추가:

```json
{
  "hooks": {
    "Notification": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "~/.claude/notify-windows.sh"
          }
        ]
      }
    ]
  }
}
```

### Step 6: 동작 확인

```bash
echo '{"notification_type":"Task Complete","message":"setup test"}' | ~/.claude/notify-windows.sh
```

확인 사항:
- [ ] 작업표시줄 아이콘 깜박임
- [ ] 빨간 점 뱃지 표시
- [ ] 토스트 알림 표시
- [ ] 토스트 클릭 시 해당 창으로 포커스 전환
- [ ] 해당 창으로 전환 시 뱃지/깜박임 자동 해제

## 파일 구조

```
claude-notify/
├── SETUP.md                          # 이 문서
└── scripts/
    ├── notify-windows.sh             # 진입점 (WSL → ~/.claude/에 복사)
    ├── taskbar-flash.ps1             # 뱃지/깜박임 설정 + 워처 시작
    ├── taskbar-watch.ps1             # WinEventHook 기반 포그라운드 감지 워처
    ├── toast-focus.ps1               # BurntToast 토스트 + 프로토콜 핸들러 등록
    ├── activate-terminal.cs          # 포커스 전환 exe 소스 코드
    └── claude-logo.png               # 토스트 아이콘 (선택)
```

| 파일 | 역할 |
|------|------|
| `notify-windows.sh` | Claude Code hook에서 호출되는 진입점. 토스트와 뱃지 스크립트를 백그라운드로 실행 |
| `taskbar-flash.ps1` | 토큰/EnumWindows/부모프로세스 체인으로 HWND 감지, 뱃지+깜박임 적용, 워처 시작 |
| `taskbar-watch.ps1` | `WinEventHook(EVENT_SYSTEM_FOREGROUND)` — 포그라운드 전환 시 자동 ACK. 단일 인스턴스(뮤텍스) |
| `toast-focus.ps1` | BurntToast로 토스트 알림 표시. `claude-focus:` 프로토콜 핸들러 자동 등록 |
| `activate-terminal.exe` | 토스트 클릭 시 `claude-focus:<hwnd>` URL을 받아 해당 창을 포그라운드로 전환 |

## 동작 원리

```
Claude Code 작업 완료
    │
    ▼
notify-windows.sh (WSL)
    ├─► toast-focus.ps1 → 토스트 알림 (BurntToast)
    │                      클릭 시 claude-focus: 프로토콜
    │                      → activate-terminal.exe → 창 포커스 전환
    │
    └─► taskbar-flash.ps1 → 뱃지 + 깜박임 설정
         │
         └─► taskbar-watch.ps1 (없으면 시작)
              WinEventHook으로 포그라운드 변화 감지
              → 해당 창 전환 시 뱃지/깜박임 해제
              → 모든 알림 확인 시 워처 자동 종료
```

### HWND 감지 우선순위

1. **토큰 매칭** — 터미널 타이틀에 고유 토큰 삽입 → EnumWindows로 매칭 (Windows Terminal 전용)
2. **ProcessName + EnumWindows** — 알려진 프로세스명의 visible 윈도우 검색
3. **부모 프로세스 체인** — `CreateToolhelp32Snapshot`으로 PowerShell → wsl.exe → IDE 순 조상 추적

### 상태 파일 위치

`%LOCALAPPDATA%\claude-notify\`

| 파일 | 용도 |
|------|------|
| `pending-<GroupKey>-<HWND>.json` | 미확인 알림 상태 |
| `watcher.lock` | 워처 PID (단일 인스턴스 보장) |
| `debug.log` | 디버그 로그 |

## 디버그

```powershell
# 디버그 로그 확인
Get-Content "$env:LOCALAPPDATA\claude-notify\debug.log" -Tail 30

# 미확인 알림 파일 확인
Get-ChildItem "$env:LOCALAPPDATA\claude-notify\pending-*.json"

# 워처 프로세스 확인
$watcherPid = Get-Content "$env:LOCALAPPDATA\claude-notify\watcher.lock"
Get-Process -Id $watcherPid -ErrorAction SilentlyContinue

# 수동 정리 (뱃지가 안 사라질 때)
Remove-Item "$env:LOCALAPPDATA\claude-notify\pending-*.json" -Force
```

## 제거

```powershell
# 프로토콜 핸들러 제거
Remove-Item 'HKCU:\SOFTWARE\Classes\claude-focus' -Recurse -Force

# 상태 파일 제거
Remove-Item "$env:LOCALAPPDATA\claude-notify" -Recurse -Force
```

```bash
# WSL 내 hook 제거
rm ~/.claude/notify-windows.sh
# settings.json에서 hooks.Notification 섹션 수동 제거
```
