#import <WebKit/WebKit.h>
#import <Security/Security.h>
#include <stdlib.h>
#import "HanaDiscord.h"
#import "HanaPrepare.h"
#import "../authenticator/BaseAuthenticator.h"

// 안드로이드 HanaDiscord.java 와 같은 값 — 디스코드 개발자 화면에 등록된 주소라 바꾸면 승인이 거절된다.
static NSString *const kClientId = @"1563728098271174778";
static NSString *const kRedirect = @"http://127.0.0.1:47265/discord";
static const char *const kEnv = "HANA_DISCORD_LINK";
static NSString *const kPrefLater = @"hana_discord_later", *const kPrefSkip = @"hana_discord_skip";
static const NSInteger kMaxLater = 3, kSkipAfterLater = 3;

static NSString *gToken, *gTokenUuid;   // 메모리에만(파일·로그 금지)
static BOOL gBypass;                    // 답한 뒤 이어서 시작할 때 한 번 건너뛰기

typedef NS_ENUM(NSInteger, HanaDiscordOutcome) { OutcomeNone, OutcomeToken, OutcomeDenied, OutcomeBadState };

static BOOL reMatch(NSString *s, NSString *re) {
    return s && [[NSPredicate predicateWithFormat:@"SELF MATCHES %@", re] evaluateWithObject:s];
}
static NSString *norm(NSString *u) {
    return [u isKindOfClass:NSString.class] ? [u stringByReplacingOccurrencesOfString:@"-" withString:@""].lowercaseString : @"";
}
static NSString *newState(void) {
    uint8_t b[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof b, b) != errSecSuccess) arc4random_buf(b, sizeof b);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < 16; i++) [s appendFormat:@"%02x", b[i]];
    return s;
}
static NSString *authorizeUrl(NSString *state) {
    return [NSString stringWithFormat:@"https://discord.com/oauth2/authorize?response_type=token&client_id=%@&scope=identify%%20guilds.join"
        "&redirect_uri=http%%3A%%2F%%2F127.0.0.1%%3A47265%%2Fdiscord&state=%@&prompt=consent", kClientId, state];
}

// 돌아올 주소로 가는 주소인지 보고, 맞으면 # 뒤를 읽는다(안드로이드 HanaDiscord.parse 와 같은 규칙).
static HanaDiscordOutcome parseRedirect(NSString *url, NSString *state, NSString **token) {
    if (![url hasPrefix:kRedirect]) return OutcomeNone;
    if (url.length > kRedirect.length && [@"#?/" rangeOfString:[url substringWithRange:NSMakeRange(kRedirect.length, 1)]].location == NSNotFound) return OutcomeNone;
    NSRange hash = [url rangeOfString:@"#"], query = [url rangeOfString:@"?"];
    NSString *part = hash.location != NSNotFound ? [url substringFromIndex:hash.location + 1]
        : query.location != NSNotFound ? [url substringFromIndex:query.location + 1] : @"";
    NSString *got = nil, *tok = nil;
    BOOL error = NO;
    for (NSString *kv in [part componentsSeparatedByString:@"&"]) {
        NSRange eq = [kv rangeOfString:@"="];
        NSString *k = eq.location == NSNotFound ? kv : [kv substringToIndex:eq.location];
        NSString *v = eq.location == NSNotFound ? @"" : [kv substringFromIndex:eq.location + 1];
        if ([k isEqualToString:@"state"]) got = v;
        else if ([k isEqualToString:@"access_token"]) tok = v;
        else if ([k isEqualToString:@"error"]) error = YES;
    }
    if (!reMatch(got, @"[0-9a-f]{32}") || ![got isEqualToString:state]) return OutcomeBadState;
    if (error) return OutcomeDenied;
    if (reMatch(tok, @"[A-Za-z0-9._-]{20,200}")) { *token = tok; return OutcomeToken; }
    return OutcomeDenied;
}

// 게임(코어 클라 DiscordLinkClient)이 남긴 이 계정의 연결 상태: @YES · @NO · nil(모름).
static NSNumber *linkedState(NSString *uuid) {
    NSString *path = [HanaGameDirectory() stringByAppendingPathComponent:@"hana/discord-link.json"];
    NSDictionary *attr = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (!attr || attr.fileSize > 4096) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSDictionary *r = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![r isKindOfClass:NSDictionary.class]) return nil;
    id l = r[@"linked"];
    if (l != (id)kCFBooleanTrue && l != (id)kCFBooleanFalse) return nil;
    NSString *u = norm(r[@"uuid"]);
    return u.length == 32 && [u isEqualToString:uuid] ? l : nil;
}

static void keepToken(NSString *token, NSString *uuid) {
    gToken = token;
    gTokenUuid = uuid;
    setenv(kEnv, token.UTF8String, 1);   // 같은 프로세스에서 뜨는 자바가 System.getenv 로 읽는다
}
static void dropToken(void) {
    gToken = gTokenUuid = nil;
    unsetenv(kEnv);
}

// 디스코드 승인 화면을 앱 안 창으로 열고, 돌아올 주소로 넘어가는 순간 # 뒤 토큰을 읽고 닫는다.
@interface HanaDiscordAuthViewController : UIViewController <WKNavigationDelegate>
@property(nonatomic) NSString *state, *uuid;
@property(nonatomic, copy) void (^done)(void);
@property(nonatomic) WKWebView *web;
@property(nonatomic) BOOL finished;
@end

@implementation HanaDiscordAuthViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.title = @"디스코드에서 [승인]을 눌러 주세요";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"닫기"
        style:UIBarButtonItemStyleDone target:self action:@selector(close)];
    self.web = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:[WKWebViewConfiguration new]];
    self.web.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.web.navigationDelegate = self;
    [self.view addSubview:self.web];
    [self.web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:authorizeUrl(self.state)]]];
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    NSString *url = action.request.URL.absoluteString;
    NSString *token = nil;
    HanaDiscordOutcome outcome = parseRedirect(url, self.state, &token);
    if (outcome == OutcomeNone) {
        // discord:// 같은 앱 주소는 창 안에서 못 연다 — 웹 주소(보안 문자 틀 포함)만 들인다
        NSString *scheme = action.request.URL.scheme.lowercaseString;
        BOOL web = [@[@"https", @"http", @"about", @"data", @"blob"] containsObject:scheme ?: @""];
        decisionHandler(web ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
        return;
    }
    decisionHandler(WKNavigationActionPolicyCancel);   // 127.0.0.1 은 폰에서 열 곳이 없다
    if (outcome == OutcomeBadState || self.finished) return;
    if (outcome == OutcomeToken) keepToken(token, self.uuid);
    [self close];
}

- (void)close {
    if (self.finished) return;
    self.finished = YES;
    [self.web stopLoading];
    void (^done)(void) = self.done;
    [self.navigationController dismissViewControllerAnimated:YES completion:^{ if (done) done(); }];
}
@end

BOOL HanaDiscordBeforePlay(UIViewController *host, void (^start)(void)) {
    if (gBypass) { gBypass = NO; return NO; }
    BaseAuthenticator *account = BaseAuthenticator.current;
    if (![account isKindOfClass:MicrosoftAuthenticator.class]) return NO;
    NSString *uuid = norm(account.authData[@"profileId"]);
    if (uuid.length != 32) return NO;
    if (gToken && [gTokenUuid isEqualToString:uuid]) return NO;   // 이미 받아 둠 — 게임에 들어가면 이어진다
    if (gToken) dropToken();                                       // 다른 계정 것이면 버린다

    // PC 와 같은 안내 규칙: 게임이 '안 이어짐'이라고 알려 준 계정만, '다음에' 3번까지, '다음에' 뒤 3번은 건너뜀.
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    NSInteger later = [prefs integerForKey:kPrefLater], skip = [prefs integerForKey:kPrefSkip];
    NSNumber *linked = linkedState(uuid);
    BOOL show = linked && !linked.boolValue && later < kMaxLater && skip <= 0;
    NSInteger next = show ? skip : MAX(0, skip - 1);
    if (next != skip) [prefs setInteger:next forKey:kPrefSkip];
    if (!show) return NO;

    void (^go)(void) = ^{ gBypass = YES; start(); };
    NSString *name = account.authData[@"username"];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:@"%@ × 디스코드", [name isKindOfClass:NSString.class] && name.length ? name : @"내 계정"]
        message:@"계정을 이으면 디스코드 서버 가입 · 인증 · 닉네임까지 한 번에 돼요.\n\n· 모든 채널과 음성 수다방\n· 게임 닉네임으로 자동 변경\n· 첫 연결 보상: 어드벤처 코인 3 · 하이퍼볼 5 (우편으로 한 번)\n\n디스코드 아이디와 이름만 받아요. 비밀번호와 메시지는 볼 수 없어요."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"다음에 할게요" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        [prefs setInteger:later + 1 forKey:kPrefLater];
        [prefs setInteger:kSkipAfterLater forKey:kPrefSkip];
        go();
    }]];
    UIAlertAction *link = [UIAlertAction actionWithTitle:@"디스코드로 잇기" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        HanaDiscordAuthViewController *vc = [HanaDiscordAuthViewController new];
        vc.state = newState();
        vc.uuid = uuid;
        vc.done = go;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;   // 아래로 쓸어 닫아 done 을 건너뛰지 않게
        [host presentViewController:nav animated:YES completion:nil];
    }];
    [alert addAction:link];
    alert.preferredAction = link;
    [host presentViewController:alert animated:YES completion:nil];
    return YES;
}
