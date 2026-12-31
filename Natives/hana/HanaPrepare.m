// 하나월드 접속 준비: 8163 인증 → 서명된 모드팩 목록 → 받기·검사 → 폰 설정 적용.
// 안드로이드 하나 앱 HanaInstaller.prepare · HanaProtocol 을 옮긴 것. 계정 토큰은 Mojang 으로만 보내고 기록하지 않는다.
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>
#import <Security/Security.h>
#import <errno.h>
#import <fcntl.h>
#import <netdb.h>
#import <poll.h>
#import <sys/socket.h>
#import <unistd.h>
#import "HanaPrepare.h"
#import "../authenticator/BaseAuthenticator.h"
#import "../LauncherPreferences.h"
#import "../PLProfiles.h"

NSString *const HanaVersionId = @"fabric-loader-0.20.1-1.21.1";
static NSString *const kProfileName = @"하나월드";
static NSString *const kServer = @"play.hanaworldmc.kr:25565";
static NSString *const kPatch = @"http://play.hanaworldmc.kr:8163/patch/";
// 12-17 TCPShield 전환: 25565 밖 포트(8163)는 막히므로 목록·파일을 GitHub 릴리스에서 먼저 받는다(PC 7.5.0·안드로이드와 같은 자산).
static NSString *const kMirrorIndex = @"https://github.com/gusals96223-design/hanaworld-launcher/releases/download/patch-index/";
static NSString *const kMirrorFiles = @"https://github.com/gusals96223-design/hanaworld-launcher/releases/download/patch-files/";
static NSString *const kPublicKey = @"MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEm+CcuZoIfHaz9NCXUKODvMO3/dPxFpPWa8EgX+zP3EC3smJvy7yPCFugfVhOlpVWKEroFqyHRVi2a7E+oXjNWw==";
// 서버 HanaPack LauncherGate 는 client=pc|mobile 만 받고 mobile 최소 판(min-version.mobile)과 이 번호를 비교한다.
// 안드로이드 versionCode 와 같은 규칙(2026-01-01 00:00 한국 시각부터 지난 분 + 1000)으로 CI 가 hana-version.txt 에 적는다.
// ponytail: 파일이 없는 직접 빌드는 예전 고정값 490000. 서버가 ios 를 따로 받게 되면 client=ios 로 나눌 것.
static NSString *clientVersion(void) {
    static NSString *v;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *p = [NSBundle.mainBundle pathForResource:@"hana-version" ofType:@"txt"];
        NSInteger n = p ? [[NSString stringWithContentsOfFile:p encoding:NSUTF8StringEncoding error:nil] integerValue] : 0;
        v = n > 0 ? [NSString stringWithFormat:@"%ld", (long)n] : @"490000";
    });
    return v;
}
static NSString *userAgent(void) {
    return [NSString stringWithFormat:@"HanaWorldMobile/%@ (PC protocol 7.4.0)", clientVersion()];
}
// 안드로이드 assets/hana/mobile-skip.txt 와 같은 목록: 휴대폰에서 못 쓰는 모드·팩은 받지 않는다.
static NSArray<NSString *> *skipList(void) {
    return @[@"/mods/iris-", @"/shaderpacks/", @"/mods/craftpresence-", @"/mods/unilib-", @"/mods/koreanpatch-", @"/mods/dynamic-fps-",
        @"/mods/lambdynamiclights-", @"/mods/particlerain-", @"/mods/fallingleaves-", @"/mods/visuality-", @"/mods/make_bubbles_pop-",
        @"/mods/wakes-", @"/mods/softimprints-", @"/mods/presencefootsteps-", @"/mods/notenoughanimations-",
        @"/mods/entity_texture_features-", @"/mods/melody_", @"/mods/punchy-moves-", @"/resourcepacks/fluidfoolish-"];
}

#define HANA_FAIL(msg) @throw [NSException exceptionWithName:@"Hana" reason:(msg) userInfo:nil]
#define HANA_REJECTED() @throw [NSException exceptionWithName:@"HanaRejected" reason:@"서버 인증이 거절됐어요. 계정을 다시 로그인한 뒤 시도해 주세요." userInfo:nil]

static void noSpace(long long missing) {
    @throw [NSException exceptionWithName:@"HanaNoSpace" reason:[NSString stringWithFormat:@"휴대폰 저장 공간이 모자라요. %lldMB 이상 비운 뒤 다시 눌러 주세요.", MAX(missing >> 20, 1)] userInfo:nil];
}

#pragma mark 도우미

static NSString *hexOf(const unsigned char *bytes, size_t length) {
    NSMutableString *s = [NSMutableString stringWithCapacity:length * 2];
    for (size_t i = 0; i < length; i++) [s appendFormat:@"%02x", bytes[i]];
    return s;
}
static NSString *sha256Hex(NSData *data) {
    unsigned char md[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, md);
    return hexOf(md, sizeof md);
}
static NSString *fileDigest(NSString *path, BOOL sha256) {
    NSFileHandle *in = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!in) return nil;
    CC_SHA1_CTX c1; CC_SHA256_CTX c2;
    if (sha256) CC_SHA256_Init(&c2); else CC_SHA1_Init(&c1);
    while (YES) {
        @autoreleasepool {
            NSData *chunk = [in readDataOfLength:1 << 20];
            if (chunk.length == 0) break;
            if (sha256) CC_SHA256_Update(&c2, chunk.bytes, (CC_LONG)chunk.length);
            else CC_SHA1_Update(&c1, chunk.bytes, (CC_LONG)chunk.length);
        }
    }
    [in closeFile];
    unsigned char md[CC_SHA256_DIGEST_LENGTH];
    if (sha256) { CC_SHA256_Final(md, &c2); return hexOf(md, CC_SHA256_DIGEST_LENGTH); }
    CC_SHA1_Final(md, &c1); return hexOf(md, CC_SHA1_DIGEST_LENGTH);
}
static BOOL isHex(NSString *s, NSUInteger length) {
    if (![s isKindOfClass:NSString.class] || s.length != length) return NO;
    return [s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet].location == NSNotFound;
}
static long long fileSize(NSString *path) {
    NSDictionary *a = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    return a && [a.fileType isEqualToString:NSFileTypeRegular] ? a.fileSize : -1;
}
// 크기와 해시(sha256 이 있으면 그것, 없으면 sha1)가 목록과 같은가
static BOOL matches(NSString *path, NSDictionary *entry) {
    if (fileSize(path) != [entry[@"size"] longLongValue]) return NO;
    NSString *expected = [entry[@"sha256"] isKindOfClass:NSString.class] ? entry[@"sha256"] : @"";
    BOOL use256 = expected.length > 0;
    if (!use256) expected = entry[@"sha1"];
    return [[fileDigest(path, use256) lowercaseString] isEqualToString:[expected lowercaseString]];
}
static void ensureDir(NSString *dir) {
    if (![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil])
        HANA_FAIL(@"폴더를 만들지 못했어요. 휴대폰 저장 공간을 확인해 주세요.");
}
static void writeText(NSString *path, NSString *text) {
    ensureDir(path.stringByDeletingLastPathComponent);
    if (![text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) HANA_FAIL(@"설정 파일을 쓰지 못했어요. 휴대폰 저장 공간을 확인해 주세요.");
}
static NSString *readText(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}
static id readJSON(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    return d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
}
static NSString *jsonText(id object) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:object options:0 error:nil] encoding:NSUTF8StringEncoding];
}
// 목록의 경로가 게임 폴더 밖으로 나가지 못하게(HanaProtocol.inside 와 같은 검사)
static NSString *inside(NSString *base, NSString *relative) {
    NSMutableCharacterSet *bad = [NSMutableCharacterSet characterSetWithCharactersInString:@"\\:"];
    [bad addCharactersInRange:NSMakeRange(0, 1)];
    if (![relative isKindOfClass:NSString.class] || [relative rangeOfCharacterFromSet:bad].location != NSNotFound) HANA_FAIL(@"모드팩 목록에 잘못된 경로가 있어요.");
    NSString *rel = [relative hasPrefix:@"/"] ? [relative substringFromIndex:1] : relative;
    if (rel.length == 0 || [rel hasPrefix:@"/"] || [rel hasSuffix:@"/"]) HANA_FAIL(@"모드팩 목록에 잘못된 경로가 있어요.");
    for (NSString *part in [rel componentsSeparatedByString:@"/"])
        if (part.length == 0 || [part isEqualToString:@"."] || [part isEqualToString:@".."]) HANA_FAIL(@"모드팩 경로가 게임 폴더를 벗어났어요.");
    NSString *full = [base stringByAppendingPathComponent:rel].stringByStandardizingPath;
    if (![full hasPrefix:[base.stringByStandardizingPath stringByAppendingString:@"/"]]) HANA_FAIL(@"모드팩 경로가 게임 폴더를 벗어났어요.");
    return full;
}

#pragma mark 통신

static NSMutableURLRequest *request(NSString *url, NSString *ticket) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:45];
    [r setValue:userAgent() forHTTPHeaderField:@"User-Agent"];
    if (ticket) [r setValue:ticket forHTTPHeaderField:@"X-Hana-Ticket"];
    return r;
}
static void checkStatus(NSInteger code) {
    if (code == 401 || code == 403) HANA_REJECTED();
    if (code == 429) HANA_FAIL(@"짧은 시간에 접속을 여러 번 해서 로그인 서버가 잠깐 막았어요. 1~2분 뒤 다시 시도해 주세요.");
    if (code < 200 || code >= 300) HANA_FAIL(([NSString stringWithFormat:@"서버 요청이 실패했어요(HTTP %ld). 잠시 후 다시 시도해 주세요.", (long)code]));
}
static NSData *fetch(NSMutableURLRequest *r, NSUInteger max, NSHTTPURLResponse **outResponse) {
    __block NSData *data; __block NSURLResponse *response; __block NSError *error;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *re, NSError *e) {
        data = d; response = re; error = e; dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    // 아예 닿지 않은 실패만 HanaUnreachable(→ GitHub 쪽 이유를 대신 알림). 서명·거절 오류는 여기 안 든다(안드로이드 HanaProtocol.unreachable).
    if (error) NSLog(@"[Hana] 연결 실패 %@: %@ %ld", r.URL.host, error.domain, (long)error.code);
    NSInteger code = [error.domain isEqualToString:NSURLErrorDomain] ? error.code : 0;
    if (code == NSURLErrorCannotConnectToHost || code == NSURLErrorTimedOut || code == NSURLErrorCannotFindHost
        || code == NSURLErrorDNSLookupFailed || code == NSURLErrorNotConnectedToInternet || code == NSURLErrorNetworkConnectionLost)
        @throw [NSException exceptionWithName:@"HanaUnreachable" reason:@"하나월드 서버에 연결하지 못했어요. 인터넷 연결을 확인하고 다시 시도해 주세요." userInfo:nil];
    if (error || ![response isKindOfClass:NSHTTPURLResponse.class]) HANA_FAIL(@"하나월드 서버에 연결하지 못했어요. 인터넷 연결을 확인하고 다시 시도해 주세요.");
    checkStatus(((NSHTTPURLResponse *)response).statusCode);
    if (data.length > max) HANA_FAIL(@"서버 응답 크기가 너무 커요.");
    if (outResponse) *outResponse = (NSHTTPURLResponse *)response;
    return data ?: [NSData data];
}
static NSDictionary *fetchJSONWith(NSMutableURLRequest *r) {
    id o = [NSJSONSerialization JSONObjectWithData:fetch(r, 128 * 1024, nil) options:0 error:nil];
    if (![o isKindOfClass:NSDictionary.class]) HANA_FAIL(@"서버 응답 형식이 달라요. 앱을 최신 버전으로 올려 주세요.");
    return o;
}
static NSDictionary *fetchJSON(NSString *url) { return fetchJSONWith(request(url, nil)); }
// ms 안에 TCP 로 붙는지만 본다(안드로이드 HanaInstaller.answers).
static BOOL answers(const char *host, const char *port, int ms) {
    struct addrinfo hints = { .ai_socktype = SOCK_STREAM }, *list = NULL;
    if (getaddrinfo(host, port, &hints, &list) != 0) return NO;
    BOOL ok = NO;
    for (struct addrinfo *a = list; a && !ok; a = a->ai_next) {
        int s = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (s < 0) continue;
        fcntl(s, F_SETFL, O_NONBLOCK);
        if (connect(s, a->ai_addr, a->ai_addrlen) == 0) ok = YES;
        else if (errno == EINPROGRESS) {
            struct pollfd p = { .fd = s, .events = POLLOUT };
            int failed = 0; socklen_t size = sizeof(failed);
            ok = poll(&p, 1, ms) == 1 && getsockopt(s, SOL_SOCKET, SO_ERROR, &failed, &size) == 0 && failed == 0;
        }
        close(s);
    }
    freeaddrinfo(list);
    return ok;
}

// 큰 파일(140 MB)이 끊겨도 받던 곳부터 이어받고(Range), 받는 동안 MB 가 오르게.
@interface HanaDownload : NSObject <NSURLSessionDataDelegate>
@property(nonatomic) NSFileHandle *out;
@property(nonatomic) long long done, limit;
@property(nonatomic) NSInteger status;
@property(nonatomic) NSError *error;
@property(nonatomic) BOOL tooBig, full, stopped;
@property(nonatomic) dispatch_semaphore_t finished;
@property(nonatomic, copy) BOOL (^tick)(long long bytes);   // NO = 다른 파일이 실패했으니 그만
@end
@implementation HanaDownload
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    self.status = [(NSHTTPURLResponse *)response statusCode];
    if (self.status == 200) { [self.out truncateFileAtOffset:0]; self.done = 0; }   // 서버가 처음부터 보냄
    else if (self.status == 206) [self.out seekToEndOfFile];
    handler(self.status == 200 || self.status == 206 ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    self.done += data.length;
    if (self.done > self.limit) { self.tooBig = YES; [task cancel]; return; }
    // writeData: 는 저장 공간이 차면 예외를 던져 앱이 꺼진다
    if (![self.out writeData:data error:nil]) { self.full = YES; [task cancel]; return; }
    if (!self.tick(self.done)) { self.stopped = YES; [task cancel]; }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.error = error;
    dispatch_semaphore_signal(self.finished);
}
@end

static void download(NSString *url, NSString *ticket, NSString *dest, long long limit, BOOL (^tick)(long long)) {
    for (int attempt = 1; ; attempt++) {
        long long have = MAX(fileSize(dest), 0);
        if (have >= limit) { [NSFileManager.defaultManager removeItemAtPath:dest error:nil]; have = 0; }   // 검사에서 떨어진 파일은 처음부터
        if (fileSize(dest) < 0) [NSFileManager.defaultManager createFileAtPath:dest contents:nil attributes:nil];
        NSMutableURLRequest *r = request(url, ticket);
        r.timeoutInterval = 60;
        if (have > 0) [r setValue:[NSString stringWithFormat:@"bytes=%lld-", have] forHTTPHeaderField:@"Range"];
        HanaDownload *d = [HanaDownload new];
        d.out = [NSFileHandle fileHandleForWritingAtPath:dest];
        if (!d.out) HANA_FAIL(@"받을 파일을 만들지 못했어요. 휴대폰 저장 공간을 확인해 주세요.");
        d.done = have; d.limit = limit; d.tick = tick; d.finished = dispatch_semaphore_create(0);
        if (!tick(have)) { [d.out closeFile]; HANA_FAIL(@"받기를 멈췄어요."); }
        NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.defaultSessionConfiguration delegate:d delegateQueue:nil];
        [[session dataTaskWithRequest:r] resume];
        dispatch_semaphore_wait(d.finished, DISPATCH_TIME_FOREVER);
        [session finishTasksAndInvalidate];
        [d.out closeFile];
        if (d.stopped) HANA_FAIL(@"받기를 멈췄어요.");
        if (d.full) noSpace(limit - fileSize(dest));
        if (d.status == 401 || d.status == 403) HANA_REJECTED();
        if (d.status == 404) HANA_FAIL(@"서버에 모드팩 파일이 없어요. 잠시 후 다시 시도해 주세요.");
        if (d.status == 416) [NSFileManager.defaultManager removeItemAtPath:dest error:nil];
        if (d.tooBig) { [NSFileManager.defaultManager removeItemAtPath:dest error:nil]; HANA_FAIL(@"받은 파일 크기가 목록과 달라요."); }
        if (!d.error && (d.status == 200 || d.status == 206)) return;
        NSLog(@"[Hana] 받기 끊김 %d번째: HTTP %ld, %@ %ld", attempt, (long)d.status, d.error.domain, (long)d.error.code);
        if (attempt >= 5) HANA_FAIL(@"모드팩을 받다가 연결이 여러 번 끊겼어요. 와이파이를 확인하고 다시 눌러 주세요. 받은 부분부터 이어서 받아요.");
        [NSThread sleepForTimeInterval:attempt * 2];
    }
}

#pragma mark 서명

static BOOL verify(NSData *message, NSString *signatureBase64) {
    if (![signatureBase64 isKindOfClass:NSString.class]) return NO;
    NSData *spki = [[NSData alloc] initWithBase64EncodedString:kPublicKey options:0];
    NSData *point = [spki subdataWithRange:NSMakeRange(spki.length - 65, 65)];   // SPKI 머리 26바이트 뒤의 P-256 점
    NSData *signature = [[NSData alloc] initWithBase64EncodedString:signatureBase64 options:0];
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)point, (__bridge CFDictionaryRef)@{
        (id)kSecAttrKeyType: (id)kSecAttrKeyTypeECSECPrimeRandom, (id)kSecAttrKeyClass: (id)kSecAttrKeyClassPublic}, NULL);
    BOOL ok = key && signature && SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
        (__bridge CFDataRef)message, (__bridge CFDataRef)signature, NULL);
    if (key) CFRelease(key);
    return ok;
}
static long long envelopeTime(NSData *body, NSString *issued, NSString *signature);
static long long verifyEnvelope(NSData *body, NSString *issued, NSString *signature) {
    if (![issued isKindOfClass:NSString.class] || !signature) HANA_FAIL(@"모드팩 목록에 서명이 없어요.");
    long long when = issued.longLongValue;
    if (llabs((long long)NSDate.date.timeIntervalSince1970 - when) > 600) HANA_FAIL(@"서버 서명 시각을 확인할 수 없어요. 설정 → 일반 → 날짜 및 시간에서 '자동으로 설정'을 켜 주세요.");
    return envelopeTime(body, issued, signature);
}
// 봉투 서명만 확인(시각 신선도는 안 봄 — GitHub 목록은 몇 시간 전 것이 정상이라 serial·issued 되돌림 검사로 막는다).
static long long envelopeTime(NSData *body, NSString *issued, NSString *signature) {
    if (![issued isKindOfClass:NSString.class] || !signature) HANA_FAIL(@"모드팩 목록에 서명이 없어요.");
    long long when = issued.longLongValue;
    NSString *envelope = [NSString stringWithFormat:@"hana-patch-v2\n%lld\n%@", when, sha256Hex(body)];
    if (!verify([envelope dataUsingEncoding:NSASCIIStringEncoding], signature)) HANA_FAIL(@"모드팩 목록의 서명이 맞지 않아요.");
    return when;
}
// GitHub manifest.json.sig → @{sig, issued, sig2}(없는 칸은 빠짐). base64 서명 한 줄(HanaPack SyncBuilder) 또는 "hana-sig-v1" 첫 줄 + 키=값 줄.
// 안드로이드 HanaProtocol.parseSig · PC PrePatch 와 같은 규칙.
static NSDictionary<NSString *, NSString *> *parseSig(NSData *data) {
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length || text.length > 8192) HANA_FAIL(@"모드팩 목록 서명 파일 형식이 달라요.");
    if ([text rangeOfString:@"^[A-Za-z0-9+/]+={0,2}$" options:NSRegularExpressionSearch].location != NSNotFound) return @{@"sig": text};
    NSArray<NSString *> *lines = [[text stringByReplacingOccurrencesOfString:@"\r" withString:@""] componentsSeparatedByString:@"\n"];
    if (![lines.firstObject isEqualToString:@"hana-sig-v1"]) HANA_FAIL(@"모드팩 목록 서명 파일 형식이 달라요.");
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *line in [lines subarrayWithRange:NSMakeRange(1, lines.count - 1)]) {
        if (!line.length) continue;
        NSUInteger eq = [line rangeOfString:@"="].location;
        if (eq == NSNotFound || eq == 0) HANA_FAIL(@"모드팩 목록 서명 파일 형식이 달라요.");
        out[[line substringToIndex:eq]] = [line substringFromIndex:eq + 1];
    }
    return out;
}

#pragma mark 실행표

// config/hana-launch/<uuid>.ticket — 안드로이드 HanaProtocol.ticket 과 같은 모양(hana-launch-v1, HMAC-SHA256).
// 키는 저장소에 없다: CI 가 비밀값 HANA_LAUNCH_KEY 를 번들의 hana-launch-key.txt 로 넣고, 없으면 실행표를 만들지 않는다.
static void writeLaunchTicket(NSString *game, NSString *uuid32) {
    NSString *p = [NSBundle.mainBundle pathForResource:@"hana-launch-key" ofType:@"txt"];
    NSString *keyHex = [[NSString stringWithContentsOfFile:p ?: @"" encoding:NSUTF8StringEncoding error:nil] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!isHex(keyHex, 64)) { NSLog(@"[Hana] 실행표 키가 앱에 없어 실행표를 만들지 않았어요."); return; }
    unsigned char key[32], random[16], mac[CC_SHA256_DIGEST_LENGTH];
    for (int i = 0; i < 32; i++) key[i] = (unsigned char)strtol([[keyHex substringWithRange:NSMakeRange(i * 2, 2)] UTF8String], NULL, 16);
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof random, random) != errSecSuccess) HANA_FAIL(@"실행표를 만들지 못했어요. 다시 시도해 주세요.");
    NSString *u = uuid32.lowercaseString;
    NSString *uuid = [NSString stringWithFormat:@"%@-%@-%@-%@-%@", [u substringWithRange:NSMakeRange(0, 8)], [u substringWithRange:NSMakeRange(8, 4)],
        [u substringWithRange:NSMakeRange(12, 4)], [u substringWithRange:NSMakeRange(16, 4)], [u substringFromIndex:20]];
    long long now = (long long)NSDate.date.timeIntervalSince1970;
    NSString *r = hexOf(random, sizeof random);
    NSData *msg = [[NSString stringWithFormat:@"hana-launch-v1|%@|%lld|%@", uuid, now, r] dataUsingEncoding:NSUTF8StringEncoding];
    CCHmac(kCCHmacAlgSHA256, key, sizeof key, msg.bytes, msg.length, mac);
    writeText([game stringByAppendingFormat:@"/config/hana-launch/%@.ticket", uuid],
        [NSString stringWithFormat:@"hana-launch-v1\nuuid=%@\nt=%lld\nr=%@\ns=%@\n", uuid, now, r, hexOf(mac, sizeof mac)]);
}

#pragma mark 폰 설정

NSString *HanaGameDirectory(void) {
    return [NSString stringWithFormat:@"%s/instances/%@/%@", getenv("AME_HOME"), getPrefObject(@"general.game_directory"),
        [PLProfiles resolveKeyForCurrentProfile:@"gameDir"]].stringByStandardizingPath;
}

static NSString *const kPacks = @"[\"vanilla\",\"fabric\",\"cobblemon:gyaradosjump\",\"cobblemon:regionbiasforms\",\"hana:assets\",\"cobbreeding:pasturefix\",\"hana:bgm\",\"punchy:punchy\"]";
static const int kDeviceRes = 65;   // 안드로이드 FOLD6 등급 해상도

// 화면 판·월드 판 나누기(안드로이드 HanaInstaller 52~60행): 코어가 지난 실행에 hana-worldscale.txt 를 남겼으면 화면(하나 UI·글씨)은 100% 로 선명하게,
// 월드만 65% 로 그린다. 첫 실행은 화면 전체 65%. dppx 를 실제 화면 판 기준으로 줘야 하나 UI 가 1.5배 커지지 않는다(12-14 사용자 "ui 존나큼"). 실행마다.
static void applyScreen(NSString *game) {
    BOOL split = fileSize([game stringByAppendingPathComponent:@"hana-worldscale.txt"]) >= 0 && kDeviceRes < 100;
    int screen = split ? 100 : kDeviceRes;
    setPrefObject(@"video.resolution", @(screen));
    [NSUserDefaults.standardUserDefaults setFloat:split ? kDeviceRes / 100.f : 1.f forKey:@"hana.worldScale"];   // MinecraftOptionUtils.updateMCGuiScale 이 읽음
    NSString *dpPx = [NSString stringWithFormat:@"%.4f", UIScreen.mainScreen.scale * screen / 100.0];
    NSString *args = getPrefObject(@"java.java_args") ?: @"";
    args = [args stringByReplacingOccurrencesOfString:@"-Dhanaworld\\.(mobile|dpPx)\\S*" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, args.length)];
    NSMutableArray *parts = [[[args componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] mutableCopy];
    [parts addObject:[NSString stringWithFormat:@"-Dhanaworld.mobile=true -Dhanaworld.mobile.device=FOLD6 -Dhanaworld.mobile.dppx=%@ -Dhanaworld.dpPx=%@", dpPx, dpPx]];
    // 창이 열리면 앱 단추가 왼쪽 옆 여백(노치 · 다이내믹 아일랜드) 안쪽 8 에 48 폭으로 선다(hanaArrangeMenuColumn) — 게임이 그만큼 창을 비키게 오른쪽 끝 + 틈 3 을 알려 준다
    CGFloat inset = UIEdgeInsetsFromString(getPrefObject(@"control.control_safe_area") ?: @"").left;
    [parts addObject:[NSString stringWithFormat:@"-Dhanaworld.mobile.rail=%.0f", ceil((inset + 8 + 48 + 3) * dpPx.doubleValue)]];
    if (split) [parts addObject:[NSString stringWithFormat:@"-Dhanaworld.mobile.worldScale=%.2f", kDeviceRes / 100.0]];
    setPrefObject(@"java.java_args", [parts componentsJoinedByString:@" "]);
}

// stendhal 채팅 기호 줄 끄기(안드로이드 HanaHudDefaults.stendhalSymbolsOff): 폰엔 yosbr 이 없어 기호 줄이 입력칸·보내기 단추를 덮는다. 한 번만.
static void stendhalSymbolsOff(NSString *game) {
    NSString *path = [game stringByAppendingPathComponent:@"config/stendhal/stendhal.properties"];
    NSString *saved = readText(path) ?: @"";
    if ([saved stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length == 0) {
        writeText(path, @"### Stendhal Configuration File ###\nchatutils.symbols.toggle=false\nchatutils.symbols.position=left\nchatutils.symbols.amount=20\n");
        return;
    }
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"^chatutils\\.symbols\\.toggle[ \\t]*=.*$" options:NSRegularExpressionAnchorsMatchLines error:nil];
    NSString *out = [re stringByReplacingMatchesInString:saved options:0 range:NSMakeRange(0, saved.length) withTemplate:@"chatutils.symbols.toggle=false"];
    if (![out containsString:@"chatutils.symbols.toggle=false"])
        out = [out stringByAppendingFormat:@"%@chatutils.symbols.toggle=false\n", [out hasSuffix:@"\n"] ? @"" : @"\n"];
    writeText(path, out);
}

// 지난 게임이 자원 읽기 오류(메모리 부족 등)로 리소스팩을 전부 뺐으면 다시 켠다(안드로이드 HanaHudDefaults.packsWiped). BGM 팩이 영영 꺼지던 문제.
static void restoreWipedPacks(NSString *game) {
    NSData *log = [NSData dataWithContentsOfFile:[game stringByAppendingPathComponent:@"logs/latest.log"] options:NSDataReadingMappedIfSafe error:nil];   // 수십 MB 일 수 있어 메모리에 다 올리지 않는다
    NSData *mark = [@"Caught error loading resourcepacks, removing all selected resourcepacks" dataUsingEncoding:NSUTF8StringEncoding];
    if (!log || [log rangeOfData:mark options:0 range:NSMakeRange(0, log.length)].location == NSNotFound) return;
    NSString *path = [game stringByAppendingPathComponent:@"options.txt"];
    NSString *text = readText(path);
    if (!text) return;
    NSString *line = [@"resourcePacks:" stringByAppendingString:kPacks];
    NSString *out = [text stringByReplacingOccurrencesOfString:@"(?m)^resourcePacks:.*$" withString:[NSRegularExpression escapedTemplateForString:line]
        options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    writeText(path, out);
}

// options.txt: 안드로이드 '높음' 등급 값(tools/tune_files.py 와 같은 규칙). 처음 한 번만 — 그 뒤 유저가 바꾼 값은 그대로 둔다.
static void applyOptions(NSString *game) {
    NSString *path = [game stringByAppendingPathComponent:@"options.txt"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *o = [NSMutableDictionary dictionary];
    for (NSString *line in [readText(path) ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *k = [line substringToIndex:colon.location];
        if (!o[k]) [keys addObject:k];
        o[k] = [line substringFromIndex:colon.location + 1];
    }
    NSMutableArray *forced = @[@"renderDistance", @"5", @"simulationDistance", @"5", @"maxFps", @"60", @"graphicsMode", @"0",
        @"entityShadows", @"false", @"renderClouds", @"\"false\"", @"particles", @"2", @"ao", @"false", @"mipmapLevels", @"0",
        @"lang", @"ko_kr", @"entityDistanceScaling", @"0.5", @"biomeBlendRadius", @"0", @"guiScale", @"0",
        @"key_key.cobblemon.upshiftparty", @"key.keyboard.up", @"key_key.cobblemon.downshiftparty", @"key.keyboard.down",
        @"key_key.cobblemon.throwpartypokemon", @"key.keyboard.r", @"key_key.chat", @"key.keyboard.enter",
        @"resourcePacks", kPacks,
        @"incompatibleResourcePacks", @"[]", @"overrideWidth", @"0", @"overrideHeight", @"0", @"lastServer", kServer,
        @"onboardAccessibility", @"false", @"skipMultiplayerWarning", @"true", @"tutorialStep", @"none", @"narrator", @"0"].mutableCopy;
    NSArray *touch = @[@"move1", @"move2", @"move3", @"move4", @"attack", @"block", @"dodge", @"lock"];
    for (NSUInteger i = 0; i < touch.count; i++)
        [forced addObjectsFromArray:@[[@"key_key.hanarealtime.touch_" stringByAppendingString:touch[i]], [NSString stringWithFormat:@"key.keyboard.f%lu", (unsigned long)(13 + i)]]];
    for (NSUInteger i = 0; i < forced.count; i += 2) {
        if (!o[forced[i]]) [keys addObject:forced[i]];
        o[forced[i]] = forced[i + 1];
    }
    // version 줄이 없으면 게임이 아주 옛 파일로 보고 전부 버린다 → 영어 첫 화면 + 창 크기 854x480 이라 터치 자리가 3배 밀림(12-31 실기기 확인)
    if (!o[@"version"]) { [keys insertObject:@"version" atIndex:0]; o[@"version"] = @"3955"; }
    NSMutableString *out = [NSMutableString string];
    for (NSString *k in keys) [out appendFormat:@"%@:%@\n", k, o[k]];
    writeText(path, out);

    // 하나 성능 설정: 포켓몬 원거리 간략화·입자 줄이기(안드로이드 낮춤 값)
    NSString *perfPath = [game stringByAppendingPathComponent:@"config/hana-perf.properties"];
    NSDictionary *low = @{@"pokemon.lod.near": @"8", @"pokemon.lod.far": @"24", @"pokemon.lod.far-every": @"20", @"cosmetic.fx-distance": @"12",
        @"plate.simple-distance": @"16", @"particle.cobblemon-per-tick": @"100", @"particle.distance": @"24", @"scene.fx": @"false"};
    NSMutableArray *lines = [NSMutableArray array]; NSMutableSet *seen = [NSMutableSet set];
    for (NSString *line in [readText(perfPath) ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (line.length == 0) continue;
        NSRange eq = [line rangeOfString:@"="];
        NSString *k = eq.location != NSNotFound && ![line hasPrefix:@"#"] ? [[line substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : @"";
        if (low[k]) { [seen addObject:k]; [lines addObject:[NSString stringWithFormat:@"%@=%@", k, low[k]]]; }
        else [lines addObject:line];
    }
    for (NSString *k in low) if (![seen containsObject:k]) [lines addObject:[NSString stringWithFormat:@"%@=%@", k, low[k]]];
    writeText(perfPath, [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"]);

    // 미니맵을 오른쪽 위로(왼쪽 위 파티 목록과 겹치지 않게, 안드로이드 minimapOnRight 와 같은 줄)
    NSString *hudPath = [game stringByAppendingPathComponent:@"config/xaerohud.txt"];
    NSString *minimap = @"module;id=xaerominimap:minimap;x=8;y=8;centered=false;fromRight=true;fromBottom=false;flippedVer=false;flippedHor=false;";
    NSMutableArray *hud = [[readText(hudPath) ?: @"" componentsSeparatedByString:@"\n"] mutableCopy];
    NSUInteger at = [hud indexOfObjectPassingTest:^BOOL(NSString *l, NSUInteger i, BOOL *stop) { return [l hasPrefix:@"module;id=xaerominimap:minimap;"]; }];
    if (at == NSNotFound) [hud insertObject:minimap atIndex:0]; else hud[at] = minimap;
    writeText(hudPath, [hud componentsJoinedByString:@"\n"]);

    // 자바 옵션: 하나 모드가 휴대폰 화면(FOLD6 = 안드로이드 '높음' 등급)으로 알아보게, 화면 60Hz, 메모리는 아래(기기 램에 따라)
    NSString *args = getPrefObject(@"java.java_args") ?: @"";
    // 저장된 -Duser.dir=<절대 경로> 는 뺀다: 7일마다 다시 넣으면 앱 폴더 경로가 바뀌어 Fabric 이 옛 경로에 못 써서 바로 꺼진다(JavaLauncher 가 맞는 값을 늘 넣음)
    NSString *noUserDir = [args stringByReplacingOccurrencesOfString:@"-Duser\\.dir=\\S*" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, args.length)];
    if (![noUserDir isEqualToString:args]) {
        args = [[[noUserDir componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
            filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
        setPrefObject(@"java.java_args", args);
    }
    // -Dhanaworld.mobile… 는 applyScreen 이 실행마다 맞춘다
    NSString *env = getPrefObject(@"java.env_variables") ?: @"";
    if (![env containsString:@"HANA_REFRESH_HZ="])
        setPrefObject(@"java.env_variables", [[env stringByAppendingString:@" HANA_REFRESH_HZ=60"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]);
    setPrefObject(@"java.auto_ram", @NO);
    // 램 8GB 폰(16 Pro 등)은 3 GB, 6GB 폰은 안드로이드 Note20 등급처럼 2 GB(3 GB 는 iOS 메모리 한도에 닿을 수 있음, 실기기 미확인)
    setPrefObject(@"java.allocated_memory", NSProcessInfo.processInfo.physicalMemory > (7ULL << 30) ? @3072 : @2048);
}

// 12-27 서버 주소가 우리 도메인으로 바뀌었다. 게임은 서버마다의 기록을 주소로 구분하므로, 옛 주소로 남은 서버 목록 칸과
// Xaero 지도·웨이포인트 폴더를 새 주소로 옮긴다(PC HostMove · 안드로이드 HanaHostMove 와 같은 규칙). 실패해도 게임은 켠다.
static NSData *ipTag(NSString *address) {   // NBT 글 칸 "ip": 앞에 붙은 길이까지 맞춰 찾으므로 다른 서버 칸은 바이트 그대로다
    NSData *value = [address dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t head[] = {8, 0, 2, 'i', 'p', (uint8_t)(value.length >> 8), (uint8_t)value.length};
    NSMutableData *d = [NSMutableData dataWithBytes:head length:sizeof(head)];
    [d appendData:value];
    return d;
}
static void moveOldHost(NSString *game) {
    NSArray<NSString *> *olds = @[@"www.hanaworld.kro.kr", @"hanaworld.kro.kr"];   // www 쪽이 실제로 쓰이던 이름이라 먼저 본다
    NSString *list = [game stringByAppendingPathComponent:@"servers.dat"];
    NSMutableData *d = [NSMutableData dataWithContentsOfFile:list];
    BOOL changed = NO;
    for (NSString *old in olds) for (NSString *form in @[old, [old stringByAppendingString:@":25565"]]) {
        NSData *from = ipTag(form), *to = ipTag(kServer);
        NSRange r;
        while (d && (r = [d rangeOfData:from options:0 range:NSMakeRange(0, d.length)]).location != NSNotFound) {
            [d replaceBytesInRange:r withBytes:to.bytes length:to.length];
            changed = YES;
        }
    }
    if (changed) [d writeToFile:list atomically:YES];
    // "직접 연결" 칸에 미리 적혀 있는 마지막 주소
    NSString *options = [game stringByAppendingPathComponent:@"options.txt"], *text = readText(options);
    NSString *moved = [text stringByReplacingOccurrencesOfString:@"(?m)^lastServer:(www\\.)?hanaworld\\.kro\\.kr(:25565)?$"
        withString:[@"lastServer:" stringByAppendingString:kServer] options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    if (moved && ![moved isEqualToString:text]) [moved writeToFile:options atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *host = [kServer componentsSeparatedByString:@":"].firstObject;
    for (NSString *kind in @[@"minimap", @"world-map"]) {
        NSString *root = [[game stringByAppendingPathComponent:@"xaero"] stringByAppendingPathComponent:kind];
        NSString *target = [root stringByAppendingPathComponent:[@"Multiplayer_" stringByAppendingString:host]];
        // ponytail: 새 이름 폴더가 이미 있으면 합치지 않고 둔다(moveItemAtPath 가 실패). 새 주소로 처음 켜기 전에 옮기므로 보통은 없다.
        for (NSString *old in olds)
            [fm moveItemAtPath:[root stringByAppendingPathComponent:[@"Multiplayer_" stringByAppendingString:old]] toPath:target error:nil];
    }
}

// servers.dat 에 '하나월드' 한 줄(없을 때만). NBT: 이름 없는 묶음 > servers 목록 > {name, ip, acceptTextures}
static void seedServers(NSString *game) {
    NSString *path = [game stringByAppendingPathComponent:@"servers.dat"];
    if (fileSize(path) >= 0) return;
    NSMutableData *d = [NSMutableData data];
    void (^u8)(uint8_t) = ^(uint8_t b) { [d appendBytes:&b length:1]; };
    void (^utf)(NSString *) = ^(NSString *s) { NSData *b = [s dataUsingEncoding:NSUTF8StringEncoding]; uint16_t n = CFSwapInt16HostToBig((uint16_t)b.length); [d appendBytes:&n length:2]; [d appendData:b]; };
    u8(10); utf(@"");
    u8(9); utf(@"servers"); u8(10); uint32_t one = CFSwapInt32HostToBig(1); [d appendBytes:&one length:4];
    u8(8); utf(@"name"); utf(kProfileName);
    u8(8); utf(@"ip"); utf(kServer);
    u8(1); utf(@"acceptTextures"); u8(1);
    u8(0); u8(0);
    if (![d writeToFile:path atomically:YES]) HANA_FAIL(@"서버 목록을 쓰지 못했어요.");
}

#pragma mark 공개 함수

// iOS 에서만 필요한 고침(서버 모드팩 밖이라 매번 다시 맞춘다):
// hana-ios-fix = Showdown toRealPath·OnePc ProcessHandle·Narrator 예외 클래스, ModernFix 내레이터 믹스인은 text2speech 를 찾다 죽어서 끈다.
static void installIosFixes(NSString *game) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *bundledDir = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"hana/mods"];
    NSString *modsDir = [game stringByAppendingPathComponent:@"mods"];
    for (NSString *jar in [fm contentsOfDirectoryAtPath:bundledDir error:nil]) {
        if (![jar hasSuffix:@".jar"]) continue;
        NSString *from = [bundledDir stringByAppendingPathComponent:jar], *to = [modsDir stringByAppendingPathComponent:jar];
        if ([[NSData dataWithContentsOfFile:to] isEqualToData:[NSData dataWithContentsOfFile:from]]) continue;
        [fm removeItemAtPath:to error:nil];
        if (![fm copyItemAtPath:from toPath:to error:nil]) HANA_FAIL(@"아이폰용 고침 모드를 넣지 못했어요. 휴대폰 저장 공간을 확인해 주세요.");
    }
    NSString *mfPath = [game stringByAppendingPathComponent:@"config/modernfix-mixins.properties"];
    NSString *mfLine = @"mixin.feature.suppress_narrator_stacktrace=false";
    NSMutableArray *mf = [[readText(mfPath) ?: @"" componentsSeparatedByString:@"\n"] mutableCopy];
    NSUInteger at = [mf indexOfObjectPassingTest:^BOOL(NSString *l, NSUInteger i, BOOL *stop) { return [l hasPrefix:@"mixin.feature.suppress_narrator_stacktrace="]; }];
    if (at == NSNotFound) [mf addObject:mfLine]; else if (![mf[at] isEqualToString:mfLine]) mf[at] = mfLine; else return;
    ensureDir(mfPath.stringByDeletingLastPathComponent);
    writeText(mfPath, [mf componentsJoinedByString:@"\n"]);
}

// 터치 버튼 배치 = 안드로이드 하나 앱과 같은 파일(hana/controls.json). 앱이 바뀌면 hana.json 을 새 판으로 맞추고,
// 아직 원판 기본(default.json)을 쓰는 사람만 하나 배치로 바꾼다.
// ponytail: 유저가 편집기에서 hana.json 을 그대로 덮어 저장하면 앱 판이 바뀔 때 되돌아간다. 다른 이름으로 저장하면 남는다.
static void installControls(void) {
    NSString *from = [NSBundle.mainBundle pathForResource:@"controls" ofType:@"json" inDirectory:@"hana"];
    if (!from) return;
    NSString *dir = [NSString stringWithFormat:@"%s/controlmap", getenv("AME_HOME")];
    NSString *to = [dir stringByAppendingPathComponent:@"hana.json"];
    // 마지막으로 넣은 앱 판의 해시를 옆 파일에 둔다(Amethyst 설정은 모르는 키를 못 담는다)
    NSString *stampPath = [dir stringByAppendingPathComponent:@".hana-controls.sha256"];
    NSString *stamp = sha256Hex([NSData dataWithContentsOfFile:from]);
    if (![readText(stampPath) isEqualToString:stamp] || fileSize(to) < 0) {
        // 앱 시작 때 불려서 예외를 던지는 ensureDir·writeText 는 안 쓴다(못 넣으면 원판 배치로 그냥 켜짐)
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        // 유저가 편집해 둔 배치면 옆에 남긴다(조작 편집 화면에서 다시 고를 수 있다)
        NSData *mine = [NSData dataWithContentsOfFile:to];
        if (mine && ![sha256Hex(mine) isEqualToString:readText(stampPath) ?: @""]) [mine writeToFile:[dir stringByAppendingPathComponent:@"hana-before-update.json"] atomically:YES];
        [fm removeItemAtPath:to error:nil];
        if ([fm copyItemAtPath:from toPath:to error:nil])
            [stamp writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    if (fileSize(to) < 0) return;
    if ([getPrefObject(@"control.default_ctrl") isEqualToString:@"default.json"]) setPrefObject(@"control.default_ctrl", @"hana.json");
}

void HanaSeedProfile(void) {
    installControls();
    NSString *versionDir = [NSString stringWithFormat:@"%s/versions/%@", getenv("GAME_DIR"), HanaVersionId];
    NSString *versionJson = [versionDir stringByAppendingPathComponent:[HanaVersionId stringByAppendingString:@".json"]];
    // Fabric 버전 파일은 앱에 넣어 둔 것(로더 판 고정, 하나월드 바로 접속 인자 포함). 로더를 올리면 이 파일도 같이 바꾼다.
    NSString *bundled = [NSBundle.mainBundle pathForResource:@"fabric-profile" ofType:@"json" inDirectory:@"hana"];
    NSString *installed = readText(versionJson);
    if (!installed) {
        [NSFileManager.defaultManager createDirectoryAtPath:versionDir withIntermediateDirectories:YES attributes:nil error:nil];
        if (bundled) [NSFileManager.defaultManager copyItemAtPath:bundled toPath:versionJson error:nil];
    } else if ([installed containsString:@"www.hanaworld.kro.kr:25565"]) {
        // 12-27 이미 깔린 폰은 이 파일의 바로 접속 주소가 옛 주소로 남아 있다. 주소만 바꾼다.
        [[installed stringByReplacingOccurrencesOfString:@"www.hanaworld.kro.kr:25565" withString:kServer]
            writeToFile:versionJson atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    PLProfiles *profiles = [[PLProfiles alloc] initWithCurrentInstance];
    for (NSDictionary *p in profiles.profiles.allValues)
        if ([p[@"lastVersionId"] isEqualToString:HanaVersionId]) return;
    profiles.profiles[kProfileName] = @{@"name": kProfileName, @"lastVersionId": HanaVersionId}.mutableCopy;
    profiles.profileDict[@"selectedProfile"] = (id)kProfileName;
    [profiles save];
}

// 넷씩 동시에 받는다(12-22). 작은 파일 100여 개를 하나씩 받으면 연결을 새로 맺는 시간이 대부분이었다. 안드로이드 HanaFetch 와 같은 규칙:
// 하나가 실패하면 나머지를 멈추고, 다 멈춘 뒤에 첫 실패를 던진다. 예외는 블록 밖으로 못 나가서 담아 둔다.
static void fetchAll(NSArray<NSDictionary *> *files, NSString *stage, NSString *filesBase, NSString *ticket, void (^progress)(NSString *text, float fraction)) {
    long long all = 0;
    for (NSDictionary *entry in files) all += [entry[@"size"] longLongValue];
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 4;
    NSLock *lock = [NSLock new];
    __block NSException *failure = nil;
    __block long long got = 0, shownMB = -1;
    __block NSUInteger ready = 0;
    for (NSDictionary *entry in files) {
        [queue addOperationWithBlock:^{
            __block long long mine = 0;
            BOOL (^tick)(long long) = ^BOOL(long long bytes) {
                [lock lock];
                got += bytes - mine; mine = bytes;
                BOOL go = failure == nil, show = go && (got >> 20) != shownMB;
                if (show) shownMB = got >> 20;
                NSString *text = show ? [NSString stringWithFormat:@"모드팩 준비 %lu/%lu · %lld/%lld MB", (unsigned long)ready, (unsigned long)files.count, shownMB, all >> 20] : nil;
                float fraction = 0.05f + (all ? 0.75f * got / all : 0);
                [lock unlock];
                if (text) progress(text, fraction);
                return go;
            };
            @try {
                NSString *temp = [stage stringByAppendingPathComponent:entry[@"sha1"]];
                if (!tick(0)) return;
                if (!matches(temp, entry)) download([filesBase stringByAppendingString:entry[@"sha1"]], ticket, temp, [entry[@"size"] longLongValue], tick);
                if (!matches(temp, entry)) {
                    [NSFileManager.defaultManager removeItemAtPath:temp error:nil];
                    HANA_FAIL(([NSString stringWithFormat:@"받은 파일 검사에 실패했어요: %@", [entry[@"file"] lastPathComponent]]));
                }
                [lock lock]; ready++; [lock unlock];
                tick(fileSize(temp));
            } @catch (NSException *e) {
                [lock lock]; if (!failure) failure = e; [lock unlock];
            }
        }];
    }
    [queue waitUntilAllOperationsAreFinished];
    if (failure) @throw failure;
}

// 서명 확인을 마친 목록(body)대로 모드팩을 맞춘다. 다 받고 sha1 검사가 끝난 뒤에만 지금 파일을 바꾼다.
// fresh = 8163 이 막 서명한 목록(시각 검사 끝남). GitHub 목록은 NO — serial 이 꼭 있어야 하고 issued 가 없으면 -1.
static void syncPack(NSString *game, NSData *body, long long issued, BOOL fresh, NSString *filesBase, NSString *ticket,
                     void (^progress)(NSString *text, float fraction)) {
    NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if (![manifest isKindOfClass:NSDictionary.class] || ![manifest[@"loader"] isEqual:@"fabric"] || ![manifest[@"mcVersion"] isEqual:@"1.21.1"])
        HANA_FAIL(@"이 앱과 서버의 마인크래프트 버전이 달라요. 앱을 최신 버전으로 올려 주세요.");
    NSString *statePath = [game stringByAppendingPathComponent:@"hana/mobile-state.json"];
    NSDictionary *previous = readJSON(statePath) ?: @{};
    long long serial = [manifest[@"serial"] longLongValue];
    if (!fresh && serial <= 0) HANA_FAIL(@"GitHub 모드팩 목록 번호가 없어요.");
    // GitHub 목록은 시각(issued)이 없을 수 있어 그때는 serial 로만 되돌림을 막는다.
    if ((issued >= 0 && issued < [previous[@"issued"] longLongValue]) || serial < [previous[@"serial"] longLongValue])
        HANA_FAIL(@"이전에 적용한 것보다 오래된 모드팩이라 멈췄어요.");
    NSArray *list = manifest[@"list"];
    if (![list isKindOfClass:NSArray.class] || list.count == 0 || list.count > 10000) HANA_FAIL(@"서버 모드팩 목록 크기가 이상해요.");
    NSArray *priorFiles = previous[@"files"];
    if ([priorFiles isKindOfClass:NSArray.class] && priorFiles.count > 20 && list.count * 10 < priorFiles.count * 7)
        HANA_FAIL(@"서버 목록에서 파일이 한꺼번에 많이 빠졌어요. 지금 파일은 그대로 두었어요.");

    NSString *stage = [game stringByAppendingPathComponent:@"hana/downloads"];
    ensureDir(stage);
    NSArray *skip = skipList();
    NSMutableArray<NSDictionary *> *changed = [NSMutableArray array];
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    long long total = 0;
    for (NSDictionary *entry in list) {
        NSString *file = entry[@"file"];
        if (![entry isKindOfClass:NSDictionary.class] || ![file isKindOfClass:NSString.class]) HANA_FAIL(@"모드팩 파일 정보가 이상해요.");
        NSString *lower = file.lowercaseString; BOOL skipped = NO;
        for (NSString *prefix in skip) if ([lower hasPrefix:prefix]) { skipped = YES; break; }
        if (skipped) continue;
        if ([paths containsObject:file]) HANA_FAIL(@"모드팩에 같은 경로가 두 번 있어요.");
        [paths addObject:file];
        NSString *dest = inside(game, file);
        long long size = [entry[@"size"] longLongValue];
        if (![entry[@"size"] isKindOfClass:NSString.class] || size < 0 || size > (1LL << 30) || !isHex(entry[@"sha1"], 40)) HANA_FAIL(@"모드팩 파일 정보가 이상해요.");
        if ([entry[@"editable"] boolValue] && fileSize(dest) >= 0) continue;   // 유저가 고칠 수 있는 설정은 있으면 둔다
        if (matches(dest, entry)) continue;
        total += size; [changed addObject:entry];
    }
    // 같은 내용을 여러 경로에 까는 파일이 있어 내용(sha1)마다 한 번만 받는다.
    NSMutableDictionary<NSString *, NSDictionary *> *files = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in changed) files[entry[@"sha1"]] = entry;
    long long need = total;   // 여러 경로에 한 번 더 복사할 몫 포함, 받다 만 것은 뺀다
    for (NSString *sha in files) need -= MIN(MAX(fileSize([stage stringByAppendingPathComponent:sha]), 0), [files[sha][@"size"] longLongValue]);
    NSNumber *room = [[NSURL fileURLWithPath:game] resourceValuesForKeys:@[NSURLVolumeAvailableCapacityForImportantUsageKey] error:nil][NSURLVolumeAvailableCapacityForImportantUsageKey];
    long long spare = 64LL << 20;
    if (need > 0 && room.longLongValue > 0 && need + spare > room.longLongValue) noSpace(need + spare - room.longLongValue);   // 0 = 못 읽음
    fetchAll(files.allValues, stage, filesBase, ticket, progress);
    // 모두 받고 검사한 뒤에만 적용한다(중간에 끊기면 지금 파일 유지).
    progress(@"검사한 모드팩 적용 중", 0.82f);
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSDictionary *entry in changed) {
        NSString *dest = inside(game, entry[@"file"]), *from = [stage stringByAppendingPathComponent:entry[@"sha1"]];
        ensureDir(dest.stringByDeletingLastPathComponent);
        // 마지막 경로는 옮겨서 공간을 두 배로 쓰지 않는다. rename 은 한 번에 바꿔서 옛 파일을 지운 채로 끊기는 일이 없다.
        if (files[entry[@"sha1"]] != entry) {
            NSString *copy = [from stringByAppendingString:@".copy"];
            [fm removeItemAtPath:copy error:nil];
            if (![fm copyItemAtPath:from toPath:copy error:nil]) HANA_FAIL(@"모드팩 파일을 넣지 못했어요. 휴대폰 저장 공간을 확인해 주세요.");
            from = copy;
        }
        if (rename(from.fileSystemRepresentation, dest.fileSystemRepresentation) != 0) HANA_FAIL(@"모드팩 파일을 넣지 못했어요. 휴대폰 저장 공간을 확인해 주세요.");
    }
    // 서버 목록에 없는 모드는 지운다(12-25 사용자 "기존 데이터는 남기지말고 제거", 안드로이드와 같음).
    NSString *modsDir = [game stringByAppendingPathComponent:@"mods"];
    for (NSString *jar in [fm contentsOfDirectoryAtPath:modsDir error:nil]) {
        if (![jar.lowercaseString hasSuffix:@".jar"] || [paths containsObject:[@"/mods/" stringByAppendingString:jar]]) continue;
        NSString *from = [modsDir stringByAppendingPathComponent:jar];
        if (fileSize(from) < 0) continue;
        if (![fm removeItemAtPath:from error:nil]) HANA_FAIL(@"이전 모드를 정리하지 못했어요. 앱을 완전히 닫고 다시 켜 주세요.");
    }
    installIosFixes(game);   // 위 정리 뒤에 넣어야 함께 지워지지 않는다
    writeText([game stringByAppendingPathComponent:@"hana/sync-state.json"], jsonText(@{@"serial": @(serial), @"rev": manifest[@"rev"] ?: @""}));
    writeText([game stringByAppendingPathComponent:@"hana/manifest.json"], [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding]);
    writeText(statePath, jsonText(@{@"issued": @(MAX(issued, [previous[@"issued"] longLongValue])), @"serial": @(serial), @"files": paths.allObjects}));
    // 옛 앱이 옆으로 치워 둔 모드와 받다 만 파일. 못 지워도 게임은 켠다(다음에 다시 지운다).
    [fm removeItemAtPath:[game stringByAppendingPathComponent:@"hana/removed-mods"] error:nil];
    [fm removeItemAtPath:stage error:nil];
}

NSString *HanaPrepare(void (^progress)(NSString *text, float fraction)) {
    @try {
        progress(@"Microsoft 계정 확인 중", 0);
        BaseAuthenticator *account = BaseAuthenticator.current;
        if (![account isKindOfClass:MicrosoftAuthenticator.class])
            HANA_FAIL(@"자바 에디션을 가진 Microsoft 계정으로 로그인해 주세요.");
        // 만료됐으면 원래 로그인 모듈로 새로 받는다. status 가 nil 이면 끝난 것.
        dispatch_semaphore_t refreshed = dispatch_semaphore_create(0);
        __block BOOL refreshOk = NO;
        [account refreshTokenWithCallback:^(id status, BOOL success) {
            if (!success) dispatch_semaphore_signal(refreshed);
            else if (status == nil) { refreshOk = YES; dispatch_semaphore_signal(refreshed); }
        }];
        if (dispatch_semaphore_wait(refreshed, dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC)) || !refreshOk)
            HANA_FAIL(@"Microsoft 로그인을 새로 고치지 못했어요. 계정을 다시 로그인해 주세요.");
        NSString *token = account.authData[@"accessToken"] ?: [MicrosoftAuthenticator tokenDataOfProfile:account.authData[@"xuid"]][@"accessToken"];
        if ([token isEqualToString:@"offline"]) HANA_FAIL(@"인터넷에 연결되어 있지 않아요. 와이파이나 데이터를 켜고 다시 시도해 주세요.");
        NSString *uuid = [account.authData[@"profileId"] stringByReplacingOccurrencesOfString:@"-" withString:@""];
        NSString *name = account.authData[@"username"];
        if (!token.length || !isHex(uuid, 32) || !name.length) HANA_FAIL(@"계정 정보를 읽지 못했어요. 계정을 다시 로그인해 주세요.");

        NSString *game = HanaGameDirectory();
        ensureDir(game);
        // 받은 표(15분·같은 IP)를 다시 써서 Mojang 에 너무 자주 묻지 않는다(안드로이드 11-20 429 사고). 앱 판이 바뀌면 새로 받는다.
        NSString *ticketPath = [NSString stringWithFormat:@"%s/hana-ticket.json", getenv("AME_HOME")];
        NSString *ticketKey = [NSString stringWithFormat:@"%@@%@", uuid, clientVersion()];
        NSDictionary *saved = readJSON(ticketPath);
        NSString *ticket = [saved[@"key"] isEqual:ticketKey] && [saved[@"expires"] doubleValue] > (NSDate.date.timeIntervalSince1970 + 60) * 1000 ? saved[@"ticket"] : nil;
        // 8163 접속 인증(nonce → Mojang join → auth). 관문이 열려 있으면 nil. wait = nonce 를 기다릴 초.
        __block BOOL answered = NO;   // 8163 이 살아 있는지(닿지 않으면 다시 해도 같다)
        NSString *(^authorize)(NSTimeInterval) = ^NSString *(NSTimeInterval wait) {
            NSMutableURLRequest *ask = request([kPatch stringByAppendingString:@"nonce"], nil);
            ask.timeoutInterval = wait;
            NSDictionary *nonce = fetchJSONWith(ask);
            answered = YES;
            if ([nonce[@"gate"] isEqual:@"open"]) return (NSString *)nil;
            NSString *n = nonce[@"nonce"];
            if (!isHex(n, 40)) HANA_FAIL(@"서버 인증 응답 형식이 달라요.");
            NSString *serverId = [sha256Hex([[@"hanaworld-patch-join:" stringByAppendingString:n] dataUsingEncoding:NSUTF8StringEncoding]) substringToIndex:40];
            NSMutableURLRequest *join = request(@"https://sessionserver.mojang.com/session/minecraft/join", nil);
            join.HTTPMethod = @"POST";
            [join setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            join.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"accessToken": token, @"selectedProfile": uuid, @"serverId": serverId} options:0 error:nil];
            fetch(join, 64 * 1024, nil);
            NSString *query = [NSString stringWithFormat:@"auth?name=%@&nonce=%@&client=mobile&ver=%@",
                [name stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet], n, clientVersion()];
            NSDictionary *auth = fetchJSON([kPatch stringByAppendingString:query]);
            NSString *t = auth[@"ticket"];
            if (![t isKindOfClass:NSString.class]) HANA_FAIL(@"서버 인증 응답 형식이 달라요.");
            writeText(ticketPath, jsonText(@{@"key": ticketKey, @"ticket": t,
                @"expires": @(NSDate.date.timeIntervalSince1970 * 1000 + [auth[@"expiresIn"] doubleValue] * 1000)}));
            return t;
        };

        // 8163 이 밖에서 막혀 답이 없으면 켤 때마다 15초를 그냥 기다렸다(12-27 실제 폰). 3초 안에 붙는지를 목록 받기와 함께 미리 본다.
        __block BOOL gateUp = NO;
        dispatch_semaphore_t probed = dispatch_semaphore_create(0);
        dispatch_time_t probeEnd = dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC);
        if (!ticket) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            gateUp = answers("play.hanaworldmc.kr", "8163", 3000);
            dispatch_semaphore_signal(probed);
        });

        // 1) GitHub 릴리스 목록(PC 7.5.0·안드로이드와 같은 자산). 서명·되돌림·빠짐 검사는 8163 과 같고, 하나라도 안 되면 8163 으로.
        progress(@"모드팩 목록 확인 중", 0.02f);
        NSString *mirrorFailure = nil;
        @try {
            NSData *mirror = fetch(request([kMirrorIndex stringByAppendingString:@"manifest.json"], nil), 16 << 20, nil);
            NSDictionary *sig = parseSig(fetch(request([kMirrorIndex stringByAppendingString:@"manifest.json.sig"], nil), 8192, nil));
            if (!verify(mirror, sig[@"sig"])) HANA_FAIL(@"GitHub 모드팩 목록 서명이 맞지 않아요.");
            long long issued = sig[@"issued"] ? envelopeTime(mirror, sig[@"issued"], sig[@"sig2"]) : -1;
            syncPack(game, mirror, issued, NO, kMirrorFiles, nil, progress);
        } @catch (NSException *e) {
            if ([e.name isEqualToString:@"HanaNoSpace"]) @throw;   // 다른 서버로 받아도 같다
            mirrorFailure = e.reason ?: e.name;
            NSLog(@"[Hana] GitHub 모드팩 못 받음 → 8163 으로: %@", mirrorFailure);
        }
        if (!mirrorFailure) {
            // 전환 3-2 전까지 관문 기록이 8163 에서만 남아 접속 인증만 남긴다. 붙는 것만 3초, 붙었으면 답은 15초까지(안드로이드와 같음). 실패해도 게임은 켠다.
            if (!ticket && dispatch_semaphore_wait(probed, probeEnd) == 0 && gateUp) {
                progress(@"하나월드 접속 인증 중", 0.82f);
                // 8163 이 Mojang 확인이 늦으면 503 을 준다(12-23 01:28). 그냥 켜면 관문에서 튕기니 한 번 더 한다
                for (int attempt = 1; attempt <= 2; attempt++) {
                    @try { authorize(15); break; }
                    @catch (NSException *e) { NSLog(@"[Hana] 8163 접속 인증 못 함 %d번째(게임은 켬): %@", attempt, e.reason); }
                    if (!answered) break;
                    if (attempt == 1) [NSThread sleepForTimeInterval:2];
                }
            }
        } else {
            @try {
                // 2) 8163(예전 길). 3) 여기도 닿지 않으면 켜지 않고 GitHub 쪽 이유를 알린다(12-25 문의: 옛 모드로 켜져 접속이 튕김, 안드로이드 HanaFetch.failure).
                progress(@"하나월드 접속 인증 중", 0.02f);
                NSData *body = nil; NSHTTPURLResponse *reply = nil;
                if (ticket) {
                    NSMutableURLRequest *ask = request([kPatch stringByAppendingString:@"content.json"], ticket);
                    ask.timeoutInterval = 15;   // 무응답이면 오래 멈추지 않는다
                    @try { body = fetch(ask, 16 << 20, &reply); }
                    @catch (NSException *e) {
                        if (![e.name isEqualToString:@"HanaRejected"]) @throw;
                        ticket = nil; [NSFileManager.defaultManager removeItemAtPath:ticketPath error:nil];
                    }
                }
                if (!body) {
                    ticket = authorize(15);
                    progress(@"서명된 모드팩 목록 확인 중", 0.04f);
                    body = fetch(request([kPatch stringByAppendingString:@"content.json"], ticket), 16 << 20, &reply);
                }
                if (!verify(body, [reply valueForHTTPHeaderField:@"X-Hana-Signature"])) HANA_FAIL(@"서버 모드팩 서명이 맞지 않아요.");
                long long issued = verifyEnvelope(body, [reply valueForHTTPHeaderField:@"X-Hana-Issued"], [reply valueForHTTPHeaderField:@"X-Hana-Signature2"]);
                syncPack(game, body, issued, YES, [kPatch stringByAppendingString:@"f/"], ticket, progress);
            } @catch (NSException *e) {
                if (![e.name isEqualToString:@"HanaUnreachable"]) @throw;
                HANA_FAIL(([NSString stringWithFormat:@"새 게임 파일을 받지 못해 게임을 켜지 않았어요.\n(%@)", mirrorFailure]));
            }
        }

        progress(@"폰 설정 맞추는 중", 0.9f);
        NSString *setupPath = [game stringByAppendingPathComponent:@"hana/ios-setup.json"];
        NSMutableDictionary *setup = readJSON(setupPath) ?: [NSMutableDictionary dictionary];
        // 1 = 설정이 버려지던 판(12-13~12-31). 영어로 남은 폰은 한 번만 다시 넣는다 — 그 뒤 유저가 고른 언어는 그대로 둔다
        int applied = [setup[@"options"] intValue];
        BOOL english = [readText([game stringByAppendingPathComponent:@"options.txt"]) containsString:@"lang:en_us"];
        if (applied < 1 || (applied < 2 && english)) {
            applyOptions(game);
        }
        setup[@"options"] = @2;
        // 발열: 화면 갱신 60Hz(게임 maxFps 60 과 맞춤). 처음 한 번만. 화면 배율은 applyScreen 이 실행마다.
        if ([setup[@"video"] intValue] < 1) {
            setPrefObject(@"video.max_framerate", @NO);
            setup[@"video"] = @1;
        }
        if ([setup[@"stendhal"] intValue] < 1) {   // 그 뒤 유저가 켜면 둔다
            stendhalSymbolsOff(game);
            setup[@"stendhal"] = @1;
        }
        applyScreen(game);
        restoreWipedPacks(game);
        writeText(setupPath, jsonText(setup));
        moveOldHost(game);
        seedServers(game);
        writeLaunchTicket(game, uuid);   // 서버 hana-launch 가 켜지면 쓰인다(지금 mode=off 라 있어도 무시됨)
        progress(@"게임 실행 준비 완료", 1);
        return nil;
    } @catch (NSException *e) {
        if ([e.name hasPrefix:@"Hana"]) return e.reason;
        return [NSString stringWithFormat:@"준비 중 오류가 났어요: %@", e.reason];
    }
}
