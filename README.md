# 웨이포인트 (Waypoint)

아이폰이 블루투스(BLE)로 테슬라 차량에 직접 연결해 **목적지와 경유지를 차량 내비게이션으로 전송하는 비공식·개인 제작 iOS 앱**입니다.

> **비공식 앱 안내** — 웨이포인트는 개인이 만든 비공식 프로젝트이며 **Tesla, Inc.와 제휴·승인·후원·보증 관계가 없습니다.** `Tesla`, `Model Y` 등은 Tesla, Inc.의 상표입니다.

드라이브로그(`com.lispain.teslablelogger`)와는 별도 번들 ID(`com.lispain.waypoint`)를 사용해 같은 아이폰에 나란히 설치할 수 있습니다.

---

## 왜 만들었나요? (FSD 활용)

FSD를 쓸 때 차량이 기본으로 잡는 경로가 아닌 **내가 원하는 경로**로 가려면, 원래는 중간 경유지를 수동으로 입력해 두고 주행 중 그 경유지 근처에 갔을 때 **직접 경유지를 취소**해 줘야 최종 목적지까지 이어서 갈 수 있습니다.

**웨이포인트**는 출발 전에 경유지와 최종 목적지, 그리고 자동 전환 거리를 한 번에 보내 둡니다. 그러면 주행 중 **경유지에 도착하기 전 설정한 거리**에 들어왔을 때 **다음 경유지 또는 최종 목적지를 자동으로 차량 내비에 전송**하므로, 도중에 손댈 필요 없이 내가 원하는 경로를 따라 FSD로 최종 목적지까지 편하게 갈 수 있습니다.

> **안전 안내** — 웨이포인트는 Tesla, Inc.와 제휴·승인 관계가 없는 비공식 개인 프로젝트입니다. FSD 사용 중에도 교통법규를 지키고 주행 상황을 항상 직접 확인해 주세요.

---

## 주요 기능

- **장소 · 주소 검색** — 장소명뿐 아니라 **도로명(신주소)·지번(구주소)** 도 바로 검색해 목적지나 경유지로 추가할 수 있습니다. (카카오 로컬 API)
- **집 · 회사 즐겨찾기** — 한 번 누르면 바로 선택되고, **빠르게 두 번 누르면** 출근/퇴근 경로 시트가 열립니다. 경유지 최대 2곳, 순서 변경, 자동 전환 거리 **1~5km**(0.5km 간격)를 저장·불러오기·전송할 수 있습니다.
- **일반 경유지** — 최대 5곳까지 추가하고 카드 오른쪽 핸들을 끌어 순서를 바꿀 수 있습니다. 목적지 화면의 자동 전환 거리는 2~10km 슬라이더로 정합니다.
- **경유지 자동 전환** — 경유지 근처 설정한 거리 안에 들어오면 다음 목적지를 차량 내비로 자동 전송합니다. **전송은 차량과 BLE 연결 상태에서만 동작**하며, 화면이 꺼져 있어도 자동 전환되려면 위치 권한을 **`항상 허용`**으로, 블루투스를 **허용**으로 두어야 합니다.
- **최근 전송** — 최근 전송한 목적지를 장소명·시각·경유지 순서(`경유지 1/2`)로 보여 주고, 눌러서 다시 선택할 수 있습니다.
- **설정** — 차량 연결 상태·자동 연결·페어링(VIN, 차량 이름, 키 등록/삭제), 집/회사 주소 설정(주소로 좌표 찾기), 카카오 REST API 키(발급 방법 안내 포함), 사용법·기능 안내.

---

## 처음 설치 · 설정 방법

### ⚠️ 필수 권한 설정 (경유지 자동 전환용) — 먼저 확인하세요

| 권한 | 설정 | 이유 |
| --- | --- | --- |
| **위치** | **`항상 허용`** 필수 (`설정 → 웨이포인트 → 위치 → 항상 허용`) | 화면이 꺼져 있거나 다른 앱을 보는 동안에도 경유지 반경 진입을 감지해 자동으로 전환합니다. **`앱을 사용하는 동안`**으로 두면 그 시간에는 감지하지 못해 자동 전환이 동작하지 않을 수 있습니다. |
| **블루투스** | **허용** 필수 | 화면이 꺼져 있어도 차량과의 BLE 연결과 목적지 전송을 유지합니다(백그라운드 모드 `bluetooth-central` · `location`). |

> 앱의 **설정 탭 맨 위 '필수 권한 설정' 카드**에서 현재 권한 상태를 확인하고 **`iOS 설정 열기`** 버튼으로 바로 설정 화면을 열 수 있습니다.

### 1) 무서명 IPA 설치 (개요)

GitHub Actions의 `Build unsigned IPA` 실행 결과로 무서명 IPA를 받은 뒤, **SideStore · AltStore 등 사이드로드 도구**로 설치합니다. 개인 개발자 서명 환경이 필요하며, iOS 16.2 이상을 지원합니다.

설치 후 앱을 처음 열면 **설정 탭 맨 위 '필수 권한 설정'**에서 위치를 **`항상 허용`**으로, 블루투스를 **허용**으로 맞춰 주세요.

자세한 설치·서명 절차는 사용하는 사이드로드 도구의 안내를 따라 주세요.

### 2) 차량 등록 · 키 페어링 (1회)

1. 설정 > **차량 등록 · 페어링**을 엽니다.
2. **VIN 17자리**와 차량 이름을 입력합니다(필요하면 `소유자 권한으로 등록` 켜기).
3. **차량에 키 등록 요청**을 누릅니다.
4. 차량 화면에 키 추가 안내가 뜨면 **카드키를 센터콘솔에 대고 승인**합니다.
5. 승인 후 앱으로 돌아오면 차량과 연결됩니다. `앱 열면 자동 연결`(기본 켜짐)이 켜져 있으면 앱을 열 때마다 VIN으로 알아서 연결합니다.

> 웨이포인트는 설치할 때 이 폰에 새 BLE 키를 만듭니다. 차량에는 한 번 페어링해 키를 등록해야 합니다. 키를 삭제했다면 차량 설정에서도 해당 키를 삭제해야 합니다.

### 3) Kakao REST API 키 무료 발급

1. [카카오 디벨로퍼스](https://developers.kakao.com)에 접속해 카카오 계정으로 로그인합니다.
2. 상단 **\[내 애플리케이션\]** → **\[애플리케이션 추가하기\]** 를 누르고 앱 이름(예: `웨이포인트`)과 사업자명을 입력해 만듭니다.
3. 만든 앱을 열고 왼쪽 **\[앱 키\]** 메뉴에서 **`REST API 키`** 옆 **\[복사\]** 를 누릅니다.
4. (참고) 장소·주소 검색(로컬 API)은 별도 유료 결제 없이 **기본 무료 호출량**으로 바로 사용할 수 있습니다. 이 앱은 `네이티브 앱 키`나 `iOS 번들 ID` 등록이 필요 없습니다.
5. 복사한 키를 앱의 **설정 > 카카오 REST API 키** 입력칸에 붙여 넣으면 끝입니다. 키는 외부 서버로 보내지 않고 이 폰에만 저장됩니다.

- 콘솔 바로가기: <https://developers.kakao.com/console/app>
- 검색이 실패(HTTP 401/403)하면 복사한 키가 **`REST API 키`** 가 맞는지(JavaScript·네이티브·Admin 키가 아닌지) 확인하고, **\[제품 설정\] → \[카카오맵\]** 이 켜져 있는지도 확인해 주세요.

### 4) 집 · 회사 주소 설정

설정 > **주소 설정**에서 집·회사 주소를 넣고 **주소로 좌표 찾기**를 누르면 좌표가 채워집니다.

---

## 사용법 한눈에

- **목적지 탭** — 검색 → 결과 선택(또는 집/회사 선택) → `목적지 전송`. 경유지를 추가하면 자동 전환 토글과 거리 슬라이더가 나타납니다.
- **오른쪽 위 `?` 버튼** — 언제든 사용법·기능 안내 시트를 엽니다(설정 > 도움말 > `사용법 · 기능 안내`에서도 열림).
- **집/회사 더블 탭** — 회사 아이콘을 빠르게 두 번 누르면 출근 경로, 집 아이콘을 빠르게 두 번 누르면 퇴근 경로 시트가 열립니다.
- **경유지 순서 변경** — 목적지 화면에서는 카드의 `≡` 핸들을 끌어서, 출퇴근 경로 시트에서는 위/아래 버튼으로 순서를 바꿉니다.

---

## 개인정보 · 보안 안내

- **VIN, 차량 BLE 개인키, 카카오 REST API 키, 집/회사 주소, 최근 전송 기록은 외부 서버로 전송되지 않고 기기에만 저장됩니다.** (차량 키·카카오 키는 iOS Keychain, 주소·설정은 기기 로컬 저장소)
- 이 앱은 자체 서버나 분석 도구를 사용하지 않습니다.
- 목적지 검색을 할 때 **검색어**는 카카오 로컬 API로 전송되며, 선택한 **목적지 정보**는 차량과 BLE로 직접 전달됩니다.
- 이 저장소와 공개된 IPA에는 개인 키·비밀번호·VIN·집/회사 주소가 포함되지 않습니다. 키는 앱 설치 후 각자 입력·등록합니다.

---

## 오픈소스 라이선스 및 출처

이 저장소에 실제로 포함·사용되는 구성요소만 정리했습니다.

| 구성요소 | 버전/출처 | 라이선스 |
| --- | --- | --- |
| **TeslaBLEKeyKit** (`Packages/TeslaBLEKeyKit`, [misakatao/TeslaBLEKeyKit](https://github.com/misakatao/TeslaBLEKeyKit)) | 0.1.0 · © 2024 misakatao | MIT License (`Packages/TeslaBLEKeyKit/LICENSE`) |
| **SwiftProtobuf** ([apple/swift-protobuf](https://github.com/apple/swift-protobuf)) | 1.28.2 이상 · TeslaBLEKeyKit의 의존성 | Apache License 2.0 |
| **KakaoNaviSDK-iOS / KNSDK-UI** ([kakaomob/KNSDK-UI](https://github.com/kakaomob/KNSDK-UI)) | 1.12.22 · © Kakao Mobility Corp. | Kakao Mobility Corp. 제공 SDK · `LICENSE.md`의 OSS Notice 참조 |
| **XcodeGen** ([yonaskolb/XcodeGen](https://github.com/yonaskolb/XcodeGen)) | 프로젝트 생성·빌드 도구 | MIT License |

**KakaoNaviSDK-iOS OSS Notice에 포함된 제3자 소프트웨어** (`kakaomob/KNSDK-UI`의 `LICENSE.md`):

- Apple Frameworks — Apple MIT License (© Apple Inc.)
- egm96-f477.c — zlib License
- Google Roboto — Apache License 2.0 (© 2015 Google Inc.)
- Kakao Open SDK — Apache License 2.0 (© Kakao Corp.)
- Log (delba/log) — MIT License (© 2015-2019 Damien)
- Pretendard — SIL Open Font License 1.1 (© 2021 Kil Hyung-jin, Reserved Font Name Pretendard)
- Realm Cocoa — Apache License 2.0 (© 2016 Realm Inc.)
- Sentry Cocoa SDK — MIT License (© 2015 Sentry)
- SSZipArchive — MIT License (© 2010-2015 Sam Soffes)
- Swift Algorithm Club — MIT License (© 2016 Matthijs Hollemans and contributors)
- SystemEye — MIT License (© 2017 陈奕龙)

각 라이선스 전문은 해당 패키지의 `LICENSE`/`LICENSE.md`를 따릅니다.

---

## 상표 · 면책 · 안전 고지

- **Tesla** 및 관련 상표·로고는 Tesla, Inc.의 상표이며, 이 앱은 **Tesla, Inc.와 제휴·승인·후원·보증 관계가 없는 비공식 개인 프로젝트**입니다.
- **Kakao**, **카카오내비**, **카카오맵** 등은 Kakao Corp. / Kakao Mobility Corp.의 상표입니다.
- **안전** — 주행 중에는 화면을 조작하지 마세요. 반드시 **정차 후** 사용해 주세요.
- 차량 소프트웨어 업데이트나 BLE 프로토콜 변화로 앱 기능이 중단되거나 동작이 달라질 수 있습니다.
- 앱 설치 및 사용으로 인한 모든 결과와 책임은 **사용자 본인**에게 있습니다.

---

## 개발자용 메모

- SwiftUI 앱, iOS 16.2 이상, XcodeGen(`project.yml`) 사용.
- 프로젝트/스킴 이름은 `TeslaBLELogger`, 제품 이름(`PRODUCT_NAME`)은 `Waypoint`, 번들 ID는 `com.lispain.waypoint`, 버전은 `MARKETING_VERSION 0.1.1` / `CURRENT_PROJECT_VERSION 3`입니다.
- 빌드(로컬):

  ```bash
  xcodegen generate
  xcodebuild -project TeslaBLELogger.xcodeproj -scheme TeslaBLELogger \
    -configuration Release -sdk iphoneos -derivedDataPath build \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
  ```

- GitHub Actions(`.github/workflows/build-ipa.yml`)의 `Build unsigned IPA`를 실행하면(`main`에 푸시하거나 Actions 탭에서 수동 실행) 무서명 IPA가 artifact로 올라옵니다.
- 드라이브로그 0.7.154 (184) 소스에서 목적지·경유지 전송 전용으로 분리한 별도 프로젝트입니다.
