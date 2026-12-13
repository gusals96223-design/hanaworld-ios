#import <Security/Security.h>
#import "HanaRefresh.h"
#import "HanaBuiltInJIT.h"
#import "UIKit+hook.h"
#import "utils.h"

#if HANA_REFRESH
char *hana_refresh(const char *req, char *(*cb)(void *ctx, const char *params), void *ctx);
void hana_refresh_free(char *s);
#endif

static NSString *const kService = @"kr.hanaworld.refresh";
static NSString *const kExpiresKey = @"HanaRefreshExpires";
static NSString *const kAskedKey = @"HanaRefreshAsked";
static BOOL running;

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

#pragma mark 연장

+ (void)checkAtLaunch {
    // 처음 켤 때 한 번 애플 계정을 받아 두면, 그 뒤엔 남은 날이 3일 아래로 줄 때마다 켤 때 알아서 연장한다.
    if (!self.savedAccount) {
        if ([NSUserDefaults.standardUserDefaults boolForKey:kAskedKey]) return;
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:kAskedKey];
        [self askAccountThen:^{ [self run]; }];
        return;
    }
    NSDate *exp = self.expiryDate;
    if (exp && [exp timeIntervalSinceNow] > 3 * 86400) return;
    [self run];
}

+ (void)runManually {
    [self run];
}

+ (void)run {
#if !HANA_REFRESH
    [self alert:@"앱 기간 연장" message:@"이 판에는 연장 기능이 없어요."];
#else
    if (running) return;
    NSString *why = HanaBuiltInJIT.unavailableReason;
    if (why) { [self alert:@"앱 기간 연장" message:why]; return; }
    if ([HanaBuiltInJIT askTunnelFrom:topVC() retry:^{ [self run]; }]) return;
    NSDictionary *acct = self.savedAccount;
    if (!acct) { [self askAccountThen:^{ [self run]; }]; return; }

    running = YES;
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:@"앱 기간 연장 중…" message:@"애플에서 새 7일 기간을 받고 있어요.\n잠시만 기다려 주세요." preferredStyle:UIAlertControllerStyleAlert];
    [topVC() presentViewController:wait animated:YES completion:nil];

    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *store = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"HanaRefresh"];
    [NSFileManager.defaultManager createDirectoryAtPath:store withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *req = @{
        @"email": acct[@"email"], @"password": acct[@"password"],
        @"anisette": @"mac-ani.jkcoxson.com", // PC 설치기 기본값과 같게
        @"storage_dir": store,
        @"pairing_file": HanaBuiltInJIT.pairingFilePath ?: [docs stringByAppendingPathComponent:@"pairingFile.plist"],
        @"bundle_id": NSBundle.mainBundle.bundleIdentifier,
        @"device_ip": @"10.7.0.1",
    };
    NSString *reqJSON = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:req options:0 error:nil] encoding:NSUTF8StringEncoding];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char *out = hana_refresh(reqJSON.UTF8String, askCode, NULL);
        NSDictionary *res = out ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:out length:strlen(out)] options:0 error:nil] : nil;
        hana_refresh_free(out);
        dispatch_async(dispatch_get_main_queue(), ^{
            running = NO;
            [wait dismissViewControllerAnimated:YES completion:^{ [self finish:res]; }];
        });
    });
#endif
}

+ (void)finish:(NSDictionary *)res {
    NSLog(@"[HanaRefresh] %@ %@", res[@"step"] ?: @"ok", res[@"error"] ?: @"");
    if ([res[@"ok"] boolValue]) {
        NSDate *exp = [NSDate dateWithTimeIntervalSince1970:[res[@"expires"] doubleValue]];
        [NSUserDefaults.standardUserDefaults setObject:exp forKey:kExpiresKey];
        [self alert:@"연장 완료" message:[NSString stringWithFormat:@"%@까지 앱을 쓸 수 있어요.\n남은 날이 3일 아래로 줄면 앱을 켤 때 또 알아서 연장해요.", [self dayText:exp]]];
        return;
    }
    NSString *step = res[@"step"], *err = res[@"error"] ?: @"";
    if ([step isEqualToString:@"cancel"]) return;
    // 사용자가 화면 글을 그대로 알려 줄 수 있게 원인 한 줄을 붙인다.
    NSString *detail = [NSString stringWithFormat:@"\n\n(%@: %@)", step ?: @"?", err.length > 160 ? [err substringToIndex:160] : err];
    if ([step isEqualToString:@"auth"]) {
        [self forgetAccount];
        [self alert:@"애플 로그인 실패" message:[@"이메일이나 비밀번호가 맞지 않아요.\n'앱 기간 연장'을 다시 눌러 넣어 주세요." stringByAppendingString:detail]];
    } else if ([err containsString:@"not found"]) {
        [self alert:@"연장할 수 없어요" message:[@"이 앱을 설치한 애플 계정과 다른 계정이에요.\n설치할 때 쓴 계정으로 다시 넣거나, PC 설치기로 한 번 다시 설치해 주세요." stringByAppendingString:detail]];
        [self forgetAccount];
    } else if ([step isEqualToString:@"device"]) {
        [self alert:@"연장하지 못했어요" message:[@"WireGuard 앱에서 HanaWorldJIT 연결이 켜져 있는지 보고 다시 눌러 주세요." stringByAppendingString:detail]];
    } else {
        [self alert:@"연장하지 못했어요" message:[@"인터넷 연결을 확인하고 '앱 기간 연장'을 다시 눌러 주세요." stringByAppendingString:detail]];
    }
}

@end
