#import <Foundation/Foundation.h>

// 앱 안 JIT 켜기: PlugIns/HanaJITHelper.appex 를 띄워 em_proxy + StikJIT 로 이 프로세스에 JIT 를 켠다.
// 페어링 파일은 Documents/pairingFile.plist (PC 설치기가 넣거나 파일 앱으로 넣음).
@interface HanaBuiltInJIT : NSObject
+ (NSString *)pairingFilePath;
// nil 이면 쓸 수 있음. 아니면 못 쓰는 이유(사용자에게 보일 한국어).
+ (NSString *)unavailableReason;
// completion 은 메인 스레드에서. ok=NO 면 message 가 이유.
+ (void)enableForPID:(pid_t)pid scriptBase64:(NSString *)script completion:(void (^)(BOOL ok, NSString *message))completion;
@end
