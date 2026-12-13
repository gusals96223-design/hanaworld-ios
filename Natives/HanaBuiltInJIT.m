// SPDX-License-Identifier: GPL-3.0-or-later
// NSExtension 사설 API 로 앱 안 도우미를 띄우는 방식은 Madeira(willfaust/Madeira, GPL-3.0)
// 의 JITBuiltInHost.swift 를 따랐다. 식별자는 설치된 appex 에서 읽어, 사이드로더가 팀 ID 를
// 붙여 이름을 바꿔도 찾는다.

#import "HanaBuiltInJIT.h"
#import <dlfcn.h>
#import <ifaddrs.h>
#import <arpa/inet.h>

@interface NSObject (HanaNSExtensionShim)
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *uuid))completion;
- (void)setRequestCompletionBlock:(void (^)(NSUUID *uuid, NSArray *items))block;
- (void)setRequestCancellationBlock:(void (^)(NSUUID *uuid, NSError *error))block;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *uuid))block;
@end

static BOOL tunnelConfirmed; // 사용자가 '켰어요'를 누르면 재기 틀려도 막지 않는다
static NSMutableArray *runningExtensions; // 요청이 끝날 때까지 NSExtension 을 붙잡아 둔다

@implementation HanaBuiltInJIT

+ (NSString *)pairingFilePath {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"pairingFile.plist"];
}

+ (NSString *)helperIdentifier {
    NSString *path = [NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@"HanaJITHelper.appex"];
    return [NSBundle bundleWithPath:path].bundleIdentifier;
}

+ (NSString *)unavailableReason {
    if (getenv("LC_HOME_PATH")) return @"LiveContainer 안에서는 앱 안 JIT 를 쓸 수 없어요.";
    if (!self.helperIdentifier) return @"JIT 도우미가 설치되지 않았어요. 앱을 다시 설치할 때 확장 프로그램을 빼지 마세요.";
    if (![NSFileManager.defaultManager fileExistsAtPath:self.pairingFilePath])
        return @"페어링 파일이 없어요. PC 설치기로 하나월드를 다시 설치해 주세요.";
    return nil;
}

+ (void)enableForPID:(pid_t)pid scriptBase64:(NSString *)script completion:(void (^)(BOOL, NSString *))completion {
    __block void (^done)(BOOL, NSString *) = [completion copy];
    __block id ext = nil;
    void (^finish)(BOOL, NSString *) = ^(BOOL ok, NSString *msg) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!done) return; // 처음 온 결과만
            void (^cb)(BOOL, NSString *) = done;
            done = nil;
            if (ext) [runningExtensions removeObject:ext];
            NSLog(@"[HanaJIT] ok=%d %@", ok, msg);
            cb(ok, msg);
        });
    };

    NSString *reason = self.unavailableReason;
    if (reason) { finish(NO, reason); return; }
    NSData *pairing = [NSData dataWithContentsOfFile:self.pairingFilePath];
    if (!pairing.length) { finish(NO, @"페어링 파일을 읽지 못했어요."); return; }

    Class cls = NSClassFromString(@"NSExtension");
    if (!cls) {
        dlopen("/System/Library/Frameworks/ExtensionFoundation.framework/ExtensionFoundation", RTLD_NOW);
        cls = NSClassFromString(@"NSExtension");
    }
    if (!cls) { finish(NO, @"이 iOS 에서 JIT 도우미를 띄울 수 없어요."); return; }

    NSError *error = nil;
    ext = [cls extensionWithIdentifier:self.helperIdentifier error:&error];
    if (!ext) { finish(NO, [NSString stringWithFormat:@"JIT 도우미를 찾지 못했어요: %@", error.localizedDescription]); return; }
    if (!runningExtensions) runningExtensions = [NSMutableArray new];
    [runningExtensions addObject:ext];

    [ext setRequestCompletionBlock:^(NSUUID *uuid, NSArray *items) {
        NSDictionary *info = ((NSExtensionItem *)items.firstObject).userInfo;
        if (!info[@"ok"]) { finish(NO, @"JIT 도우미가 답 없이 끝났어요."); return; }
        finish([info[@"ok"] boolValue], info[@"message"]);
    }];
    [ext setRequestCancellationBlock:^(NSUUID *uuid, NSError *err) {
        finish(NO, [NSString stringWithFormat:@"JIT 도우미가 멈췄어요: %@", err.localizedDescription]);
    }];
    [ext setRequestInterruptionBlock:^(NSUUID *uuid) {
        finish(NO, @"JIT 도우미가 갑자기 꺼졌어요. 다시 시도해 주세요.");
    }];

    NSExtensionItem *item = [NSExtensionItem new];
    item.userInfo = @{@"pairing": pairing, @"pid": @(pid), @"script": script ?: @""};
    [ext beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *uuid) {
        if (!uuid) finish(NO, @"JIT 도우미가 시작되지 않았어요.");
    }];
}

+ (BOOL)tunnelUp {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return YES; // 못 재면 막지 않는다
    BOOL up = NO;
    for (struct ifaddrs *i = list; i && !up; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET) continue;
        char buf[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &((struct sockaddr_in *)i->ifa_addr)->sin_addr, buf, sizeof buf);
        up = strcmp(buf, "10.7.0.11") == 0; // HanaWorldJIT.conf 의 Address. 옛 HanaWorld(10.7.0.10·51820)는 SideStore 와 포트가 겹쳐 안 씀
    }
    freeifaddrs(list);
    return up;
}

+ (BOOL)askTunnelFrom:(UIViewController *)vc retry:(void (^)(void))retry {
    if (tunnelConfirmed || self.unavailableReason || self.tunnelUp) return NO;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"WireGuard 를 켜 주세요"
        message:@"게임을 빠르게 돌리려면 WireGuard 앱에서 HanaWorldJIT 연결을 켜야 해요.\n처음이거나 HanaWorldJIT 가 안 보이면 '설정 넣기'를 누르고 WireGuard 를 고르세요."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"설정 넣기" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSURL *conf = [NSBundle.mainBundle URLForResource:@"HanaWorldJIT" withExtension:@"conf"];
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[conf] applicationActivities:nil];
        share.popoverPresentationController.sourceView = vc.view;
        share.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMidY(vc.view.bounds), 1, 1);
        share.completionWithItemsHandler = ^(UIActivityType t, BOOL done, NSArray *items, NSError *e) { retry(); };
        [vc presentViewController:share animated:YES completion:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"켰어요" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { tunnelConfirmed = YES; retry(); }]];
    [vc presentViewController:alert animated:YES completion:nil];
    return YES;
}

@end
