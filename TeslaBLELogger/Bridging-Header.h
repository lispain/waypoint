//
//  Bridging-Header.h
//  드라이브로그
//
//  카카오내비 길찾기 UI SDK(KNSDK-UI)의 Swift 호출용 헤더.
//  KNSDK.h(umbrella)에는 내비게이션 풀 UI(KNNaviView) 헤더가 포함돼 있지 않아
//  Swift에서 KNNaviView·KNNaviView_GuideStateDelegate를 쓰려면 공식 안내대로
//  브릿징 헤더에서 KNNaviView.h를 함께 노출한다.
//

#import <KNSDK/KNSDK.h>
#import <KNSDK/KNNaviView.h>

/// KATEC → WGS84 좌표 변환(0.7.118). Swift 임포터가 이 ObjC 메서드의 이름을 어떤 형태로
/// 가져오는지에 기대지 않게, Bridging Header에서 바로 부른다(DoublePoint.x=경도, y=위도).
static inline DoublePoint KNConvertKATECToWGS84(KNSDK *sdk, SInt32 x, SInt32 y) {
    return [sdk convertKATECToWGS84WithX:x y:y];
}

