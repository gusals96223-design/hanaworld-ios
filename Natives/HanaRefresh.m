#import <Security/Security.h>
#import "HanaRefresh.h"
#import "HanaBuiltInJIT.h"
#import "LauncherNavigationController.h"
#import "LauncherSplitViewController.h"
#import "UIKit+hook.h"
#import "utils.h"

#if HANA_REFRESH
char *hana_refresh(const char *req, char *(*cb)(void *ctx, const char *params), void *ctx);
void hana_refresh_free(char *s);
unsigned int hana_refresh_progress(void);
char *hana_rp_check(const char *pairing_file, const char *device_ip, const char *ports);
#endif

static NSString *const kService = @"kr.hanaworld.refresh";
static NSString *const kExpiresKey = @"HanaRefreshExpires";
static NSString *const kAskedKey = @"HanaRefreshAsked";
static NSString *const kAutoTriedKey = @"HanaRefreshAutoTried"; // 묻지 않고 설치를 시작해 본 마지막 판
static BOOL running;
static BOOL quiet; // 앱이 켤 때 알아서 시작한 연장(버튼을 누른 것이 아님)
// 앱 새 판은 이 공개 저장소의 릴리스(태그 b<CI 판 번호>)에서 받는다. CI(hana-build.yml)가 올린다.
static NSString *const kRepo = @"gusals96223-design/hanaworld-ios";
static NSString *const kIpaName = @"org.angelauramc.amethyst-1.0-ios.ipa";

#pragma mark 새 버전 미리 받기(백그라운드)

// 새 버전은 앱을 켜서 알아챈 순간부터 뒤에서(백그라운드 세션) 받아 둔다. 화면을 꺼도, 받는 중 앱이 내려가도 iOS 가 이어 받는다.
static NSURLSession *dlSession;
static double dlFraction;            // 받는 중인 판의 진행(0~1)
static NSInteger dlWaitBuild;        // '새 버전 설치'를 누르고 다 받기를 기다리는 판
static void (^dlDone)(NSString *err); // 그 판을 다 받으면(또는 실패하면) 메인 스레드에서 한 번 부른다

static NSString *storeDir(void) {
    NSString *d = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"HanaRefresh"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

static NSString *ipaPath(NSInteger build) {
    return [storeDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"update-b%ld.ipa", (long)build]];
}

@interface HanaUpdateDownload : NSObject <NSURLSessionDownloadDelegate>
@end

@implementation HanaUpdateDownload
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)n totalBytesWritten:(int64_t)written totalBytesExpectedToWrite:(int64_t)total {
    if (total > 0) dlFraction = (double)written / total;
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)loc {
    // 이 함수가 끝나면 iOS 가 임시 파일을 지우니 여기서 옮긴다. 오류 응답(404 등)은 버린다.
    if (((NSHTTPURLResponse *)t.response).statusCode != 200) return;
    NSString *dst = ipaPath(t.taskDescription.integerValue);
    [NSFileManager.defaultManager removeItemAtPath:dst error:nil];
    [NSFileManager.defaultManager moveItemAtURL:loc toURL:[NSURL fileURLWithPath:dst] error:nil];
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    NSInteger code = ((NSHTTPURLResponse *)t.response).statusCode;
    NSString *err = e ? e.localizedDescription : (code != 200 ? [NSString stringWithFormat:@"HTTP %ld", (long)code] : nil);
    NSInteger build = t.taskDescription.integerValue;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (build != dlWaitBuild || !dlDone || e.code == NSURLErrorCancelled) return;
        void (^cb)(NSString *) = dlDone;
        dlDone = nil;
        cb(err);
    });
}
@end

@implementation HanaRefresh

#pragma mark 남은 기간

+ (NSDate *)expiryDate {
    NSDate *best = [NSUserDefaults.standardUserDefaults objectForKey:kExpiresKey];
    // embedded.mobileprovision 은 서명(CMS)된 plist. 안의 <?xml … </plist> 만 꺼내 읽는다.
    NSData *raw = [NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"embedded" withExtension:@"mobileprovision"]];
    if (raw) {
        NSRange a = [raw rangeOfData:[@"<?xml" dataUsingEncoding:NSASCIIStringEncoding] options:0 range:NSMakeRange(0, raw.length)];
        NSRange b = [raw rangeOfData:[@"</plist>" dataUsingEncoding:NSASCIIStringEncoding] options:0 range:NSMakeRange(0, raw.length)];
        if (a.location != NSNotFound && b.location != NSNotFound && b.location > a.location) {
            NSData *xml = [raw subdataWithRange:NSMakeRange(a.location, NSMaxRange(b) - a.location)];
            NSDictionary *p = [NSPropertyListSerialization propertyListWithData:xml options:0 format:nil error:nil];
            NSDate *d = [p isKindOfClass:NSDictionary.class] ? p[@"ExpirationDate"] : nil;
            if ([d isKindOfClass:NSDate.class] && (!best || [d compare:best] == NSOrderedDescending)) best = d;
        }
    }
    return best;
}

#pragma mark 계정(키체인)

+ (NSDictionary *)savedAccount {
    NSDictionary *q = @{(id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: kService,
                        (id)kSecReturnAttributes: @YES, (id)kSecReturnData: @YES, (id)kSecMatchLimit: (id)kSecMatchLimitOne};
    CFTypeRef out = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) != errSecSuccess) return nil;
    NSDictionary *item = CFBridgingRelease(out);
    NSString *pw = [[NSString alloc] initWithData:item[(id)kSecValueData] encoding:NSUTF8StringEncoding];
    NSString *email = item[(id)kSecAttrAccount];
    return email.length && pw.length ? @{@"email": email, @"password": pw} : nil;
}

+ (void)forgetAccount {
    SecItemDelete((__bridge CFDictionaryRef)@{(id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: kService});
}

+ (void)saveEmail:(NSString *)email password:(NSString *)pw {
    [self forgetAccount];
    SecItemAdd((__bridge CFDictionaryRef)@{(id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: kService,
        (id)kSecAttrAccount: email, (id)kSecValueData: [pw dataUsingEncoding:NSUTF8StringEncoding],
        (id)kSecAttrAccessible: (id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly}, NULL);
}

#pragma mark 화면

// currentVC() 는 알림창에서 멈춰서, "연장 중…" 창이 떠 있으면 그 위에 인증 창을 못 띄운다.
static UIViewController *topVC(void) {
    UIViewController *vc = UIWindow.mainWindow.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

+ (void)alert:(NSString *)title message:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleCancel handler:nil]];
    [topVC() presentViewController:a animated:YES completion:nil];
}

+ (NSString *)dayText:(NSDate *)d {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"ko_KR"];
    f.dateFormat = @"M월 d일";
    return [f stringFromDate:d];
}

+ (void)askAccountThen:(void (^)(void))next {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"앱 기간 연장"
        message:@"무료로 설치한 앱은 7일마다 연장해야 열려요.\n설치할 때 쓴 애플 계정을 넣으면 앞으로 알아서 연장해요.\n\n비밀번호는 이 폰에만 저장되고 애플에만 보내져요."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.placeholder = @"애플 계정 이메일";
        t.keyboardType = UIKeyboardTypeEmailAddress;
        t.textContentType = UITextContentTypeUsername;
        t.autocapitalizationType = UITextAutocapitalizationTypeNone;
        t.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
        t.placeholder = @"비밀번호";
        t.secureTextEntry = YES;
        t.textContentType = UITextContentTypePassword;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"나중에" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"연장하기" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *email = [a.textFields[0].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *pw = a.textFields[1].text;
        if (!email.length || !pw.length) return;
        [self saveEmail:email password:pw];
        next();
    }]];
    [topVC() presentViewController:a animated:YES completion:nil];
}

#pragma mark 2단계 인증(백그라운드 스레드에서 불림)

#if HANA_REFRESH
static char *askCode(void *ctx, const char *paramsJSON) {
    NSDictionary *p = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:paramsJSON length:strlen(paramsJSON)] options:0 error:nil];
    NSArray *numbers = [p[@"numbers"] isKindOfClass:NSArray.class] ? p[@"numbers"] : @[];
    BOOL sms = [p[@"sms"] boolValue];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *answer = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *msg = sms ? @"문자로 온 6자리 숫자를 넣어 주세요." : @"이 폰(또는 내 다른 애플 기기)에 뜬 '허용'을 누르고 6자리 숫자를 넣어 주세요.";
        if ([p[@"lastError"] isKindOfClass:NSString.class]) msg = [@"숫자가 맞지 않아요. 다시 넣어 주세요.\n" stringByAppendingString:msg];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"애플 인증 숫자" message:msg preferredStyle:UIAlertControllerStyleAlert];
        [a addTextFieldWithConfigurationHandler:^(UITextField *t) {
            t.placeholder = @"6자리 숫자";
            t.keyboardType = UIKeyboardTypeNumberPad;
            t.textContentType = UITextContentTypeOneTimeCode;
        }];
        [a addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            answer = a.textFields[0].text; dispatch_semaphore_signal(done);
        }]];
        NSDictionary *first = numbers.firstObject;
        if (!sms && [first isKindOfClass:NSDictionary.class]) {
            NSString *title = [NSString stringWithFormat:@"문자로 받기(끝자리 %@)", first[@"lastTwoDigits"] ?: @""];
            [a addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                answer = [NSString stringWithFormat:@"sms:%@", first[@"id"]]; dispatch_semaphore_signal(done);
            }]];
        }
        [a addAction:[UIAlertAction actionWithTitle:@"그만두기" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
            dispatch_semaphore_signal(done);
        }]];
        [topVC() presentViewController:a animated:YES completion:nil];
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return answer.length ? strdup(answer.UTF8String) : NULL;
}
#endif

#pragma mark 새 판

// 이 앱의 판 번호. CI 가 Natives/resources/hana-build.txt 에 적는다(없으면 0 = 직접 빌드, 새 판 안 물음).
+ (NSInteger)myBuild {
    NSString *p = [NSBundle.mainBundle pathForResource:@"hana-build" ofType:@"txt"];
    return p ? [[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil] integerValue] : 0;
}

// 공개 릴리스의 가장 새 판 번호. 못 읽으면(인터넷 없음 등) 0. 결과는 메인 스레드에서.
+ (void)latestBuild:(void (^)(NSInteger))done {
    NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", kRepo]];
    NSURLRequest *r = [NSURLRequest requestWithURL:u cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *res, NSError *e) {
        NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        NSString *tag = [j isKindOfClass:NSDictionary.class] ? j[@"tag_name"] : nil;
        NSInteger n = [tag isKindOfClass:NSString.class] && [tag hasPrefix:@"b"] ? [tag substringFromIndex:1].integerValue : 0;
        dispatch_async(dispatch_get_main_queue(), ^{ done(n); });
    }] resume];
}

+ (void)setupDownloads {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // 켤 때 같은 이름으로 다시 만들어야 앱이 꺼진 동안 끝난 받기 결과도 넘겨받는다.
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration backgroundSessionConfigurationWithIdentifier:@"kr.hanaworld.update"];
        c.allowsCellularAccess = NO; // 약 200MB. 와이파이에서만
        dlSession = [NSURLSession sessionWithConfiguration:c delegate:[HanaUpdateDownload new] delegateQueue:nil];
        // 이미 깔린 판 이하의 파일(설치 뒤 남은 것)은 지운다.
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:storeDir() error:nil]) {
            if ([f hasPrefix:@"update-b"] && [f substringFromIndex:8].integerValue <= self.myBuild)
                [NSFileManager.defaultManager removeItemAtPath:[storeDir() stringByAppendingPathComponent:f] error:nil];
        }
    });
}

// build 판을 뒤에서 받기 시작(이미 받는 중이면 그대로). done 을 주면 다 받았을 때(또는 실패) 부른다. 메인 스레드에서.
+ (void)prefetch:(NSInteger)build then:(void (^)(NSString *err))done {
    [self setupDownloads];
    [dlSession getAllTasksWithCompletionHandler:^(NSArray<NSURLSessionTask *> *tasks) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if ([NSFileManager.defaultManager fileExistsAtPath:ipaPath(build)]) { if (done) done(nil); return; }
            BOOL have = NO;
            for (NSURLSessionTask *t in tasks) {
                if (t.taskDescription.integerValue == build) have = YES; else [t cancel]; // 옛 판 받기는 멈춘다
            }
            // 받아만 두고 안 깐 사이 더 새 판이 나온 경우: 옛 설치 파일(약 200MB)을 남기지 않는다.
            for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:storeDir() error:nil])
                if ([f hasPrefix:@"update-b"]) [NSFileManager.defaultManager removeItemAtPath:[storeDir() stringByAppendingPathComponent:f] error:nil];
            if (done) { dlWaitBuild = build; dlDone = done; }
            if (have) return;
            dlFraction = 0;
            NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/download/b%ld/%@", kRepo, (long)build, kIpaName]];
            NSURLSessionDownloadTask *t = [dlSession downloadTaskWithURL:u];
            t.taskDescription = @(build).stringValue;
            [t resume];
        });
    }];
}

+ (BOOL)expiringSoon {
    NSDate *exp = self.expiryDate;
    return !exp || [exp timeIntervalSinceNow] <= 3 * 86400;
}

// 켤 때 알아서 하는 연장. 3일 아래면 꼭 하고, 아직 넉넉하면 지난 연장에서 12시간이 지났을 때 아무것도 묻지 않고 할 수 있을 때만 한다.
// 3일 기준만 두면 주말에만 켜는 사람은 한 번도 안 걸리고 끝나 PC 로 다시 깔아야 한다.
+ (void)autoRenew {
    if (self.expiringSoon || ([self.expiryDate timeIntervalSinceNow] <= 6.5 * 86400 && self.launcherIdle && self.savedAccount
        && !HanaBuiltInJIT.unavailableReason && HanaBuiltInJIT.wifiUp && HanaBuiltInJIT.tunnelUp)) [self start:0];
}

// 첫 화면에 아무 창도 없고 게임 준비 중도 아닐 때만 YES. 게임이 켜지면 rootViewController 가 게임 화면으로 바뀐다.
+ (BOOL)launcherIdle {
    UISplitViewController *root = (id)UIWindow.mainWindow.rootViewController;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || ![root isKindOfClass:LauncherSplitViewController.class] || root.presentedViewController) return NO;
    LauncherNavigationController *nav = (id)root.viewControllers.lastObject;
    return [nav isKindOfClass:LauncherNavigationController.class] && nav.progressViewMain.hidden;
}

// 새 판이 있으면 깔고, 없으면(또는 '나중에') 필요할 때만 기간 연장. manual = '앱 기간 연장' 버튼.
// 애플 계정이 저장된 폰은 묻지 않고 다 받는 대로 설치한다(12-25 사용자 "자동 업데이트 되게"). 그사이 게임을 시작했으면 다음에 켤 때 설치한다.
// 같은 판을 해 봤는데도 옛 판이면 실패한 것이라, 켤 때마다 되풀이하지 않고 묻는다.
+ (void)checkUpdateManual:(BOOL)manual {
    quiet = !manual;
    [self latestBuild:^(NSInteger latest) {
        NSInteger mine = self.myBuild;
        if (mine > 0 && latest > mine) {
            NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
            if (!manual && [prefs integerForKey:kAutoTriedKey] != latest && self.savedAccount && HanaBuiltInJIT.wifiUp && !HanaBuiltInJIT.unavailableReason) {
                [self prefetch:latest then:^(NSString *err) {
                    if (!self.launcherIdle) return;
                    if (!err) { [prefs setInteger:latest forKey:kAutoTriedKey]; [self start:latest]; }
                    else [self autoRenew];
                }];
                return;
            }
            [self prefetch:latest then:nil];
            BOOL ready = [NSFileManager.defaultManager fileExistsAtPath:ipaPath(latest)];
            NSString *msg = ready
                ? @"새 버전을 미리 받아 두었어요. 설치만 하면 돼요.\n고친 점이 바로 들어가고 7일 기간도 새로 받아요.\n설치가 끝나면 앱이 꺼져요. 다시 켜 주세요."
                : @"새 버전을 뒤에서 받고 있어요(약 200MB, 와이파이에서만).\n'새 버전 설치'를 누르면 다 받는 대로 바로 설치해요.\n고친 점이 바로 들어가고 7일 기간도 새로 받아요.\n설치가 끝나면 앱이 꺼져요. 다시 켜 주세요.";
            UIAlertController *a = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"새 버전이 나왔어요 (b%ld → b%ld)", (long)mine, (long)latest]
                message:msg preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"나중에" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
                if (manual) [self start:0]; else [self autoRenew];
            }]];
            [a addAction:[UIAlertAction actionWithTitle:@"새 버전 설치" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                [self start:latest];
            }]];
            [topVC() presentViewController:a animated:YES completion:nil];
            return;
        }
        if (manual) [self start:0]; else [self autoRenew];
    }];
}

#pragma mark 연장

+ (void)checkAtLaunch {
    [self setupDownloads];
    // 처음 켤 때 한 번 애플 계정을 받아 두면, 그 뒤엔 켤 때 알아서 연장한다(autoRenew).
    if (!self.savedAccount) {
        // 계정을 안 넣었어도 새 판은 켤 때마다 묻는다(받기를 누르면 그때 계정을 묻는다). 기간 연장만은 처음 한 번만 묻는다.
        if ([NSUserDefaults.standardUserDefaults boolForKey:kAskedKey]) {
            [self latestBuild:^(NSInteger latest) {
                if (self.myBuild > 0 && latest > self.myBuild) [self checkUpdateManual:NO];
            }];
            return;
        }
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:kAskedKey];
        [self askAccountThen:^{ [self run]; }];
        return;
    }
    [self checkUpdateManual:NO];
}

+ (void)runManually {
    [self checkUpdateManual:YES];
}

+ (void)run {
    [self checkUpdateManual:YES];
}

// build 0 = 기간만 연장, 그 밖 = 그 판을 받아 다시 설치(새 프로필이 들어가 기간도 연장된다).
+ (void)checkPairing:(void (^)(NSString *))done {
#if HANA_REFRESH
    NSString *path = HanaBuiltInJIT.pairingFilePath;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *ports = [HanaBuiltInJIT.remotePairingPorts componentsJoinedByString:@","];
        char *out = hana_rp_check(path.UTF8String, "10.7.0.1", ports.UTF8String);
        NSString *res = out ? @(out) : nil;
        hana_refresh_free(out);
        dispatch_async(dispatch_get_main_queue(), ^{ done(res); });
    });
#else
    done(nil);
#endif
}

+ (void)start:(NSInteger)build {
#if !HANA_REFRESH
    [self alert:@"앱 기간 연장" message:@"이 판에는 연장 기능이 없어요."];
#else
    if (running) return;
    NSString *why = HanaBuiltInJIT.unavailableReason;
    if (why) { [self alert:@"앱 기간 연장" message:why]; return; }
    if ([HanaBuiltInJIT askTunnelFrom:topVC() retry:^{ [self start:build]; }]) return;
    if (!HanaBuiltInJIT.wifiUp) { [self alert:build ? @"새 버전 설치" : @"앱 기간 연장" message:@"와이파이에 연결한 뒤 다시 눌러 주세요.\n휴대폰이 와이파이에서만 이 연결을 받아 줘요."]; return; }
    NSDictionary *acct = self.savedAccount;
    if (!acct) { [self askAccountThen:^{ [self start:build]; }]; return; }

    running = YES;
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:build ? @"새 버전 설치 중…" : @"앱 기간 연장 중…" message:@"" preferredStyle:UIAlertControllerStyleAlert];
    // 진행 막대는 알림 맨 아래 빈 줄(메시지 끝 \n\n) 자리에 둔다.
    UIProgressView *bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [wait.view addSubview:bar];
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:wait.view.leadingAnchor constant:20],
        [bar.trailingAnchor constraintEqualToAnchor:wait.view.trailingAnchor constant:-20],
        [bar.bottomAnchor constraintEqualToAnchor:wait.view.bottomAnchor constant:-20]]];
    void (^show)(NSString *, float) = ^(NSString *line, float f) {
        wait.message = [NSString stringWithFormat:@"%@\n앱을 닫거나 화면을 끄지 말고 기다려 주세요.%@\n\n", line, build ? @"\n끝나면 앱이 꺼져요. 다시 켜 주세요." : @""];
        [bar setProgress:f animated:YES];
    };
    show(build ? @"새 버전 받는 중" : @"애플에 연결하는 중", 0);
    [topVC() presentViewController:wait animated:YES completion:nil];
    UIApplication.sharedApplication.idleTimerDisabled = YES; // 설치하는 동안 화면이 꺼지면 앱이 멈춘다

    // 새 버전: 받기 0~50% → 애플 계정 → 서명 → 설치. 연장: 애플 계정 → 기간 넣기. 0.3초마다 다시 그린다.
    __block BOOL downloading = build != 0, started = NO;
    NSTimer *tick = [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:YES block:^(NSTimer *t) {
        if (downloading) { show([NSString stringWithFormat:@"새 버전 받는 중 %d%%", (int)(dlFraction * 100)], dlFraction * 0.5); return; }
        if (!started) return;
        unsigned int p = hana_refresh_progress(), stage = MIN(p / 1000, 4u);
        float in = (p % 1000) / 1000.0f;
        static NSString *const names[] = {@"준비하는 중", @"애플 계정 확인 중", @"앱 서명 중", @"폰에 설치하는 중", @"새 기간 넣는 중"};
        static const float from[] = {0.5f, 0.5f, 0.55f, 0.65f, 0.5f}, span[] = {0, 0.05f, 0.10f, 0.35f, 0.5f};
        NSString *line = stage == 3 ? [NSString stringWithFormat:@"%@ %d%%", names[3], (int)(in * 100)] : names[stage];
        show(line, build ? from[stage] + span[stage] * in : (stage == 4 ? 0.5f + 0.5f * in : 0.3f));
    }];

    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *store = storeDir();
    NSMutableDictionary *req = [@{
        @"email": acct[@"email"], @"password": acct[@"password"],
        @"anisette": @"mac-ani.jkcoxson.com", // PC 설치기 기본값과 같게
        @"storage_dir": store,
        @"pairing_file": HanaBuiltInJIT.pairingFilePath ?: [docs stringByAppendingPathComponent:@"pairingFile.plist"],
        @"bundle_id": NSBundle.mainBundle.bundleIdentifier,
        @"device_ip": @"10.7.0.1",
    } mutableCopy];
    if (build) {
        req[@"ipa_url"] = [NSString stringWithFormat:@"https://github.com/%@/releases/download/b%ld/%@", kRepo, (long)build, kIpaName];
        // PC 설치기가 넣어 준 인증서 키. 있으면 설치기 인증서를 다시 써서 무료 계정 인증서 한도(2개)에 안 걸린다.
        req[@"cert_key"] = [docs stringByAppendingPathComponent:@"HanaRefresh-cert.key"];
    }
    void (^end)(NSDictionary *) = ^(NSDictionary *res) {
        [tick invalidate];
        running = NO;
        UIApplication.sharedApplication.idleTimerDisabled = NO;
        [wait dismissViewControllerAnimated:YES completion:^{ [self finish:res updated:build != 0]; }];
    };
    void (^install)(void) = ^{
        downloading = NO;
        // 미리 받은 파일을 넘긴다. 없으면 Rust 가 ipa_url 로 직접 받는다.
        if (build) req[@"ipa_file"] = ipaPath(build);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            // iOS 27 은 원격 짝 포트를 켤 때마다 바꾼다. 49152 고정이면 새 버전 설치도 그 폰에서 끊긴다.
            req[@"rsd_ports"] = HanaBuiltInJIT.remotePairingPorts;
            NSString *reqJSON = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:req options:0 error:nil] encoding:NSUTF8StringEncoding];
            started = YES;
            char *out = hana_refresh(reqJSON.UTF8String, askCode, NULL);
            NSDictionary *res = out ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:out length:strlen(out)] options:0 error:nil] : nil;
            hana_refresh_free(out);
            dispatch_async(dispatch_get_main_queue(), ^{ end(res); });
        });
    };
    if (!build) { install(); return; }
    [self prefetch:build then:^(NSString *err) {
        if (err) end(@{@"ok": @NO, @"step": @"download", @"error": err});
        else install();
    }];
#endif
}

+ (void)finish:(NSDictionary *)res updated:(BOOL)updated {
    NSLog(@"[HanaRefresh] %@ %@", res[@"step"] ?: @"ok", res[@"error"] ?: @"");
    if ([res[@"ok"] boolValue] && updated) {
        // 보통은 설치가 끝나며 앱이 먼저 꺼져 여기까지 오지 않는다.
        [self alert:@"새 버전 설치 완료" message:@"앱을 완전히 닫고 다시 켜 주세요."];
        return;
    }
    if ([res[@"ok"] boolValue]) {
        NSDate *exp = [NSDate dateWithTimeIntervalSince1970:[res[@"expires"] doubleValue]];
        [NSUserDefaults.standardUserDefaults setObject:exp forKey:kExpiresKey];
        if (quiet) return; // 알아서 한 연장은 누를 것 없이 창만 닫힌다
        [self alert:@"연장 완료" message:[NSString stringWithFormat:@"%@까지 앱을 쓸 수 있어요.\n앞으로는 앱을 켤 때 알아서 연장해요.", [self dayText:exp]]];
        return;
    }
    NSString *step = res[@"step"], *err = res[@"error"] ?: @"";
    if ([step isEqualToString:@"cancel"]) return;
    // 아직 넉넉하면 다음에 켤 때 다시 한다. 비밀번호가 틀린 것만은 바로 알린다(켤 때마다 틀리면 애플 계정이 잠긴다).
    if (quiet && !updated && !self.expiringSoon && ![step isEqualToString:@"auth"]) return;
    // 사용자가 화면 글을 그대로 알려 줄 수 있게 원인 한 줄을 붙인다.
    NSString *detail = [NSString stringWithFormat:@"\n\n(%@: %@)", step ?: @"?", err.length > 160 ? [err substringToIndex:160] : err];
    if ([step isEqualToString:@"auth"]) {
        [self forgetAccount];
        [self alert:@"애플 로그인 실패" message:[@"이메일이나 비밀번호가 맞지 않아요.\n'앱 기간 연장'을 다시 눌러 넣어 주세요." stringByAppendingString:detail]];
    } else if ([step isEqualToString:@"blocked"]) {
        // 애플이 앱을 거절한 것일 수 있어 계정을 바로 지우지 않는다(12-25 에 모두 "비밀번호가 맞지 않아요"로 잘못 안내됨).
        // 정말 잘못 넣은 사람도 같은 번호를 받을 수 있어, 다시 넣을 길은 남긴다.
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"애플이 로그인을 받지 않았어요"
            message:[@"이메일과 비밀번호를 맞게 넣었다면 이 화면을 찍어 운영진에게 보내 주세요." stringByAppendingString:detail] preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"계정 다시 넣기" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            [self forgetAccount];
            [self runManually];
        }]];
        [a addAction:[UIAlertAction actionWithTitle:@"확인" style:UIAlertActionStyleCancel handler:nil]];
        [topVC() presentViewController:a animated:YES completion:nil];
    } else if ([step isEqualToString:@"sign"]) {
        [self alert:@"새 버전을 설치하지 못했어요" message:[@"잠시 뒤 다시 받아 주세요.\n계속 안 되면 이 화면을 찍어 운영진에게 보내 주세요." stringByAppendingString:detail]];
    } else if ([step isEqualToString:@"install"]) {
        [self alert:@"새 버전을 설치하지 못했어요" message:[@"폰 저장 공간이 1GB 넘게 남았는지 보고 다시 받아 주세요." stringByAppendingString:detail]];
    } else if ([step isEqualToString:@"download"]) {
        [self alert:@"새 버전을 받지 못했어요" message:[@"와이파이 연결을 확인하고 다시 받아 주세요." stringByAppendingString:detail]];
    } else if ([step isEqualToString:@"apple"] && [err containsString:@"not found"]) {
        [self alert:@"연장할 수 없어요" message:[@"이 앱을 설치한 애플 계정과 다른 계정이에요.\n설치할 때 쓴 계정으로 다시 넣어 주세요. 기억나지 않으면 운영진에게 문의해 주세요." stringByAppendingString:detail]];
        [self forgetAccount];
    } else if ([step isEqualToString:@"device"] && [err containsString:@"PairVerifyFailed"]) {
        // 휴대폰이 원격 짝을 거절(앱 안 JIT 의 끊김과 같은 원인). WireGuard 를 다시 켜도 안 풀린다.
        [self alert:@"연결 정보가 맞지 않아요" message:[@"이 화면을 찍어 운영진에게 보내 주세요." stringByAppendingString:detail]];
    } else if ([step isEqualToString:@"device"]) {
        [self alert:@"연장하지 못했어요" message:[@"WireGuard 앱에서 HanaWorldJIT 연결이 켜져 있는지 보고 다시 눌러 주세요." stringByAppendingString:detail]];
    } else {
        [self alert:@"연장하지 못했어요" message:[@"인터넷 연결을 확인하고 '앱 기간 연장'을 다시 눌러 주세요." stringByAppendingString:detail]];
    }
}

@end
