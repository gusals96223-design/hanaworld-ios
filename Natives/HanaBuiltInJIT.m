// SPDX-License-Identifier: GPL-3.0-or-later
// NSExtension 사설 API 로 앱 안 도우미를 띄우는 방식은 Madeira(willfaust/Madeira, GPL-3.0)
// 의 JITBuiltInHost.swift 를 따랐다. 식별자는 설치된 appex 에서 읽어, 사이드로더가 팀 ID 를
// 붙여 이름을 바꿔도 찾는다.

#import "HanaBuiltInJIT.h"
#import <dlfcn.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <arpa/inet.h>
#import <Network/Network.h>
#import <dns_sd.h>

@interface NSObject (HanaNSExtensionShim)
+ (id)extensionWithIdentifier:(NSString *)identifier error:(NSError **)error;
- (void)beginExtensionRequestWithInputItems:(NSArray *)items completion:(void (^)(NSUUID *uuid))completion;
- (void)setRequestCompletionBlock:(void (^)(NSUUID *uuid, NSArray *items))block;
- (void)setRequestCancellationBlock:(void (^)(NSUUID *uuid, NSError *error))block;
- (void)setRequestInterruptionBlock:(void (^)(NSUUID *uuid))block;
@end

static BOOL tunnelConfirmed; // 사용자가 '켰어요'를 누르면 재기 틀려도 막지 않는다
static NSMutableArray *runningExtensions; // 요청이 끝날 때까지 NSExtension 을 붙잡아 둔다
static NSString *lastLog; // 마지막 실패의 연결 기록(도우미가 거름)

@implementation HanaBuiltInJIT

+ (NSString *)lastLog { return lastLog; }

+ (NSString *)pairingFilePath {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"pairingFile.plist"];
}

+ (NSString *)helperIdentifier {
    NSString *path = [NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:@"HanaJITHelper.appex"];
    return [NSBundle bundleWithPath:path].bundleIdentifier;
}

+ (NSString *)unavailableReason {
    if (getenv("LC_HOME_PATH")) return @"지금 설치된 방식으로는 앱 안 JIT 를 쓸 수 없어요.";
    if (!self.helperIdentifier) return @"JIT 도우미가 설치되지 않았어요. 앱을 다시 설치할 때 확장 프로그램을 빼지 마세요.";
    if (![NSFileManager.defaultManager fileExistsAtPath:self.pairingFilePath])
        return @"빠른 실행(JIT) 연결 파일이 없어요. 운영진에게 문의해 주세요.";
    return nil;
}

// iOS 27 은 원격 짝 포트를 켤 때마다 새로 고른다(Husk #153 실측 49898↔49152, 12-15 iOS 27.2.1 끊김·재부팅해도 안 됨).
// 49152 고정이면 우연히 맞는 폰만 된다. 광고된 포트를 모두 모아(같은 Wi-Fi 맥·아이패드 것도 섞이니 루프백 먼저) 차례로 시도한다.
// Info.plist NSBonjourServices 에 _remotepairing._tcp 가 있어야 보인다.
// 포트는 접속하지 않고 mDNS 이름 풀기(SRV)로만 읽는다. 예전처럼 접속해서 읽으면 폰 원격 짝 데몬이 '자기 폰에서 온 접속'을
// 거절하며 광고를 다시 돌려(12-15 로그 Rejecting control channel … local machine, Rolling bonjour advert) 바로 뒤 터널이 끊겼다.
static void hanaResolved(DNSServiceRef ref, DNSServiceFlags flags, uint32_t ifIndex, DNSServiceErrorType err,
                         const char *fullname, const char *host, uint16_t portBE, uint16_t txtLen, const unsigned char *txt, void *ctx) {
    if (err != kDNSServiceErr_NoError || !ctx) return;
    NSMutableArray *dst = (__bridge NSMutableArray *)ctx; // remotePairingPorts 가 끝날 때까지 살아 있다
    NSNumber *port = @(ntohs(portBE));
    if (port.intValue && ![dst containsObject:port]) [dst addObject:port];
}

+ (NSArray<NSNumber *> *)remotePairingPorts {
    dispatch_queue_t q = dispatch_queue_create("world.hana.rp-ports", DISPATCH_QUEUE_SERIAL);
    nw_parameters_t params = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    nw_parameters_set_include_peer_to_peer(params, true);
    nw_browser_t browser = nw_browser_create(nw_browse_descriptor_create_bonjour_service("_remotepairing._tcp", "local."), params);
    NSMutableArray<NSNumber *> *loop = [NSMutableArray new], *other = [NSMutableArray new];
    NSMutableArray<NSValue *> *refs = [NSMutableArray new];
    nw_browser_set_browse_results_changed_handler(browser, ^(nw_browse_result_t old, nw_browse_result_t found, bool batchComplete) {
        if (!found || !(nw_browse_result_get_changes(old, found) & nw_browse_result_change_result_added)) return;
        nw_endpoint_t ep = nw_browse_result_copy_endpoint(found);
        const char *name = nw_endpoint_get_bonjour_service_name(ep), *type = nw_endpoint_get_bonjour_service_type(ep),
                   *domain = nw_endpoint_get_bonjour_service_domain(ep);
        if (!name || !type) return;
        nw_browse_result_enumerate_interfaces(found, ^bool(nw_interface_t iface) {
            BOOL isLoop = strncmp(nw_interface_get_name(iface), "lo", 2) == 0;
            DNSServiceRef ref = NULL;
            if (DNSServiceResolve(&ref, 0, nw_interface_get_index(iface), name, type, domain ?: "local.", hanaResolved,
                                  (__bridge void *)(isLoop ? loop : other)) != kDNSServiceErr_NoError) return true;
            DNSServiceSetDispatchQueue(ref, q);
            [refs addObject:[NSValue valueWithPointer:ref]];
            return true;
        });
    });
    nw_browser_set_queue(browser, q);
    nw_browser_start(browser);
    [NSThread sleepForTimeInterval:3];
    __block NSMutableArray<NSNumber *> *out = nil;
    dispatch_sync(q, ^{ // 풀기 응답은 모두 q 에서 오므로 여기서 닫으면 뒤늦은 응답이 없다
        for (NSValue *v in refs) DNSServiceRefDeallocate((DNSServiceRef)v.pointerValue);
        nw_browser_cancel(browser);
        out = [loop mutableCopy];
        for (NSNumber *p in other) if (![out containsObject:p]) [out addObject:p];
    });
    [out removeObject:@49152];
    if (out.count > 3) [out removeObjectsInRange:NSMakeRange(3, out.count - 3)];
    [out addObject:@49152]; // 못 찾으면 예전 그대로
    NSLog(@"[HanaJIT] remote pairing ports %@", out);
    return out;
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
        lastLog = info[@"log"];
        if (!info[@"ok"]) { finish(NO, @"JIT 도우미가 답 없이 끝났어요."); return; }
        finish([info[@"ok"] boolValue], info[@"message"]);
    }];
    [ext setRequestCancellationBlock:^(NSUUID *uuid, NSError *err) {
        finish(NO, [NSString stringWithFormat:@"JIT 도우미가 멈췄어요: %@", err.localizedDescription]);
    }];
    [ext setRequestInterruptionBlock:^(NSUUID *uuid) {
        finish(NO, @"JIT 도우미가 갑자기 꺼졌어요. 다시 시도해 주세요.");
    }];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *ports = self.remotePairingPorts; // 약 3초라 메인 밖에서
        dispatch_async(dispatch_get_main_queue(), ^{
            NSExtensionItem *item = [NSExtensionItem new];
            item.userInfo = @{@"pairing": pairing, @"pid": @(pid), @"script": script ?: @"", @"ports": ports};
            [ext beginExtensionRequestWithInputItems:@[item] completion:^(NSUUID *uuid) {
                if (!uuid) finish(NO, @"JIT 도우미가 시작되지 않았어요.");
            }];
        });
    });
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

+ (BOOL)wifiUp {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) return YES; // 못 재면 막지 않는다
    BOOL up = NO;
    for (struct ifaddrs *i = list; i && !up; i = i->ifa_next)
        up = i->ifa_addr && i->ifa_addr->sa_family == AF_INET && (i->ifa_flags & IFF_UP) && strcmp(i->ifa_name, "en0") == 0;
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
