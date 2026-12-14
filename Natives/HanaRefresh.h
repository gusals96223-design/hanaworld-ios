#import <UIKit/UIKit.h>

// 앱 안 7일 연장: 무료 애플 계정 앱은 7일 뒤 안 열린다. PC 없이 이 폰에서 애플 로그인 → 새 7일 프로필 설치.
// 실제 일은 libhana_refresh.a(HanaRefresh/ Rust). WireGuard(HanaWorld) 가 켜져 있어야 한다.
@interface HanaRefresh : NSObject
// 이 앱이 열리는 마지막 날(알 수 없으면 nil).
+ (NSDate *)expiryDate;
// 앱 시작 때: 계정이 없으면 처음 한 번 묻고 바로 연장, 있으면 남은 날이 3일 이하일 때 알아서 연장한다.
+ (void)checkAtLaunch;
// 메뉴 '앱 기간 연장' 버튼.
+ (void)runManually;
// 앱 안 JIT 이 휴대폰에 끊길 때: 원격 짝만 확인(새 짝 맺기 안 함). 메인 스레드로 "ok" / "reject …" / "net …" / "file …", 연장 기능이 없는 판은 nil.
+ (void)checkPairing:(void (^)(NSString *result))done;
@end
