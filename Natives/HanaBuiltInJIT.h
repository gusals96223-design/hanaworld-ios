#import <UIKit/UIKit.h>

// 앱 안 JIT 켜기: PlugIns/HanaJITHelper.appex 를 띄워 em_proxy + StikJIT 로 이 프로세스에 JIT 를 켠다.
// 페어링 파일은 Documents/pairingFile.plist (PC 설치기가 넣거나 파일 앱으로 넣음).
@interface HanaBuiltInJIT : NSObject
+ (NSString *)pairingFilePath;
// 이 폰이 Bonjour 로 광고하는 원격 짝 포트(루프백 먼저, 끝에 49152). iOS 27 은 켤 때마다 바뀐다. 약 3초 걸려 메인 스레드 금지.
+ (NSArray<NSNumber *> *)remotePairingPorts;
// nil 이면 쓸 수 있음. 아니면 못 쓰는 이유(사용자에게 보일 한국어).
+ (NSString *)unavailableReason;
// completion 은 메인 스레드에서. ok=NO 면 message 가 이유.
+ (void)enableForPID:(pid_t)pid scriptBase64:(NSString *)script completion:(void (^)(BOOL ok, NSString *message))completion;
// WireGuard(em_proxy 터널, 주소 10.7.0.11, HanaWorldJIT)가 꺼져 있으면 '설정 넣기 / 켰어요' 창을 띄우고 YES.
// 창에서 고르면 retry 를 부른다. 켜져 있거나 앱 안 JIT 를 못 쓰면 NO(그냥 진행).
+ (BOOL)askTunnelFrom:(UIViewController *)vc retry:(void (^)(void))retry;
@end
