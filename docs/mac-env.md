# Mac 개발 환경 확인 (2026-12-09)

- macOS 15.7.9 (24G830), arm64.
- Apple Swift 6.2.4; 대상 `arm64-apple-macosx15.0`.
- `xcode-select -p`: `/Library/Developer/CommandLineTools`. `/Applications/Xcode.app/Contents/Developer`도 존재하지만 현재 선택되어 있지는 않다.
- Command Line Tools 선택 상태에서는 XCTest 모듈을 찾지 못했다. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`는 통과했다. 시스템 전체 설정은 변경하지 않았다.
- `networksetup -listallhardwareports`: 이 실행 환경에서 `AuthorizationCreate() failed: -60008`. 실제 사용자 세션에서 재확인 필요.
- `netstat -rn -f inet`: IPv4 라우팅 테이블 조회 가능. 기본 경로 후보와 직결망이 존재함을 확인. 개인정보와 네트워크 변경 위험을 고려해 전체 출력은 저장하지 않는다.
- `scutil --nwi`: 이 실행 환경에서 `registration failed (9)`; 실제 사용자 세션에서 재확인 필요.

2026-12-10 재확인: 제한이 해제된 환경에서 `networksetup -listallhardwareports`와 `scutil --nwi`가 정상 동작했다. `nmroute adapters`는 연결된 Wi-Fi, 모바일 광대역, 직결 유선의 IPv4 주소를 표시하고 앞의 두 서비스에서 각각 게이트웨이를 읽었다. IOKit 상위 장치 조회에서 내장 Wi-Fi는 USB가 아니고 모바일 광대역과 USB LAN은 USB로 확인했다. 다른 장치 및 여러 부모가 있는 레지스트리 구성은 추가 검증이 필요하다.

라우트나 서비스 순서는 변경하지 않았다. 권한, 실제 장치와 GUI가 필요한 스파이크는 별도로 확인해야 한다.
