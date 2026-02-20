# Claude Code Windows 11 Taskbar Notification

Claude Code(WSL)에서 작업 완료 시 Windows 11 작업표시줄 깜박임, 뱃지, 토스트 알림을 표시합니다.

![Windows 11](https://img.shields.io/badge/Windows%2011-0078D4?style=flat&logo=windows11&logoColor=white)
![WSL2](https://img.shields.io/badge/WSL2-FCC624?style=flat&logo=linux&logoColor=black)

## Features

- 작업표시줄 아이콘 깜박임 (주황색)
- 빨간 점 뱃지 오버레이
- 토스트 알림 (클릭 시 해당 창으로 포커스 전환)
- 해당 창 전환 시 자동 읽음 처리
- Windows Terminal, VS Code, IntelliJ 등 멀티 터미널/IDE 지원

## Quick Start

### 1. 이 레포를 클론

```bash
git clone <repo-url>
```

### 2. Claude Code에게 설치 요청

클론한 디렉토리에서 Claude Code를 실행하고 다음과 같이 요청:

```
SETUP.md를 읽고 내 환경에 맞게 자동으로 설치해줘
```

### 3. 끝

Claude Code가 알아서 다 해줍니다.

## Requirements

- Windows 11 + WSL2
- Claude Code (WSL 내)
- `jq` (WSL 내)

## Troubleshooting

Claude Code에게 물어보세요:

```
알림이 안 되는데 SETUP.md의 디버그 섹션 보고 원인 파악해줘
```
