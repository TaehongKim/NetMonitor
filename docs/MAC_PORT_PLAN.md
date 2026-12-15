# NetMonitor for Mac — 개발 계획 (Swift 네이티브 메뉴바 앱)

작성일 2026-12-09 · 기준: Windows판 v1.3.0 (`main`) · 목표: **현재 Windows 기능 전부를 내 Mac에서 쓸 수 있게 한다**

> 이 문서는 계획이다. 코드는 아직 한 줄도 만들지 않았고, macOS 쪽 동작(라우팅 명령, 권한, 연결 목록, SSID)은
> Mac에서 직접 확인하기 전까지 **가정**이다. 가정이 틀릴 수 있는 곳은 `[스파이크]`로 표시하고 0단계에서 먼저 검증한다.

---

## 1. 전제와 확정할 것

| 항목 | 계획의 가정 | 확인 방법 / 결정 시점 |
|---|---|---|
| 배포 대상 | 본인 Mac 1대 (공증·App Store 없음) | 확정 |
| 언어/UI | Swift 5.9+, SwiftUI + AppKit(NSStatusItem), Swift Charts | Mac에서 `swift --version` |
| 최소 macOS | **15 (Sequoia)** — 사용자 Mac이 15.7.9 (**확정**). Charts, SMAppService, `MenuBarExtra` 사용 | 브랜치 00에서 `sw_vers`로 재확인만 |
| 빌드 도구 | **Xcode 설치됨 (확정)**. SwiftPM + 셸 스크립트로 .app을 조립하고 `xcodebuild`로도 빌드 가능하게 유지 | 확정 |
| 서명 | ad-hoc (`codesign -s -`) 또는 Xcode의 무료 Apple ID 자동 서명(Apple Development). Developer ID/공증 안 함 | 헬퍼 설치 방식(브랜치 11)에 영향 → 스파이크 5 |
| 헬퍼 설치 시 관리자 암호 | 설치 때 1회 입력 (**확정**: 문제 없음) | 확정 → 브랜치 11은 root 데몬 방식으로 진행 |
| UI 언어 | **한국어 + 영어** (**확정**). 문자열은 처음부터 String Catalog(`Localizable.xcstrings`)로 관리, 시스템 언어를 따름 | 브랜치 03부터 적용 |
| 개발 장소 | **Mac에서 직접 개발·빌드** (이 Windows PC에서는 Swift를 빌드할 수 없음) | 확정 |
| 샌드박스 | 끔 (`route`, `netstat`, `networksetup` 실행과 전체 소켓 조회가 필요) | 확정 |

Mac에서 먼저 돌려볼 명령 (브랜치 00에서 결과를 `docs/mac-env.md`에 기록):
`sw_vers`, `swift --version`, `xcode-select -p`, `networksetup -listallhardwareports`, `netstat -rn -f inet`, `scutil --nwi`

---

### 확정된 사용 시나리오

> **지정한 Wi-Fi 하나를 메인으로 쓰고, 나머지 네트워크(유선·USB·테더링 등)는 라우팅 규칙으로 정한 목적지만 보낸다.**

계획에 미치는 영향:
- 메인 Wi-Fi = Windows판의 "기본 인터페이스 고정"에 해당한다. 따라서 **브랜치 14(기본 인터페이스 고정)를 선택 기능이 아닌 핵심 기능**으로 올리고, `mac-v0.5.0`은 13과 14가 모두 끝난 뒤에 붙인다.
- 규칙의 보낼 어댑터 후보는 메인 Wi-Fi를 제외한 어댑터가 기본으로 보이게 하고, 메인 Wi-Fi가 끊기면 시스템이 다른 어댑터로 기본 경로를 넘기는 동작을 막지 않는다 (규칙 라우트만 영향).
- 메인 Wi-Fi를 **SSID가 아니라 어댑터(MAC)** 로 지정한다. SSID는 바뀔 수 있고, 어댑터 교체 추적(브랜치 15)이 이 지정을 따라간다.
- 신호등의 "무료/유료" 개념과 별개로, 메뉴바에 `메인: Wi-Fi (SSID)` 상태를 보여준다.
- macOS 15 Sequoia의 **로컬 네트워크 개인정보 권한**이 DNS 조회·라우트 조회에 영향을 주는지 스파이크 8에서 확인한다.

---

## 2. 기능 대응표 (Windows → Mac, 전부 포함)

| # | Windows 기능 | Windows 구현 | Mac 구현 | 브랜치 |
|---|---|---|---|---|
| 1 | 어댑터 목록·MAC·가상 어댑터 판별·유선/무선·USB 판별 | `NetworkInterface`, 설명 문자열 | SystemConfiguration (`SCNetworkInterface`), `getifaddrs`, IOKit | 01 |
| 2 | 어댑터별 송수신 속도(1초), 60초 이력, 누적량 | .NET 통계 | `sysctl NET_RT_IFLIST2` (64비트 카운터) | 02 |
| 3 | 트레이 상주, 툴팁에 전체 ↓/↑, 창 닫으면 숨김, 우클릭 메뉴 | `NotifyIcon` | `NSStatusItem` + 팝업 메뉴, 메뉴바에 속도 텍스트(선택) | 03 |
| 4 | 로그인 시 자동 시작 | 레지스트리 Run 키 | `SMAppService.mainApp` | 03 |
| 5 | 송수신 그래프 (수신 실선/송신 점선) + 하단 어댑터 상세 표 | GDI 패널 | Swift Charts + 표 (**실제 어댑터가 위, 가상 어댑터가 아래**) | 04 |
| 6 | 어댑터별 접속 Wi-Fi 이름(SSID) | `wlanapi` | CoreWLAN + 위치 권한 `[스파이크]` | 05 |
| 7 | 연결 탭: TCP 연결·프로세스·PID·원격주소·상태·사용 어댑터·적용 규칙, 어댑터 필터, 3초 갱신 | `iphlpapi` TCP 테이블 | `netstat -anv` 또는 libproc `[스파이크]` | 06 |
| 8 | 설정 탭: 무료/유료 어댑터(MAC 기준), 임계 속도, 첫 실행 시 설정 탭 | JSON | JSON (같은 스키마) | 07 |
| 9 | 신호등 아이콘(초록/노랑/빨강), 3초 유료 판정, 풍선 알림 | `NotifyIcon` | 메뉴바 아이콘 색 + `UNUserNotificationCenter` | 08 |
| 10 | DNS 서버를 골라 IP 조회(A 레코드 전체, 응답시간) | 직접 만든 UDP DNS 클라이언트 | 같은 와이어 포맷을 Swift로 이식 | 09 |
| 11 | 목적지별 라우팅: 도메인→IP 전체, 우선순위 목록(첫 연결 어댑터), 현재 게이트웨이 추적, 사라진 IP 정리, 검증 | `WifiRoute.ps1` + `netsh` | `route` 호스트 라우트 + SCDynamicStore 게이트웨이 조회 | 10 |
| 12 | 관리자 권한 필요 작업 | UAC 재실행 | root LaunchDaemon + XPC (암호는 설치 때 1회) | 11 |
| 13 | 자동 동기화 (2분 + 로그온/부팅) | 예약 작업 | 네트워크 변경 이벤트 + 120초 타이머 + 부팅/깨어남 | 12 |
| 14 | 규칙 탭: 추가(도메인/고정 IP, DNS, IP 조회, ▲▼ 우선순위), 삭제, 단일·복수 변경(더블클릭), 전체 일괄 이동, "변경 중" 메시지, 실제 경로 열 | WinForms | SwiftUI | 13 |
| 15 | 기본 인터페이스 고정/해제 | 인터페이스 메트릭 | `networksetup -ordernetworkservices` (원래 순서 저장·복원) | 14 |
| 16 | 어댑터 교체 자동 추적 (10초 폴링, MAC 시드, 기본 고정·규칙 이전, 알림) | `AdapterWatch` | 동일 로직 이식 | 15 |
| 17 | `--demo` 모드 (예시 데이터, MAC 가림), 스크린샷 | 있음 | 동일 | 16 |
| 18 | 설치/제거 스크립트, 패키징 | `install.ps1` 등 | `install.sh`, `uninstall.sh`, `.app` zip | 16 |
| 19 | 규칙 파일 호환 | `WifiRoute.config.json` | 같은 스키마 + Mac 전용 선택 필드 | 10 |

Windows와 **의미가 달라지는 부분** (문서와 UI에 명시):

- `Metric`: macOS 라우트는 Windows식 메트릭으로 경로를 고르지 않는다. 필드는 호환을 위해 유지하되 동작에는 영향이 없다 (호스트 라우트 `/32`는 최장 접두사 일치로 항상 이긴다).
- 라우트 영속성: macOS 라우트는 재부팅하면 사라진다. Windows의 `store=persistent` 대신 **부팅·깨어남·네트워크 변경 때마다 재적용**하는 방식으로 같은 결과를 낸다.
- 기본 인터페이스 고정: Windows는 메트릭 재설정, Mac은 **네트워크 서비스 순서 변경**이다. 시스템 설정에 영속적으로 남으므로 고정 전 원래 순서를 저장하고 해제 시 복원한다.

---

## 3. 저장소·브랜치 전략

```
main                     Windows판 (v1.3.0, 건드리지 않음)
└─ mac/develop           Mac 통합 브랜치 (main에서 분기)
   ├─ mac/00-scaffold
   ├─ mac/00-spikes
   ├─ mac/01-adapters ... mac/16-polish-release   (각각 mac/develop로 PR)
```

- **디렉터리**: Windows 파일은 루트에 그대로 두고 Mac 코드는 `mac/` 아래에만 추가한다. 이동이 없으니 Windows 빌드(`build.ps1`)와 충돌하지 않는다.
- **PR 규칙**: 기능 브랜치 → `mac/develop` (squash merge). `swift build && swift test` 통과와 해당 브랜치의 수동 점검표를 모두 만족해야 병합한다.
- **태그**: `mac-v0.1.0`(브랜치 08 후, 모니터링만) → `mac-v0.5.0`(브랜치 13·14 후, 라우팅 + 메인 Wi-Fi) → `mac-v1.0.0`(브랜치 16 후). Windows 태그 `v1.x`와 이름 공간을 분리한다.
- **최종 병합**: `mac-v1.0.0` 시점에 `mac/develop`를 `main`에 병합한다. Mac 파일만 추가되므로 충돌이 없다. 루트 `README.md`에는 링크 한 줄만 추가한다.
- **CI (브랜치 00)**: GitHub Actions `macos-latest`에서 `swift build && swift test`, 경로 필터 `mac/**`. Windows용 변경에는 반응하지 않는다.
- **커밋**: 영어 한 줄 요약 + 필요 시 본문. 헬퍼·라우팅 변경은 롤백이 쉽도록 작은 커밋으로 나눈다.

### 소스 구조

```
mac/
  Package.swift
  Sources/
    NetMonitorCore/      어댑터, 속도, 연결, DNS, 규칙/라우트 엔진, 설정, AdapterWatch (UI 의존 없음)
    NetMonitorApp/       NSStatusItem, 창, 4개 탭 (SwiftUI)
    NetMonitorHelper/    root LaunchDaemon (XPC 서버, 라우트·서비스 순서 변경)
    nmroute/             CLI (WifiRoute.ps1의 -Status/-Sync/-AddTarget... 대응, 디버깅·스크립트용)
  Tests/NetMonitorCoreTests/   파서·DNS·규칙 매칭·엔진 (가짜 백엔드)
  Resources/             Info.plist(LSUIElement=1), launchd plist, 아이콘
  scripts/               build-app.sh, install.sh, uninstall.sh, package.sh
```

핵심 설계 원칙: **엔진은 `RouteBackend` 프로토콜 뒤에 둔다.** 실제 `route` 호출은 백엔드 한 곳에만 두고, 테스트와 `--dry-run`은 가짜 백엔드를 쓴다. Windows에서 `WifiRoute.ps1`이 하던 일(해석→게이트웨이 조회→라우트 쓰기→검증)을 순수 로직으로 분리해 Mac에서 안전하게 시험할 수 있게 한다.

---

## 4. 브랜치별 상세 계획

크기: S(반나절 내외) / M(1~2일) / L(3일 이상). 실제 시간은 Mac 환경 확인 후 다시 잡는다.

### 브랜치 00 — `mac/00-scaffold` (S)
- **목표**: 빈 메뉴바 앱이 뜨고, 테스트와 CI가 돈다.
- **작업**: `mac/` SwiftPM 구조, `Info.plist`(`LSUIElement=1`), `scripts/build-app.sh`(.app 조립 + ad-hoc 서명), GitHub Actions, `docs/mac-env.md`에 환경 정보 기록.
- **완료 기준**: `scripts/build-app.sh` 실행 → 메뉴바에 아이콘, "종료" 동작. `swift test`와 CI 통과.

### 브랜치 00b — `mac/00-spikes` (M, 00과 병렬) `[스파이크]`
계획의 가정이 맞는지 **버릴 코드**로 먼저 확인하고 결과를 `docs/mac-spikes.md`에 쓴다. 결과에 따라 아래 브랜치의 구현 방식을 확정한다.
1. **SSID**: CoreWLAN `CWWiFiClient`로 SSID가 읽히는가, 위치 권한 프롬프트가 뜨는가, 권한 거부 시 동작. (`networksetup -getairportnetwork`는 최근 macOS에서 동작이 불안정하다고 알려져 있어 대안으로만 확인)
2. **연결 목록**: `netstat -anv -p tcp`가 일반 권한에서 모든 프로세스의 PID를 주는가 vs libproc(`proc_pidfdinfo`)가 내 사용자 프로세스만 보이는가. 속도 차이.
3. **라우트 의미**: 실제 Mac에서 `sudo route -n add -host <IP> <게이트웨이>`로 호스트 라우트를 만들고 `route -n get <IP>`가 그 인터페이스를 가리키는지, 삭제·재부팅 후 소멸 확인. 유선(PC 직결 `10.50.0.0/24` 포함)과 Wi-Fi가 동시에 있을 때 동작. **기본 경로는 절대 건드리지 않는다.**
4. **게이트웨이 조회**: SCDynamicStore `State:/Network/Interface/enX/IPv4`의 `Router` 값으로 인터페이스별 게이트웨이를 얻을 수 있는가.
5. **특권 헬퍼**: ad-hoc/무료 인증서 서명으로 `SMAppService.daemon`이 등록되는가 vs 설치 스크립트가 `/Library/LaunchDaemons`에 직접 plist를 두는 방식. 어느 쪽이 암호 입력 1회로 끝나는가.
6. **서비스 순서**: `networksetup -ordernetworkservices`가 sudo 없이 되는지, 변경이 기본 경로에 미치는 영향.
7. **MAC 무작위화**: Wi-Fi 사설 주소가 켜진 경우 어댑터 식별용 MAC으로 무엇을 써야 하는가 (영구 하드웨어 주소 `SCNetworkInterfaceGetHardwareAddressString`).
8. **macOS 15 로컬 네트워크 권한**: 앱이 사설 IP(공유기 DNS, 직결 `10.50.0.0/24` 등)로 UDP/TCP를 보낼 때 권한 프롬프트가 뜨는가, 거부하면 DNS 조회·연결 조회가 막히는가. `Info.plist`의 `NSLocalNetworkUsageDescription` 필요 여부.
9. **메인 Wi-Fi + 보조 어댑터 동시 사용**: Wi-Fi를 서비스 순서 1순위로 두고 유선/USB 어댑터를 함께 연결했을 때, 보조 어댑터의 `Router` 값이 SCDynamicStore에 정상 노출되고 호스트 라우트가 의도대로 그 어댑터로 나가는가.
- **완료 기준**: 9개 항목 각각 "된다/안 된다/대안"이 문서에 기록됨.

### 브랜치 01 — `mac/01-adapters` (M) · 선행: 00
- **작업**: `AdapterInfo`(BSD 이름 `enX`, 서비스 이름, 표시 이름, MAC, IPv4, 게이트웨이, 상태, 유선/무선, USB 여부, 물리/가상 여부). 가상 판별은 SCNetworkInterface 타입(브리지, VPN, Thunderbolt Bridge)과 이름 접두사(`utun`, `awdl`, `llw`, `bridge`, `vmnet`, `vnic` 등)로 한다. 이름이 아닌 **MAC이 안정 식별자**라는 Windows판 원칙을 유지.
- **테스트**: `getifaddrs`/SC 출력을 담은 fixture로 분류 테스트.
- **완료 기준**: `nmroute adapters`가 내 Mac의 어댑터를 올바르게 분류해 출력.

### 브랜치 02 — `mac/02-throughput` (M) · 선행: 01
- **작업**: `sysctl(NET_RT_IFLIST2)`로 인터페이스별 **64비트** 바이트 카운터 읽기(32비트 `if_data`는 4GB에서 넘침). 1초 샘플, 60초 링버퍼, 누적량, 카운터 리셋/감소 보정, 어댑터별 색 배정(Windows `Series` 대응).
- **테스트**: 샘플 시퀀스로 속도 계산, 카운터 감소·어댑터 추가/제거 케이스.
- **완료 기준**: CLI에서 1초마다 어댑터별 ↓/↑ 출력, `iftop`/활동 상태 보기와 대략 일치.

### 브랜치 03 — `mac/03-menubar-shell` (M) · 선행: 00, 02
- **작업**: `NSStatusItem`(아이콘 + 선택적 `↓1.2M ↑0.3M` 텍스트), 메뉴(창 열기, 자동 시작, 종료), 메인 창 4탭 뼈대(연결/그래프/규칙/설정), **모든 문자열을 String Catalog(한국어·영어)로 시작**, 창을 닫으면 숨김, 툴팁에 전체 속도, `--demo`·`--tray` 인자, `SMAppService.mainApp` 자동 시작.
- **완료 기준**: 로그인 시 창 없이 메뉴바로 시작, 메뉴에서 자동 시작 토글이 시스템 설정 "로그인 항목"에 반영.

### 브랜치 04 — `mac/04-graph-tab` (M) · 선행: 02, 03
- **작업**: Swift Charts로 어댑터별 수신(실선)·송신(점선) 60초 그래프, 하단 상세 표(어댑터, 네트워크, ↓/↑ 현재, 누적 ↓/↑, 설명). **표 정렬은 실제(물리) 어댑터가 위, 가상 어댑터가 아래.** 활성 어댑터만 표시. 1초 갱신, 탭이 안 보일 때는 갱신 중지.
- **완료 기준**: Windows판 그래프 탭과 같은 정보가 보인다.

### 브랜치 05 — `mac/05-wifi-ssid` (S~M) · 선행: 01, 00b
- **작업**: 스파이크 결과에 따라 CoreWLAN 기반 SSID 조회, 위치 권한 요청 흐름(`NSLocationUsageDescription`), 권한 거부 시 안내 문구, SSID 변경 감지. 어댑터 이름 뒤에 `Wi-Fi (Office)` 형태로 모든 탭에 표시하는 공용 함수.
- **완료 기준**: 그래프 표·설정 탭에 SSID 표시, 다른 SSID로 옮기면 바로 갱신, 권한 거부 시 크래시 없이 `-`.

### 브랜치 06 — `mac/06-connections-tab` (M) · 선행: 01, 03
- **작업**: 스파이크에서 고른 방식으로 TCP 연결 수집(프로세스명, PID, 로컬/원격, 상태). 로컬 주소로 어댑터 매핑, 어댑터 필터 콤보, 3초 갱신(백그라운드 스레드, UI는 메인 스레드), 정렬. "적용 규칙" 열은 브랜치 13에서 채움 (자리만 만든다).
- **한계 명시**: Windows판과 같이 IPv4 TCP 중심. 일반 권한에서 안 보이는 시스템 프로세스가 있으면 표에 `-`로 표시하고 README에 적는다.
- **완료 기준**: 브라우저 접속 시 연결 행이 나타나고 사용 어댑터가 올바르다.

### 브랜치 07 — `mac/07-settings` (S) · 선행: 01, 03
- **작업**: `settings.json`(`~/Library/Application Support/NetMonitor/`), Windows와 **같은 스키마**(`FreeAdapters[{Name,Mac,Description}]`, `PaidThresholdKBps`)와 구형 문자열 배열 읽기. 설정 탭: 어댑터 체크(무료), 연결 안 된 어댑터 회색, 저장된 어댑터가 없으면 `없음(저장됨)`, 임계값, 저장/되돌리기. 첫 실행 때 설정 탭을 열고 저장 전에는 유료 감지를 끈다.
- **테스트**: JSON 호환(Windows 샘플 파일 읽기), MAC 우선·이름·설명 폴백 매칭.
- **완료 기준**: 저장 후 재실행해도 유지, Windows의 `NetMonitor.settings.json`을 복사해도 읽힘(어댑터는 MAC이 다르므로 매칭만 안 됨).

### 브랜치 08 — `mac/08-traffic-light` (M) · 선행: 02, 07
- **작업**: 최근 3초 평균으로 "무료 지정 안 된 어댑터가 임계 속도 이상" 판정 → 빨강. 라우팅 이상(노랑)은 30초마다 점검하는 훅만 만들고 값은 브랜치 13 이후 연결. 메뉴바 아이콘 색(초록/노랑/빨강), 창 하단 상태줄, 나빠질 때 한 번 알림(`UNUserNotificationCenter`, 권한 요청 포함).
- **완료 기준**: 유료로 지정한 어댑터로 다운로드하면 빨강 + 알림, 멈추면 초록으로 복귀. → **`mac-v0.1.0` 태그 (모니터링 완성)**

### 브랜치 09 — `mac/09-dns-lookup` (M, 다른 브랜치와 병렬 가능) · 선행: 00
- **작업**: `Core.cs`의 `DnsLookup` 이식. UDP 질의 패킷 생성·응답 파싱(압축 포인터 `SkipName` 포함), A 레코드 전체, 지정 서버·시스템 기본(`getaddrinfo`, IPv4만) 두 경로, 타임아웃과 오류 문구, 응답 시간(ms), 최대 32개 제한. 숫자 IP·전각 문자·보이지 않는 공백 정규화(Windows 1.3에서 고친 버그를 처음부터 포함).
- **테스트**: 기록한 응답 바이트로 파서 테스트, 잘못된 패킷, 압축 포인터 루프 방어.
- **완료 기준**: `nmroute lookup example.com --dns 8.8.8.8`이 IP 전체와 ms를 출력.

### 브랜치 10 — `mac/10-route-engine` (L) · 선행: 01, 09, 00b
- **작업**
  - 규칙 모델·`WifiRoute.config.json` 읽기/쓰기 (`Target`, `InterfaceAlias` 문자열|배열, `Metric`, `Dns`, `AllRecords`) + Mac 전용 선택 필드 `InterfaceMacs`(이름이 바뀌어도 MAC으로 찾음). 알 수 없는 필드는 보존.
  - 해석: 도메인→IP 전체(`AllRecords`/`FirstOnly`), IP 직접 입력.
  - 어댑터 선택: 우선순위 목록에서 **지금 연결(IPv4+게이트웨이)된 첫 어댑터**.
  - 게이트웨이: SCDynamicStore에서 인터페이스별 현재 값. 저장하지 않고 동기화 때마다 다시 구한다.
  - 차이 계산 → 추가/변경/삭제 → `route` 호출 → `route -n get`으로 **검증**(정상/불일치/경로 없음).
  - 상태 파일 `state.json`: 규칙별로 만든 IP 목록. 사라진 IP만 제거, 다른 규칙과 공유하는 IP는 보존, DNS 일시 실패 시 기존 라우트 유지 (Windows와 같은 원칙).
  - **안전장치**: 기본 경로(`default`)는 절대 변경하지 않는다. 호스트 라우트만 다루고, 상태 파일에 기록된 것만 삭제한다. `--dry-run`.
  - `nmroute`: `status`, `sync`, `add`, `remove`, `set-rule-interface`, `move-all`(WifiRoute.ps1 옵션 대응).
- **테스트**: 가짜 백엔드로 (a) 1순위 어댑터가 끊기면 2순위로 이동 (b) IP 증감 (c) DNS 실패 시 유지 (d) 공유 IP 보존 (e) 게이트웨이 변경 반영 (f) 전체 이동·복수 규칙 변경.
- **완료 기준**: `nmroute sync --dry-run`이 Windows판과 같은 계획을 출력하고, 테스트 IP 하나로 sudo 수동 실행 시 실제 경로가 바뀌고 검증이 `정상`.

### 브랜치 11 — `mac/11-privileged-helper` (L) · 선행: 10, 00b
- **작업**: root LaunchDaemon `NetMonitorHelper` + XPC(또는 스파이크에서 고른 방식). 노출 API: `sync`, `addRules`, `removeRule`, `setRuleInterface(targets, iface)`, `moveAll(iface)`, `setDefault`, `clearDefault`, `status`. 앱은 일반 권한으로 실행되고 라우트·서비스 순서 변경만 헬퍼가 수행한다. 연결 클라이언트 검증(콘솔 사용자 uid), 규칙·상태 파일 위치 `/Library/Application Support/NetMonitor/`(root 소유, 앱은 XPC로만 변경), 로그 `/Library/Logs/NetMonitor/`, `scripts/install.sh`/`uninstall.sh`(암호 1회, 헬퍼·plist 설치/제거, `--remove-routes --purge`).
- **위험**: 서명 방식에 따라 `SMAppService.daemon` 승인 UX가 달라진다. 스파이크 5의 결과가 나쁘면 `install.sh`가 plist를 직접 설치하는 방식으로 간다.
- **완료 기준**: 설치 후 앱에서 규칙 하나를 추가하면 **암호 입력 없이** 라우트가 바뀐다. 제거하면 만든 라우트가 모두 사라진다.

### 브랜치 12 — `mac/12-auto-sync` (M) · 선행: 11
- **작업**: SCDynamicStore 알림(`State:/Network/Global/IPv4`, 인터페이스별 IPv4)으로 변경 즉시 동기화(디바운스 2초), 120초 주기 타이머, `RunAtLoad`(부팅), `NSWorkspace.didWakeNotification`(잠자기 복귀), 동기화 로그, 마지막 동기화 시각 표시. Windows의 "자동 동기화 설치/제거" 버튼에 대응하는 상태 표시(헬퍼 설치 여부 + 마지막 동기화).
- **완료 기준**: Wi-Fi를 껐다 켜거나 케이블을 뽑았다 꽂으면 몇 초 안에 라우트가 새 게이트웨이로 갱신되고, 재부팅 후 사용자 로그인 전에도 적용된다.

### 브랜치 13 — `mac/13-rules-tab` (L) · 선행: 06, 08, 10, 11
- **작업**: 규칙 탭 (Windows 1.3 기능 전부):
  - 목록 열: 목적지, IP, 인터페이스(우선순위, `이름 (SSID)`), 메트릭, DNS, **실제 경로**(정상=초록, 불일치/경로 없음=빨강).
  - **규칙 추가 창**: 도메인/고정 IP 모드, DNS 콤보(시스템 기본·8.8.8.8·1.1.1.1·9.9.9.9·직접 입력), `IP 조회`, 조회 결과를 고정 IP 규칙으로 저장, 어댑터 체크 + ▲▼ 우선순위, 메트릭.
  - **복수 선택**(Cmd/Shift 클릭), 선택 삭제(복수 지원), **단일·복수 변경**(행 더블클릭 또는 버튼), **전체 규칙 일괄 이동**(확인창, 기존 우선순위가 사라진다는 안내), 지금 동기화, 새로고침.
  - 작업 중 **"규칙 N개를 '…'(으)로 변경 중…" 상태 메시지**와 버튼 비활성화, 끝나면 원래 상태 문구로 복귀.
  - 연결 탭의 "적용 규칙" 열 채우기, 트레이 노랑(라우팅 이상) 연결.
  - 입력 정규화(전각 숫자·`。`·보이지 않는 공백).
- **완료 기준**: Windows판 규칙 탭의 모든 동작을 Mac에서 재현. (`mac-v0.5.0` 태그는 브랜치 14까지 끝난 뒤)

### 브랜치 14 — `mac/14-default-interface` (M, **핵심: 메인 Wi-Fi 지정**) · 선행: 11 (UI 버튼은 13과 함께 병합)
- **작업**: 확정 시나리오의 "지정 Wi-Fi를 메인으로"를 구현한다. "기본 인터페이스 고정/해제". `networksetup -ordernetworkservices`로 선택 서비스를 1순위로 올림, **고정 전 원래 순서를 저장**했다가 해제 시 복원, 동기화 때 순서가 풀렸으면 재적용. 상태 표시("기본 인터페이스 고정: 이더넷 3 / 없음(macOS 자동)"). 고정 대상이 사라졌을 때의 처리 정의.
- **완료 기준**: 고정 → `route -n get default`/`scutil --nwi`가 해당 인터페이스, 해제 → 원래 순서 복원 확인. 메인 Wi-Fi + 보조 어댑터를 같이 연결한 상태에서 규칙 대상만 보조 어댑터로 나가고 나머지는 메인 Wi-Fi로 나간다. → **`mac-v0.5.0` 태그**

### 브랜치 15 — `mac/15-adapter-watch` (M) · 선행: 07, 11, 14
- **작업**: `AdapterWatch` 이식. 10초 폴링, `KnownMacs` 시드(첫 실행에 오탐 방지), "등록된 무료 어댑터가 사라지고 같은 종류(무선/유선)의 새 물리 어댑터가 **정확히 하나**" 나타나면 무료 설정·기본 고정·규칙의 어댑터 이름을 새 어댑터로 교체하고 알림. 후보가 여럿이면 추측하지 않음. 전에 본 어댑터는 되돌리지 않음. 가상 어댑터는 제외. `RepointDefault`(고정 대상이 사라졌고 같은 서비스 후보가 하나일 때) 포함.
- **테스트**: 시나리오 표(교체 1대1, 후보 다수, 재연결, 가상 어댑터 추가, 첫 실행)로 순수 함수 테스트.
- **완료 기준**: USB 이더넷/동글을 바꿔 꽂았을 때 설정이 자동 이전되고 알림이 뜬다.

### 브랜치 16 — `mac/16-polish-release` (M) · 선행: 전부
- **작업**: `--demo`(예시 데이터·MAC 가림)로 스크린샷, 앱 아이콘, `README-mac.md`(설치·권한·문제 해결·한계), 제거 스크립트 검증, `scripts/package.sh`(.app zip + SHA256), 한국어·영어 문구 점검(누락 키 검사, 시스템 언어 전환 확인), 최종 수동 점검표 실행, `mac-v1.0.0` 태그 후 `main` 병합, 루트 README에 링크.
- **완료 기준**: 깨끗한 계정에서 설치 → 첫 실행 → 규칙 추가 → 재부팅 → 제거까지 점검표 통과.

---

## 5. 의존 관계와 진행 순서

```
00 scaffold ─┬─ 01 adapters ─ 02 throughput ─ 03 shell ─ 04 graph ─┐
             │        └─ 05 ssid (00b)                              ├─ 08 traffic-light → mac-v0.1.0
00b spikes ──┤        └─ 06 connections ─ 07 settings ──────────────┘
             └─ 09 dns-lookup (독립)
01 + 09 + 00b → 10 route-engine → 11 helper → 12 auto-sync
06 + 08 + 10 + 11 → 13 rules-tab ─┐
11 → 14 default-iface (메인 Wi-Fi) ─┴→ mac-v0.5.0 → 15 adapter-watch → 16 release → mac-v1.0.0
```

권장 진행:
1. **1차 (모니터링)**: 00, 00b → 01, 02, 03 → 04, 05, 06, 07, 09(병렬) → 08. 여기까지가 `mac-v0.1.0`이고 Mac에서 바로 쓸 수 있다.
2. **2차 (라우팅 핵심)**: 10 → 11 → 12 → 13. 가장 위험하고 큰 구간이며, 스파이크 결과에 따라 11의 방식이 바뀐다.
3. **3차 (완성도)**: 14, 15, 16.

---

## 6. 위험과 대응

| 위험 | 영향 | 대응 |
|---|---|---|
| SSID가 위치 권한 때문에 안 읽힘 | 05 | 스파이크 1, 권한 안내 UI, 거부 시 `-` 표시 (기능 저하만, 치명적 아님) |
| 일반 권한으로 일부 프로세스 연결을 못 봄 | 06 | 스파이크 2, 방식 선택, 한계 문서화 |
| 특권 헬퍼 서명·승인 UX | 11 | 스파이크 5, 설치 스크립트 대안, 최악의 경우 동작마다 관리자 암호 창 |
| 라우트 오조작으로 네트워크 단절 | 10~14 | 기본 경로 불변, 호스트 라우트만, 상태 파일에 있는 것만 삭제, `--dry-run`, 항상 `uninstall --remove-routes` 제공, PC 직결 `10.50.0.0/24`·SSH 세션에서 시험하지 않기 |
| 서비스 순서 변경이 영속적 | 14 | 원래 순서 저장·복원, 변경 전 확인창 |
| VPN(`utun`)·Thunderbolt Bridge·AWDL 등 가상 인터페이스가 목록을 오염 | 01, 04 | 물리/가상 분류, 표는 물리 우선 정렬 |
| macOS 업데이트로 CLI 출력 형식 변경 | 06, 10 | 파서를 한곳에 모으고 fixture 테스트, 가능한 곳은 API(SC, sysctl, PF_ROUTE) 사용 |
| 잠자기/깨어남 직후 게이트웨이 불일치 | 12 | 깨어남 알림에 동기화, 디바운스 |
| Windows 개발 PC에서 Swift 빌드 불가 | 전체 | Mac에서 개발, CI는 `macos-latest` |

---

## 7. 수동 점검표 (브랜치 PR마다 해당 항목)

- [ ] 메뉴바 아이콘 3색 전환, 알림 1회
- [ ] 그래프: 어댑터 추가/제거(USB 이더넷 뽑기·꽂기), 표 정렬(물리 위, 가상 아래)
- [ ] SSID: 다른 망으로 이동, 위치 권한 거부 상태
- [ ] 연결 탭: 어댑터 필터, 규칙 열, 3초 갱신 중 UI 끊김 없음
- [ ] 규칙: 도메인(IP 여러 개)·고정 IP, 우선순위 장애 전환, 전체 이동, 복수 변경/삭제, 작업 중 메시지
- [ ] 동기화: Wi-Fi 끄기/켜기, 케이블 분리, 잠자기 복귀, 재부팅 후 적용
- [ ] 기본 인터페이스 고정/해제 후 원래 순서 복원
- [ ] 어댑터 교체 자동 추적 (후보 1개 / 여러 개)
- [ ] 제거 후 라우트·서비스 순서·헬퍼·로그인 항목 잔여물 없음
- [ ] Windows `build.ps1`이 여전히 통과 (main 병합 전)

---

## 8. 확정된 결정 (2026-12-09)

1. macOS **15.7.9**, Xcode **설치됨** → 최소 지원 macOS 15, Xcode 자동 서명 사용 가능
2. 시나리오: **지정 Wi-Fi가 메인, 나머지는 라우팅 규칙에 따라 다른 네트워크로** → 브랜치 14를 핵심으로 격상
3. 헬퍼 설치 때 **관리자 암호 1회 입력 OK** → root LaunchDaemon + XPC 방식 확정
4. UI **한국어 + 영어** → String Catalog로 처음부터 이중 언어

남은 열린 항목: 메인으로 쓸 Wi-Fi 어댑터가 Mac 내장인지 USB 동글인지, 보조 네트워크가 어떤 종류(유선 이더넷, USB 테더링 등)인지. 브랜치 00b 스파이크 9번에서 실제 구성으로 시험한다.

---

## 9. 검토 반영 (2026-12-14) — 계획 수정 사항

Windows판 검토에서 나온 문제가 Mac 계획에도 그대로 들어올 수 있어 확인한 결과다. 이 Mac(macOS 15.7.9)에서 읽기 전용 명령으로 확인한 사실도 포함한다.

### 9.1 보안 (브랜치 11을 바꾼다)

| 계획의 내용 | 문제 | 수정 |
|---|---|---|
| 11: "연결 클라이언트 검증(콘솔 사용자 uid)" | uid만 보면 그 사용자의 **어떤 프로세스든** root 헬퍼에 라우트 변경을 요청할 수 있다. 호스트 라우트로 트래픽을 다른 어댑터/게이트웨이로 돌리는 것은 MITM의 기본 수단이다. (Windows판의 SYSTEM 작업 문제와 같은 종류) | XPC 연결 수락 시 **감사 토큰으로 코드 서명 요구사항**(`setCodeSigningRequirement`, 팀 ID + 번들 ID)을 검증한다. uid 검사는 보조로만 쓴다 |
| 11: API `addRules`, `setRuleInterface` | 호출자가 게이트웨이 주소를 줄 수 있으면 임의 경로 주입이 된다 | 헬퍼 API는 **목적지와 어댑터 식별자만** 받고, 게이트웨이는 헬퍼가 SCDynamicStore에서 직접 조회한다. 목적지는 헬퍼에서 다시 검증한다 (IPv4 또는 호스트명 정규식, 루프백·링크로컬·멀티캐스트·`default`·`0.0.0.0/0`·접두사 길이가 있는 값 거부) |
| 10: "`route` 호출" | 인자를 셸 문자열로 이으면 주입 | `Process`에 **인자 배열**로 전달 (`/bin/sh -c` 금지), 절대 경로 `/sbin/route` 사용 |
| 11: 헬퍼·규칙 파일 위치 | 계획대로 root 소유 `/Library/Application Support/NetMonitor/`는 좋다 | 유지. 앱 번들이 쓰기 가능한 위치(`~/Applications` 등)에 있으면 번들 교체로 서명 검증이 우회되지 않는지 확인 (헬퍼 바이너리는 `/Library/PrivilegedHelperTools/` 또는 번들 내부 + 서명 요구사항 고정) |
| 04/06: 입력 | 계획은 전각 정규화만 있고 **검증**이 없다 | 목적지·DNS 서버·어댑터 이름 검증 함수를 `NetMonitorCore`에 두고 앱, 헬퍼, `nmroute`가 모두 쓴다. Windows판 `Test-SafeTarget`과 같은 규칙 |
| 11/12: 규칙 파일 변조 | 위 구조(root 소유 + XPC)면 해결. Windows판은 아직 사용자 폴더의 설정 파일을 SYSTEM이 읽는다 | Mac은 처음부터 이 구조를 지킨다 (Windows 후속 과제로 별도 기록) |

### 9.2 기술적 가정 점검 (스파이크 항목 추가·수정)

- **서명과 권한 유지 (스파이크 1, 5, 8 공통)**: ad-hoc 서명은 빌드할 때마다 코드 정체성(cdhash)이 바뀐다. 위치 서비스(SSID), 알림, 로컬 네트워크 권한이 **빌드마다 초기화**될 수 있고, `SMAppService.daemon` 승인과 XPC 서명 요구사항도 안정된 정체성이 필요하다. 사용자 Mac에 Xcode가 있으므로 개발 단계부터 **무료 Apple ID의 Apple Development 인증서**로 서명하는 것을 기본으로 하고, ad-hoc은 CI 빌드 전용으로 둔다. 브랜치 00에서 확정.
- **스파이크 3 보강 (라우트 의미)**: 이 Mac의 실제 라우팅 표를 보면 `en0`(Wi-Fi)와 `en10`(USB 테더링, ZTE)이 **모두 `default`를 갖고 있고 en10 쪽은 `I`(interface-scoped) 플래그**다. 즉 지금 구성이 계획의 시나리오(메인 Wi-Fi + 보조 어댑터)와 같다. 확인할 것: (a) 비스코프 호스트 라우트 `route -n add -host <IP> 192.168.0.1`이 en10을 쓰는지 (b) `-ifscope en10`이 필요한지 (c) 이미 연결된 TCP 세션은 바뀌지 않으므로 규칙 적용은 **새 연결부터**라는 점을 UI에 명시. 기본 경로는 건드리지 않는다.
- **스파이크 3 보강 (가상 어댑터)**: 이 Mac에는 `bridge100`, `bridge101`(Parallels)이 `default link#26/#28`을 갖고 있고 `10.211.55/24` 등을 쓴다. 규칙 대상 IP가 VM 대역과 겹치면 호스트 라우트가 VM 쪽으로 가거나 반대로 VM 트래픽이 영향을 받을 수 있다. 어댑터 선택 후보에서 `bridge*`·`vmnet*`를 기본 제외하고, 대상 IP가 로컬 서브넷(link#) 안이면 경고한다.
- **MAC 주소 식별 (브랜치 01, 07, 15)**: `networksetup -listallhardwareports`에서 `en4`, `en5`, `en6`의 MAC이 `f6:87:0b:17:e6:7e/7f/80`처럼 **연속 값**인 것으로 보아 Thunderbolt/가상 포트가 같은 기반 주소에서 파생된다. USB 동글은 MAC이 고유하지만 일부 테더링 장치(`en10`)는 연결할 때마다 MAC이 달라질 수 있다. 식별 키를 `MAC` 하나로 고정하지 말고 **(하드웨어 포트 이름, MAC, BSD 이름) 순서의 다중 키**로 매칭하고, 후보가 모호하면 추측하지 않는 Windows판 원칙을 유지한다. 스파이크 7에서 `en10` 재연결 시 MAC 변화를 확인.
- **BSD 이름 불안정**: `enX` 번호는 재부팅·재연결 때 바뀔 수 있다. 규칙 파일에는 **서비스 이름 + MAC**을 저장하고 `enX`는 실행 시점에 해석한다 (계획의 `InterfaceMacs`와 일치, 필수로 격상).
- **IPv6**: 이 Mac의 `scutil --nwi`는 IPv6 상태가 없지만, 다른 네트워크에서는 IPv6가 있을 수 있고 macOS는 IPv6를 우선한다. 규칙 대상이 AAAA를 가지면 IPv4 호스트 라우트를 우회한다. Windows판과 같은 한계이므로 README-mac에 명시하고, 연결 탭에서 IPv6 연결을 최소한 표시(상태줄 경고)하는 것을 브랜치 06 범위에 넣는다.
- **라우트 영속성**: 부팅 시 소멸은 계획대로 재적용으로 해결. 추가로 **헬퍼가 비정상 종료돼도 라우트가 남는다**는 점을 고려해, 헬퍼 시작 시 `state.json` 기준으로 정리·재적용하는 단계를 브랜치 12에 넣는다.
- **`networksetup -ordernetworkservices`**: 보통 관리자 권한이 필요하다. 계획대로 헬퍼가 수행하되, 스파이크 6에서 sudo 없이 되는지가 아니라 **헬퍼에서 호출 시 시스템 설정 UI에 즉시 반영되는지**를 확인한다. 서비스 순서 변경은 사용자의 전체 네트워크 동작을 바꾸므로 브랜치 14는 "되돌리기 버튼 + 헬퍼 시작 시 원상 복구 옵션"을 필수로 한다.
- **로컬 네트워크 권한 (스파이크 8)**: 이 Mac에는 `10.50/24`(USB LAN `en7` 직결)이 있다. 사설 대역으로 DNS 질의를 보내는 구성이면 권한 프롬프트와 거부 시 동작을 반드시 시험한다. 헬퍼(root 데몬)는 이 권한 대상이 아닐 수 있으므로 **DNS 조회는 앱 프로세스가 하고 결과 IP만 헬퍼에 전달**하는 쪽이 낫다. 다만 이 경우 앱이 조작한 IP가 그대로 들어오므로 9.1의 헬퍼 측 검증이 필수다.

### 9.3 범위와 순서

- **브랜치 수 대비 가치**: 사용 시나리오가 "메인 Wi-Fi + 보조 어댑터로 특정 목적지만"이므로 가장 가치가 큰 것은 10, 11, 12, 14다. 모니터링(01~08)을 먼저 하는 계획의 순서는 유지하되, **스파이크 3, 5, 9는 브랜치 01과 병행해 맨 먼저** 끝낸다. 헬퍼 방식이 막히면 11~14의 설계가 바뀌므로 위험을 앞당기는 편이 싸다.
- **이중 언어 (결정 4)**: 브랜치 03부터 String Catalog를 쓰는 결정은 유지. 다만 `nmroute` CLI와 헬퍼 로그는 영어 고정으로 두어 문자열 키 수를 줄인다.
- **CI**: `macos-latest` 러너에서는 헬퍼 설치·루트 라우트 테스트가 불가능하다. CI는 `swift build/test`(가짜 백엔드)까지만 하고, 라우트·헬퍼는 수동 점검표로 남긴다고 07 항목에 명시한다.
- **macOS 버전**: 최소 15로 확정했으나 이 문서 작성일(2026-12) 기준 더 새로운 메이저가 나와 있을 수 있다. 개발 Mac(15.7.9)에서만 확인하므로 "15에서 검증, 이후 버전은 미검증"으로 README에 쓴다.
