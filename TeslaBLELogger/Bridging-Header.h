//
//  Bridging-Header.h
//  웨이포인트
//
//  카카오내비 길찾기 UI SDK(KNSDK-UI)의 Swift 호출용 헤더.
//  추천경로 확인 팝업의 지도(KNMapView)를 Swift에서 쓰기 위해
//  브릿징 헤더에서 KNSDK 헤더를 노출한다.
//

#import <KNSDK/KNSDK.h>
#import <KNSDK/KNNaviView.h>

/// KATEC → WGS84 좌표 변환(0.7.118). Swift 임포터가 이 ObjC 메서드의 이름을 어떤 형태로
/// 가져오는지에 기대지 않게, Bridging Header에서 바로 부른다(DoublePoint.x=경도, y=위도).
static inline DoublePoint KNConvertKATECToWGS84(KNSDK *sdk, SInt32 x, SInt32 y) {
    return [sdk convertKATECToWGS84WithX:x y:y];
}


/// WGS84 → KATEC 좌표 변환. 추천경로 확인 팝업 지도(KNMapView)용.
static inline IntPoint KNConvertWGS84ToKATEC(KNSDK *sdk, double longitude, double latitude) {
    return [sdk convertWGS84ToKATECWithLongitude:longitude latitude:latitude];
}

/// KNSDK 지도(KNMapView) 래퍼.
/// Swift 임포터가 ObjC 메서드 이름을 어떤 형태로 가져오는지에 기대지 않게
/// 모두 Bridging Header에서 직접 호출한다.
static inline BOOL KNMapIsInitialized(KNSDK *sdk) {
    return sdk.initSt == KNSDKInitState_Initialized;
}

static inline BOOL KNMapIsInitializing(KNSDK *sdk) {
    return sdk.initSt == KNSDKInitState_OnInitializing;
}

static inline KNMapView * _Nullable KNMapCreateView(KNSDK *sdk, CGRect frame) {
    return [sdk makeMapViewWithFrame:frame];
}

static inline KNMapTheme * _Nonnull KNMapNightTheme(void) {
    return [KNMapTheme driveNight];
}

static inline KNMapPolyline * _Nonnull KNMapCreatePolyline(void) {
    return [KNMapPolyline polyline];
}

static inline void KNMapPolylineAddPoint(KNMapPolyline *line, FloatPoint point) {
    [line addPoint:point];
}

static inline void KNMapAddPolyline(KNMapView *map, KNMapPolyline *line) {
    [map addPolyline:line];
}

static inline KNMapMarker * _Nonnull KNMapCreateMarker(FloatPoint point) {
    KNMapMarker *marker = [KNMapMarker marker];
    marker.coordinate = point;
    return marker;
}

static inline void KNMapAddMarker(KNMapView *map, KNMapMarker *marker) {
    [map addMarker:marker];
}

static inline void KNMapClearOverlays(KNMapView *map) {
    [map removePolylinesAll];
    [map removeMarkersAll];
}

/// KNMapView가 처음부터 켜 두는 기본 내 위치 마커(파란 화살표)·안내선을 끈다(0.1.5).
/// 추천경로 확인 팝업은 경로 선과 핀만 보여야 하고, 기본 마커는 초기 좌표(서울 중심)에 크게 떠서 가린다.
static inline void KNMapHideUserLocation(KNMapView *map) {
    map.userLocation.isVisible = NO;
    map.userLocation.isVisibleGuideLine = NO;
}

/// 지도 화면을 min~max KATEC 영역에 맞춘다.
static inline void KNMapFitRegion(KNMapView *map, FloatPoint minPoint, FloatPoint maxPoint) {
    KNMapCoordinateRegion *region = [KNMapCoordinateRegion regionWithMin:minPoint max:maxPoint];
    KNMapCameraUpdate *update = [KNMapCameraUpdate fitToRegion:region];
    [map moveCamera:update withUserLocation:NO];
}
