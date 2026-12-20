# Camera RAW Studio for macOS

Sony ZV-E10의 ARW 사진을 로컬에서 JPEG로 일괄 현상하는 macOS 앱입니다. 원본 파일은 수정하지 않습니다.

![Camera RAW Studio 앱 화면](docs/images/camera-raw-studio-overview.jpg)

## 현재 기능

- Sony ARW/DNG/JPEG 파일 다중 선택
- 선택한 사진 폴더와 하위 폴더에서 지원 파일 자동 검색
- 왼쪽 파일 목록, 가운데 큰 미리보기, 오른쪽 편집 패널로 구성된 어두운 작업 화면
- 파일명 검색과 RAW/JPEG 형식별 목록 보기
- 사진별 실행 취소·다시 실행(⌘Z / ⇧⌘Z)과 편집 설정 복사·붙여넣기(⇧⌘C / ⇧⌘V)
- 슬라이더 더블클릭으로 기본값 복원
- 체크한 여러 사진만 선택적으로 JPEG 변환
- 저장 폴더 선택창을 현재 입력 사진 폴더에서 시작
- Sony E 11mm F1.8 기본 렌즈 프로필
- 렌즈 프리셋 선택 및 사용자 렌즈 입력
- 노출, 대비, 채도, JPEG 품질 조절
- 색온도와 색조 조절(RAW는 촬영 화이트밸런스 기준, JPEG는 현상된 색 기준), 생동감과 채도
- 색상 혼합(8가지 색의 색조·채도·광도), 스포이트로 고르는 포인트 색상, 섀도·중간톤·하이라이트별 색 보정
- 피부톤은 따뜻하게, 나머지 색은 차분하게 만드는 Cinematic Portrait 스타일
- 구도 확인용 3분할 선(저장되는 사진에는 들어가지 않음)
- 별도 AI 품질 향상 옵션에서 Restormer 로컬 노이즈 제거와 약하게/보통/강하게 조절
- AI 미리보기는 빠른 해상도로 처리하고 JPEG 저장은 원본 크기로 처리
- 수평 맞추기용 ±10° 미세 회전과 검은 모서리 자동 크롭
- 사진별 개별 편집(기본)과 모든 사진 공통 편집 모드 선택
- 프롬프트로 슬라이더를 조절하는 AI 편집(Claude, GPT, Gemini 선택). GPT는 ChatGPT 로그인(요금제 사용량), Claude는 Anthropic의 `ant` 도구를 통한 Claude Console 로그인, 또는 각 회사의 API 키로 연결하며 요청할 때 축소한 사진이 선택한 회사로 전송됨
- 말로 크롭: 비율과 구도를 적으면 AI가 현재 사진을 크롭 (개별 설정일 때)
- AI가 사용자가 고른 폴더 안에서 이름·날짜·카메라·렌즈로 사진을 찾아 열기(툴 콜링, 읽기 전용). 이름과 촬영 정보, AI가 본 축소 사진이 선택한 회사로 전송됨
- 사진(최대 4장)이나 폴더를 AI 패널에 끌어다 놓아 참고하게 하기
- AI 편집 직전과 결과를 번갈아 또는 나란히 비교
- GPT로 웹에서 비슷한 사진을 찾고, 고른 사진의 느낌으로 보정
- 사진 폴더별 편집 내용과 변환 대상 자동 저장 및 재실행 복원
- 현재 사진을 원본과 분리된 `_edit.jpg` 파일로 안전하게 저장
- 선택한 폴더에 JPEG 일괄 저장(같은 이름의 파일이 있으면 덮어쓰지 않고 `_edit` 이름으로 저장)
- 앱 안에서 시스템 설정·한국어·영어·일본어·중국어(간체)를 즉시 전환하고 선택 언어 유지

## 실행

```sh
swift run CameraImageWorker
```

일반 macOS 앱으로 만들기:

```sh
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open "dist/Camera RAW Studio.app"
```

응용 프로그램 폴더에 설치:

```sh
chmod +x scripts/install-app.sh
./scripts/install-app.sh
```

설치 후 Launchpad, Spotlight 또는 Finder의 응용 프로그램에서 `Camera RAW Studio`를 실행할 수 있습니다.

영상 자동 편집은 다음 단계에서 같은 앱의 별도 작업 화면으로 추가할 예정입니다.
