#import "HanaHome.h"
#import "HanaPrepare.h"
#import "HanaRefresh.h"
#import "AccountListViewController.h"
#import "LauncherMenuViewController.h"
#import "LauncherNavigationController.h"
#import "LauncherPreferences.h"
#import "LauncherPreferencesViewController.h"
#import "authenticator/BaseAuthenticator.h"
#import "UIKit+hook.h"
#import "utils.h"

// 안드로이드 MainMenuFragment 와 같은 값(색·주소·문구). 바꾸면 두 앱을 같이 바꾼다.
#define HEX(v) [UIColor colorWithRed:((v>>16)&0xff)/255.0 green:((v>>8)&0xff)/255.0 blue:(v&0xff)/255.0 alpha:((v>>24)&0xff)/255.0]
static NSString *const kHome = @"https://sites.google.com/view/hanaworld/";
static NSString *const kDiscord = @"https://discord.gg/Ge4AVCMGgW";
static NSString *const kNotices = @"https://script.google.com/macros/s/AKfycbwoeZVNlAdypoYRFM4EvDyEU5S0z85rhZTvHsSIADhFyJYvvmQLOV1sbLgAMofs9zSm/exec?format=json";

@interface LauncherNavigationController ()
- (void)performInstallOrShowDetails:(id)sender;
- (void)enterCustomControls;
@end

@interface HanaHomeView : UIView
@property(weak) UISplitViewController *split;
@property UIImageView *bg, *logo;
@property UIView *newsPill, *accountRow, *captionBox;
@property UILabel *newsTag, *newsText, *initial, *name, *caption;
@property UIButton *chip, *play;
@property CAGradientLayer *fill;
@property float fillFraction;
@property NSArray<NSDictionary *> *notices;
@property NSTimer *timer;
@end

static UIImage *bundled(NSString *file) {
    return [UIImage imageWithContentsOfFile:[NSBundle.mainBundle pathForResource:file ofType:nil inDirectory:@"hana/home"]];
}

static UIView *card(CGFloat radius) {
    UIView *v = [UIView new];
    v.backgroundColor = HEX(0xf0ffffffu);
    v.layer.cornerRadius = radius;
    v.translatesAutoresizingMaskIntoConstraints = NO;
    return v;
}

static UILabel *label(CGFloat size, BOOL bold, UIColor *color) {
    UILabel *l = [UILabel new];
    l.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    l.textColor = color;
    l.translatesAutoresizingMaskIntoConstraints = NO;
    return l;
}

@implementation HanaHomeView

- (LauncherNavigationController *)detail {
    return (LauncherNavigationController *)self.split.viewControllers.lastObject;
}

// 원래 화면이 준비 중일 때만 진행 막대가 보인다(setInteractionEnabled:).
- (BOOL)busy {
    UIProgressView *bar = self.detail.progressViewMain;
    return bar != nil && !bar.hidden;
}

- (UIButton *)cornerButton:(UIImage *)image action:(SEL)action label:(NSString *)a11y {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.backgroundColor = HEX(0xf0ffffffu);
    b.layer.cornerRadius = 22;
    b.tintColor = HEX(0xff3a2430u);
    [b setImage:image forState:UIControlStateNormal];
    b.imageView.contentMode = UIViewContentModeScaleAspectFit;
    b.imageEdgeInsets = UIEdgeInsetsMake(11, 11, 11, 11);
    b.accessibilityLabel = a11y;
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.widthAnchor constraintEqualToConstant:44].active = YES;
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (instancetype)initWithSplit:(UISplitViewController *)split {
    self = [super initWithFrame:split.view.bounds];
    self.tag = HanaHomeTag;
    self.split = split;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = HEX(0xffffe1ecu);
    UILayoutGuide *safe = self.safeAreaLayoutGuide;

    self.bg = [[UIImageView alloc] initWithImage:bundled(@"bg_wide.webp")];
    self.bg.contentMode = UIViewContentModeScaleAspectFill;
    self.bg.clipsToBounds = YES;
    self.bg.frame = self.bounds;
    self.bg.autoresizingMask = self.autoresizingMask;
    [self addSubview:self.bg];

    // 왼쪽 위 로고: 폭 min(240, 화면 높이의 45%)
    self.logo = [[UIImageView alloc] initWithImage:bundled(@"logo.png")];
    self.logo.contentMode = UIViewContentModeScaleAspectFit;
    self.logo.translatesAutoresizingMaskIntoConstraints = NO;
    self.logo.isAccessibilityElement = YES;
    self.logo.accessibilityLabel = @"하나월드";
    [self addSubview:self.logo];
    NSLayoutConstraint *logoW = [self.logo.widthAnchor constraintEqualToAnchor:self.heightAnchor multiplier:0.45];
    logoW.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [self.logo.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [self.logo.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [self.logo.widthAnchor constraintLessThanOrEqualToConstant:240], logoW,
        [self.logo.heightAnchor constraintEqualToAnchor:self.logo.widthAnchor],
    ]];

    // 오른쪽 위 구석 단추: 디스코드 · 안내 · 설정
    UIButton *discord = [self cornerButton:[bundled(@"discord.png") imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal] action:@selector(openDiscord) label:@"디스코드"];
    discord.imageEdgeInsets = UIEdgeInsetsMake(10, 9, 10, 9);
    UIStackView *corner = [[UIStackView alloc] initWithArrangedSubviews:@[
        discord,
        [self cornerButton:[UIImage systemImageNamed:@"info"] action:@selector(showInfo:) label:@"안내"],
        [self cornerButton:[UIImage systemImageNamed:@"gearshape"] action:@selector(showSettings:) label:@"설정"],
    ]];
    corner.spacing = 8;
    corner.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:corner];
    [NSLayoutConstraint activateConstraints:@[
        [corner.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [corner.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
    ]];

    // 오른쪽 아래 묶음: 계정 줄 → 큰 단추 → 안내 글. 폭 min(380, 화면 폭의 42%)
    self.accountRow = card(20);
    self.initial = label(14, YES, UIColor.whiteColor);
    self.initial.textAlignment = NSTextAlignmentCenter;
    self.initial.layer.cornerRadius = 8;
    self.initial.layer.masksToBounds = YES;
    self.name = label(14, YES, HEX(0xff3a2430u));
    self.name.lineBreakMode = NSLineBreakByTruncatingTail;
    self.chip = [UIButton buttonWithType:UIButtonTypeSystem];
    self.chip.backgroundColor = UIColor.whiteColor;
    self.chip.layer.cornerRadius = 18;
    self.chip.layer.borderWidth = 1;
    self.chip.layer.borderColor = HEX(0xffd8c3ccu).CGColor;
    self.chip.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    self.chip.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    [self.chip setTitleColor:HEX(0xffc24476u) forState:UIControlStateNormal];
    self.chip.translatesAutoresizingMaskIntoConstraints = NO;
    [self.chip addTarget:self action:@selector(chooseAccount:) forControlEvents:UIControlEventTouchUpInside];
    [self.chip setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    for (UIView *v in @[self.initial, self.name, self.chip]) [self.accountRow addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [self.accountRow.heightAnchor constraintGreaterThanOrEqualToConstant:52],
        [self.initial.leadingAnchor constraintEqualToAnchor:self.accountRow.leadingAnchor constant:12],
        [self.initial.centerYAnchor constraintEqualToAnchor:self.accountRow.centerYAnchor],
        [self.initial.widthAnchor constraintEqualToConstant:28],
        [self.initial.heightAnchor constraintEqualToConstant:28],
        [self.name.leadingAnchor constraintEqualToAnchor:self.initial.trailingAnchor constant:10],
        [self.name.centerYAnchor constraintEqualToAnchor:self.accountRow.centerYAnchor],
        [self.chip.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.name.trailingAnchor constant:8],
        [self.chip.trailingAnchor constraintEqualToAnchor:self.accountRow.trailingAnchor constant:-4],
        [self.chip.centerYAnchor constraintEqualToAnchor:self.accountRow.centerYAnchor],
        [self.chip.heightAnchor constraintGreaterThanOrEqualToConstant:44],
    ]];

    self.play = [UIButton buttonWithType:UIButtonTypeCustom];
    self.play.layer.cornerRadius = 24;
    self.play.layer.masksToBounds = YES;
    self.play.titleLabel.font = [UIFont boldSystemFontOfSize:20];
    self.play.titleLabel.adjustsFontSizeToFitWidth = YES;
    self.play.titleLabel.minimumScaleFactor = 0.7;
    self.play.translatesAutoresizingMaskIntoConstraints = NO;
    self.fill = [CAGradientLayer layer];
    self.fill.colors = @[(id)HEX(0xffc24476u).CGColor, (id)HEX(0xffa12f5eu).CGColor];
    self.fill.startPoint = CGPointMake(0, 0.5);
    self.fill.endPoint = CGPointMake(1, 0.5);
    [self.play.layer insertSublayer:self.fill atIndex:0];
    [self.play addTarget:self action:@selector(tapPlay:) forControlEvents:UIControlEventTouchUpInside];
    [self.play.heightAnchor constraintGreaterThanOrEqualToConstant:64].active = YES;

    self.captionBox = card(12);
    self.caption = label(12, NO, HEX(0xff6e5160u));
    self.caption.numberOfLines = 0;
    self.caption.textAlignment = NSTextAlignmentCenter;
    [self.captionBox addSubview:self.caption];
    [NSLayoutConstraint activateConstraints:@[
        [self.caption.topAnchor constraintEqualToAnchor:self.captionBox.topAnchor constant:6],
        [self.caption.bottomAnchor constraintEqualToAnchor:self.captionBox.bottomAnchor constant:-6],
        [self.caption.leadingAnchor constraintEqualToAnchor:self.captionBox.leadingAnchor constant:10],
        [self.caption.trailingAnchor constraintEqualToAnchor:self.captionBox.trailingAnchor constant:-10],
    ]];

    UIStackView *bottom = [[UIStackView alloc] initWithArrangedSubviews:@[self.accountRow, self.play, self.captionBox]];
    bottom.axis = UILayoutConstraintAxisVertical;
    bottom.spacing = 10;
    [bottom setCustomSpacing:6 afterView:self.play];
    bottom.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:bottom];
    NSLayoutConstraint *bottomW = [bottom.widthAnchor constraintEqualToAnchor:self.widthAnchor multiplier:0.42];
    bottomW.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [bottom.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [bottom.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-14],
        [bottom.widthAnchor constraintLessThanOrEqualToConstant:380], bottomW,
    ]];

    // 왼쪽 아래 소식 줄: 태그 · 문구 · ›
    self.newsPill = card(22);
    self.newsTag = label(12, YES, HEX(0xffc24476u));
    self.newsTag.backgroundColor = HEX(0xffffe1ecu);
    self.newsTag.textAlignment = NSTextAlignmentCenter;
    self.newsTag.layer.cornerRadius = 9;
    self.newsTag.layer.masksToBounds = YES;
    self.newsText = label(14, NO, HEX(0xff3a2430u));
    self.newsText.lineBreakMode = NSLineBreakByTruncatingTail;
    UILabel *chevron = label(18, YES, HEX(0xff6e5160u));
    chevron.text = @"›";
    for (UIView *v in @[self.newsTag, self.newsText, chevron]) [self.newsPill addSubview:v];
    [self.newsTag setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [chevron setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self addSubview:self.newsPill];
    [NSLayoutConstraint activateConstraints:@[
        [self.newsPill.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [self.newsPill.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [self.newsPill.trailingAnchor constraintLessThanOrEqualToAnchor:bottom.leadingAnchor constant:-16],
        [self.newsPill.heightAnchor constraintGreaterThanOrEqualToConstant:48],
        [self.newsTag.leadingAnchor constraintEqualToAnchor:self.newsPill.leadingAnchor constant:12],
        [self.newsTag.centerYAnchor constraintEqualToAnchor:self.newsPill.centerYAnchor],
        [self.newsTag.heightAnchor constraintEqualToConstant:22],
        [self.newsTag.widthAnchor constraintGreaterThanOrEqualToConstant:44],
        [self.newsText.leadingAnchor constraintEqualToAnchor:self.newsTag.trailingAnchor constant:8],
        [self.newsText.centerYAnchor constraintEqualToAnchor:self.newsPill.centerYAnchor],
        [chevron.leadingAnchor constraintEqualToAnchor:self.newsText.trailingAnchor constant:6],
        [chevron.trailingAnchor constraintEqualToAnchor:self.newsPill.trailingAnchor constant:-14],
        [chevron.centerYAnchor constraintEqualToAnchor:self.newsPill.centerYAnchor],
    ]];
    self.newsPill.accessibilityTraits = UIAccessibilityTraitButton;
    [self.newsPill addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapNews)]];

    [self loadNotices];
    [self render];
    __weak HanaHomeView *weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        if (!weakSelf) [t invalidate]; else if (weakSelf.window) [weakSelf render];   // 게임 화면일 땐 쉰다
    }];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGRect b = self.play.bounds;
    self.fill.frame = CGRectMake(0, 0, b.size.width * self.fillFraction, b.size.height);
    [CATransaction commit];
}

#pragma mark - 상태

- (void)render {
    BaseAuthenticator *account = BaseAuthenticator.current;
    NSString *user = account.authData[@"username"];
    BOOL loggedIn = user.length > 0;
    BOOL demo = [user hasPrefix:@"Demo."];
    // 하나월드는 자바 에디션을 가진 Microsoft 계정만 들어온다(HanaPrepare 와 같은 조건).
    BOOL noJava = loggedIn && (demo || ![account isKindOfClass:MicrosoftAuthenticator.class]);
    LauncherNavigationController *detail = self.detail;
    BOOL busy = self.busy;

    NSString *shown = demo ? [user substringFromIndex:5] : user;
    self.initial.text = loggedIn ? [shown substringToIndex:1].uppercaseString : @"?";
    self.initial.backgroundColor = HEX(loggedIn && !noJava ? 0xffb85a30u : 0xff8c7480u);
    self.name.text = loggedIn ? shown : @"로그인이 필요해요";
    [self.chip setTitle:loggedIn ? @"계정 바꾸기" : @"로그인" forState:UIControlStateNormal];
    self.chip.enabled = !busy;

    NSString *title, *caption;
    UIColor *titleColor = UIColor.whiteColor, *base = HEX(0xffa12f5eu);
    float fill = 1;
    CGFloat border = 0;
    if (busy) {
        float p = detail.progressViewMain.progress;
        title = p > 0 ? [NSString stringWithFormat:@"준비 중 %d%%", (int)(p * 100)] : @"준비 중";
        caption = detail.progressText.text.length ? detail.progressText.text : @"게임 파일을 준비하고 있어요";
        base = HEX(0xff6e2a48u);
        fill = p;
    } else if (noJava) {
        title = @"다른 계정으로 로그인";
        caption = @"자바 에디션을 산 Microsoft 계정이 필요해요 · 폰용 마인크래프트(베드락)로는 들어올 수 없어요";
        titleColor = HEX(0xffc24476u);
        base = UIColor.whiteColor;
        fill = 0;
        border = 1;
    } else if (!loggedIn) {
        title = @"Microsoft로 시작";
        caption = @"로그인하면 바로 게임 준비를 시작해요";
    } else {
        title = @"▶  게임 시작";
        // 마인크래프트 본체 jar 가 있으면 이미 한 번 받은 기기(안드로이드는 PREF_READY 로 같은 판단)
        BOOL ready = [NSFileManager.defaultManager fileExistsAtPath:[NSString stringWithFormat:@"%s/versions/1.21.1/1.21.1.jar", getenv("GAME_DIR")]];
        caption = ready ? @"게임 파일 준비 끝 · 바로 들어가요" : @"처음 한 번은 게임 파일을 받아요(500MB 이상) · Wi-Fi를 추천해요";
    }
    [self.play setTitle:title forState:UIControlStateNormal];
    [self.play setTitleColor:titleColor forState:UIControlStateNormal];
    self.play.backgroundColor = base;
    self.play.layer.borderWidth = border;
    self.play.layer.borderColor = HEX(0xffe2d3dau).CGColor;
    self.play.accessibilityLabel = title;
    self.caption.text = caption;
    if (self.fillFraction != fill) {
        self.fillFraction = fill;
        [self setNeedsLayout];
    }

    // 소식 줄: 계정 안내가 먼저, 없으면 공지 첫 줄. 둘 다 없으면 숨김(안드로이드 가로 화면과 같음).
    NSString *tag = nil, *text = nil;
    if (noJava) { tag = @"확인"; text = @"이 계정에는 마인크래프트 자바 에디션이 없어요"; }
    else if (!loggedIn) { tag = @"처음"; text = @"마인크래프트 자바 에디션 계정이 필요해요"; }
    else if (self.notices.count) {
        NSDictionary *first = self.notices.firstObject;
        tag = [first[@"isNew"] boolValue] ? @"새 소식" : @"소식";
        text = first[@"title"];
    }
    self.newsPill.hidden = text == nil;
    self.newsTag.text = tag ? [NSString stringWithFormat:@"  %@  ", tag] : nil;
    self.newsText.text = text;
    self.newsPill.accessibilityLabel = text ? [NSString stringWithFormat:@"%@, %@", tag, text] : nil;
}

- (void)loadNotices {
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:kNotices] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:10];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *res, NSError *error) {
        if (error || data.length == 0 || data.length > 256 * 1024) return;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![json isKindOfClass:NSDictionary.class] || ![json[@"ok"] boolValue] || ![json[@"items"] isKindOfClass:NSArray.class]) return;
        NSMutableArray *items = [NSMutableArray new];
        for (NSDictionary *item in json[@"items"]) {
            if (![item isKindOfClass:NSDictionary.class] || ![item[@"title"] isKindOfClass:NSString.class]) continue;
            NSString *t = item[@"title"];
            if (t.length > 60) t = [[t substringToIndex:60] stringByAppendingString:@"…"];
            [items addObject:@{@"title": t, @"isNew": @([item[@"isNew"] boolValue])}];
            if (items.count == 5) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ self.notices = items; [self render]; });
    }] resume];
}

#pragma mark - 단추

- (UIViewController *)host {
    UIViewController *vc = self.split;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)present:(UIViewController *)vc from:(UIView *)source {
    if (source) {
        vc.popoverPresentationController.sourceView = source;
        vc.popoverPresentationController.sourceRect = source.bounds;
    }
    [self.host presentViewController:vc animated:YES completion:nil];
}

- (void)openURL:(NSString *)url {
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil];
}

- (void)openDiscord { [self openURL:kDiscord]; }

- (void)tapPlay:(UIButton *)sender {
    BaseAuthenticator *account = BaseAuthenticator.current;
    NSString *user = account.authData[@"username"];
    if (self.busy) return; // 준비 중에는 상태만 보여 준다(안드로이드와 같음)
    if (user.length == 0 || [user hasPrefix:@"Demo."] || ![account isKindOfClass:MicrosoftAuthenticator.class]) {
        [self chooseAccountFrom:sender thenPlay:YES];
        return;
    }
    [self.detail performInstallOrShowDetails:sender];
}

- (void)chooseAccount:(UIButton *)sender { [self chooseAccountFrom:sender thenPlay:NO]; }

// 원래 사이드바의 selectAccount: 와 같은 처리. 사이드바가 화면에 없어도 되게 여기서 띄운다.
- (void)chooseAccountFrom:(UIView *)source thenPlay:(BOOL)thenPlay {
    LauncherMenuViewController *menu = ((UINavigationController *)self.split.viewControllers.firstObject).viewControllers.firstObject;
    AccountListViewController *vc = [AccountListViewController new];
    __weak HanaHomeView *weakSelf = self;
    vc.whenDelete = ^(NSString *name) {
        if ([name isEqualToString:getPrefObject(@"internal.selected_account")]) {
            BaseAuthenticator.current = nil;
            setPrefObject(@"internal.selected_account", @"");
            [menu updateAccountInfo];
        }
        [weakSelf render];
    };
    vc.whenItemSelected = ^{
        setPrefObject(@"internal.selected_account", BaseAuthenticator.current.authData[@"username"]);
        [menu updateAccountInfo];
        [weakSelf render];
        if (thenPlay) dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf tapPlay:weakSelf.play]; });
    };
    vc.modalPresentationStyle = UIModalPresentationPopover;
    vc.preferredContentSize = CGSizeMake(350, 250);
    vc.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionAny;
    vc.popoverPresentationController.delegate = vc;
    [self present:vc from:source];
}

- (void)tapNews {
    NSString *user = BaseAuthenticator.current.authData[@"username"];
    if (user.length == 0 || [user hasPrefix:@"Demo."]) [self chooseAccountFrom:self.newsPill thenPlay:NO];
    else [self showNotices];
}

- (UIAlertController *)sheet:(NSString *)title {
    return [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
}

- (void)add:(UIAlertController *)alert title:(NSString *)title run:(void (^)(void))run {
    [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { run(); }]];
}

- (void)message:(NSString *)title text:(NSString *)text extra:(NSString *)extra run:(void (^)(void))run {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:text preferredStyle:UIAlertControllerStyleAlert];
    if (extra) [self add:alert title:extra run:run];
    [alert addAction:[UIAlertAction actionWithTitle:@"닫기" style:UIAlertActionStyleCancel handler:nil]];
    [self present:alert from:nil];
}

- (void)showInfo:(UIButton *)sender {
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    UIAlertController *alert = [self sheet:[NSString stringWithFormat:@"하나월드 iOS %@ · 시험판", version ?: @""]];
    [self add:alert title:@"패치 안내" run:^{ [self showNotices]; }];
    [self add:alert title:@"조작 도움말" run:^{
        [self message:@"조작 도움말" text:@"이동은 왼쪽 조이스틱, 시점은 화면을 끌어서 바꿔요.\n공격과 아이템 사용은 전용 단추를 눌러 주세요.\n처음에는 Wi-Fi 에서 준비해 주세요.\n게임 메뉴에서 멈추면 멀티플레이 → 하나월드로 들어가 주세요.\n\n마인크래프트 자바 에디션 계정이 필요해요."
                extra:@"터치 단추 편집" run:^{ [self.detail enterCustomControls]; }];
    }];
    [self add:alert title:@"오픈소스 안내" run:^{
        [self message:@"오픈소스 안내" text:@"이 앱은 오픈소스 접속기 Amethyst iOS(PojavLauncher 계열, LGPL-3.0)를 하나월드가 고쳐 만들었어요.\n고친 소스 전체는 이 앱을 받은 곳에서 함께 받을 수 있어요.\n\n함께 들어 있는 오픈소스의 라이선스와 출처 목록은 소스 묶음의 LICENSE 에 있어요.\n마인크래프트와 각 모드의 권리는 해당 제작자에게 있어요." extra:nil run:nil];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"닫기" style:UIAlertActionStyleCancel handler:nil]];
    [self present:alert from:sender];
}

- (void)showNotices {
    NSMutableString *text = [NSMutableString new];
    if (self.notices.count == 0) [text appendString:@"소식을 아직 못 받았어요. 홈페이지에서 전체 내역을 볼 수 있어요."];
    for (NSDictionary *item in self.notices)
        [text appendFormat:@"%@%@\n", [item[@"isNew"] boolValue] ? @"● " : @"· ", item[@"title"]];
    [self message:@"패치 안내" text:[text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]
            extra:@"전체 내역 보기" run:^{ [self openURL:kHome]; }];
}

- (void)showSettings:(UIButton *)sender {
    NSString *user = BaseAuthenticator.current.authData[@"username"];
    UIAlertController *alert = [self sheet:@"설정"];
    [self add:alert title:user.length ? [NSString stringWithFormat:@"계정 바꾸기 · %@", [user hasPrefix:@"Demo."] ? [user substringFromIndex:5] : user] : @"계정 바꾸기"
          run:^{ [self chooseAccountFrom:sender thenPlay:NO]; }];
    [self add:alert title:@"터치 단추 편집" run:^{ [self.detail enterCustomControls]; }];
    NSDate *until = HanaRefresh.expiryDate;
    NSDateFormatter *fmt = [NSDateFormatter new];
    fmt.dateFormat = @"M월 d일";
    [self add:alert title:until ? [NSString stringWithFormat:@"앱 기간 연장 · %@까지", [fmt stringFromDate:until]] : @"앱 기간 연장"
          run:^{ [HanaRefresh runManually]; }];
    [self add:alert title:@"오류 기록 보내기" run:^{
        // 앱 기록(이번 · 지난번) + 게임 기록. 준비에 실패하면 게임이 안 켜져 이유가 이번 기록에만 있다(12-25). hs_err 는 실행 인자(계정 토큰)가 들어 있어 넣지 않는다.
        NSMutableArray<NSURL *> *logs = [NSMutableArray array];
        for (NSString *path in @[[NSString stringWithFormat:@"%s/latestlog.txt", getenv("AME_HOME")], [NSString stringWithFormat:@"%s/latestlog.old.txt", getenv("AME_HOME")], [HanaGameDirectory() stringByAppendingPathComponent:@"logs/latest.log"]])
            if ([NSFileManager.defaultManager fileExistsAtPath:path]) [logs addObject:[NSURL fileURLWithPath:path]];
        if (logs.count == 0) { [self message:@"오류 기록" text:@"아직 보낼 기록이 없어요. 게임을 한 번 켠 뒤 다시 눌러 주세요." extra:nil run:nil]; return; }
        UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:logs applicationActivities:nil];
        [self present:share from:sender];
    }];
    [self add:alert title:@"하나월드 홈페이지" run:^{ [self openURL:kHome]; }];
    [self add:alert title:@"디스코드" run:^{ [self openDiscord]; }];
    [self add:alert title:@"고급 설정" run:^{
        LauncherPreferencesViewController *prefs = [LauncherPreferencesViewController new];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:prefs];
        prefs.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose primaryAction:[UIAction actionWithHandler:^(UIAction *a) {
            [nav dismissViewControllerAnimated:YES completion:nil];
        }]];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [self present:nav from:nil];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"닫기" style:UIAlertActionStyleCancel handler:nil]];
    [self present:alert from:sender];
}

@end

void HanaHomeAttach(UISplitViewController *split) {
    [split.view addSubview:[[HanaHomeView alloc] initWithSplit:split]];
}

// 12-22 사용자 "실행안될때는 새로 클라받아달라고". 앱을 지우면 설정이 날아가 덮어 설치로 안내한다.
void HanaShowPrepareFailure(NSString *reason, void (^retry)(void)) {
    NSLog(@"[Hana] 준비 실패: %@", reason);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"준비를 마치지 못했어요"
        message:[reason stringByAppendingString:@"\n\n계속 안 되면 새로 받아서 설치해 주세요. 앱을 지우지 말고 그대로 덮어 설치하면 설정이 남아요."]
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"다시 시도" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { retry(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"새로 받기" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:kHome] options:@{} completionHandler:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"닫기" style:UIAlertActionStyleCancel handler:nil]];
    // currentVC() 는 떠 있는 알림 아래 화면을 돌려줘서 그 위에는 못 띄운다. 맨 위 화면까지 따라간다
    UIViewController *top = UIWindow.mainWindow.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    [top presentViewController:alert animated:YES completion:nil];
}
