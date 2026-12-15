#import "HanaBuiltInJIT.h"
#import "HanaRefresh.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "authenticator/BaseAuthenticator.h"
#import "AFNetworking.h"
#import "ALTServerConnection.h"
#import "CustomControlsViewController.h"
#import "DownloadProgressViewController.h"
#import "JavaGUIViewController.h"
#import "LauncherMenuViewController.h"
#import "LauncherNavigationController.h"
#import "LauncherPreferences.h"
#import "MinecraftResourceDownloadTask.h"
#import "MinecraftResourceUtils.h"
#import "PickTextField.h"
#import "PLPickerView.h"
#import "PLProfiles.h"
#import "UIKit+AFNetworking.h"
#import "UIKit+hook.h"
#import "ios_uikit_bridge.h"
#import "utils.h"
#import "hana/HanaPrepare.h"
#import "hana/HanaDiscord.h"

#import <objc/runtime.h>
#include <sys/time.h>

#define AUTORESIZE_MASKS UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin

static void *ProgressObserverContext = &ProgressObserverContext;

@interface LauncherNavigationController () <UIDocumentPickerDelegate, UIPickerViewDataSource, PLPickerViewDelegate, UIPopoverPresentationControllerDelegate> {
}

@property(nonatomic) MinecraftResourceDownloadTask* task;
@property(nonatomic) UINavigationController* progressVC;
@property(nonatomic) NSArray* globalToolbarItems;
@property(nonatomic) PLPickerView* versionPickerView;
@property(nonatomic) PickTextField* versionTextField;
@property(nonatomic) UIButton* buttonInstall;
@property(nonatomic) UIBarButtonItem* buttonInstallItem;
@property(nonatomic) int profileSelectedAt;

@end

@implementation LauncherNavigationController

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    static dispatch_once_t once; // 앱 켤 때 한 번: 7일 기간이 3일 아래로 남았으면 알아서 연장
    dispatch_once(&once, ^{ [HanaRefresh checkAtLaunch]; });
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    if ([self respondsToSelector:@selector(setNeedsUpdateOfScreenEdgesDeferringSystemGestures)]) {
        [self setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    }
    UIToolbar *targetToolbar = self.toolbar;
    BOOL hasLiquidGlass = _UISolariumEnabled && _UISolariumEnabled();
    
    if(hasLiquidGlass) {
        self.versionTextField = [[PickTextField alloc] initWithFrame:CGRectMake(0, 0, MIN(self.view.frame.size.width,self.view.frame.size.height)*0.8 - 40, 36)];
        self.progressViewMain = [[UIProgressView alloc] initWithFrame:CGRectMake(20, -5, self.versionTextField.frame.size.width-40, 0)];
    } else {
        self.versionTextField = [[PickTextField alloc] initWithFrame:CGRectMake(4, 4, self.toolbar.frame.size.width * 0.8 - 8, self.toolbar.frame.size.height - 8)];
        self.progressViewMain = [[UIProgressView alloc] initWithFrame:CGRectMake(0, 0, targetToolbar.frame.size.width, 0)];
    }
    [self.versionTextField addTarget:self.versionTextField action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
    self.versionTextField.autoresizingMask = AUTORESIZE_MASKS;
    self.versionTextField.placeholder = @"Specify version...";
    self.versionTextField.leftView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 40, 40)];
    self.versionTextField.rightView = [[UIImageView alloc] initWithImage:[[UIImage imageNamed:@"SpinnerArrow"] _imageWithSize:CGSizeMake(30, 30)]];
    self.versionTextField.rightView.frame = CGRectMake(0, 0, self.versionTextField.frame.size.height * 0.9, self.versionTextField.frame.size.height * 0.9);
    self.versionTextField.leftViewMode = UITextFieldViewModeAlways;
    self.versionTextField.rightViewMode = UITextFieldViewModeAlways;
    self.versionTextField.textAlignment = NSTextAlignmentCenter;

    self.versionPickerView = [[PLPickerView alloc] init];
    self.versionPickerView.delegate = self;
    self.versionPickerView.dataSource = self;

    [self reloadProfileList];

    self.versionTextField.inputView = self.versionPickerView;
    [self.versionTextField setupDoneButtonWithTarget:self action:@selector(versionClosePicker)];

    UIView *textFieldContainer = nil;
    if(hasLiquidGlass) {
        textFieldContainer = [[UIView alloc] initWithFrame:self.versionTextField.frame];
        [textFieldContainer addSubview:self.progressViewMain];
        self.buttonInstallItem = [[UIBarButtonItem alloc] initWithTitle:localize(@"Play", nil)
                                                                  style:UIBarButtonItemStylePlain
                                                                 target:self
                                                                 action:@selector(performInstallOrShowDetails:)];
        self.buttonInstallItem.enabled = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.buttonInstallItem.buttonGlassView.backgroundColor = [UIColor colorWithRed:121/255.0 green:56/255.0 blue:162/255.0 alpha:0.5];
        });
        [textFieldContainer addSubview:self.versionTextField];
        UIBarButtonItem *textFieldItem = [[UIBarButtonItem alloc] initWithCustomView:textFieldContainer];
        self.globalToolbarItems = @[
            textFieldItem,
            self.buttonInstallItem,
        ];
    } else {
        self.buttonInstall = [UIButton buttonWithType:UIButtonTypeSystem];
        setButtonPointerInteraction(self.buttonInstall);
        [self.buttonInstall setTitle:localize(@"Play", nil) forState:UIControlStateNormal];
        self.buttonInstall.autoresizingMask = AUTORESIZE_MASKS;
        self.buttonInstall.backgroundColor = [UIColor colorWithRed:121/255.0 green:56/255.0 blue:162/255.0 alpha:1.0];
        self.buttonInstall.layer.cornerRadius = 5;
        self.buttonInstall.frame = CGRectMake(self.toolbar.frame.size.width * 0.8, 4, self.toolbar.frame.size.width * 0.2, self.toolbar.frame.size.height - 8);
        self.buttonInstall.tintColor = UIColor.whiteColor;
        self.buttonInstall.enabled = NO;
        [self.buttonInstall addTarget:self action:@selector(performInstallOrShowDetails:) forControlEvents:UIControlEventPrimaryActionTriggered];
        [targetToolbar addSubview:self.progressViewMain];
        [targetToolbar addSubview:self.versionTextField];
        [targetToolbar addSubview:self.buttonInstall];
    }
    
    self.progressViewMain.autoresizingMask = AUTORESIZE_MASKS;
    self.progressViewMain.hidden = YES;
    self.progressText = [[UILabel alloc] initWithFrame:self.versionTextField.frame];
    self.progressText.adjustsFontSizeToFitWidth = YES;
    self.progressText.autoresizingMask = AUTORESIZE_MASKS;
    self.progressText.font = [self.progressText.font fontWithSize:16];
    self.progressText.textAlignment = NSTextAlignmentCenter;
    self.progressText.userInteractionEnabled = NO;
    
    if(hasLiquidGlass) {
        [textFieldContainer addSubview:self.progressText];
    } else {
        [targetToolbar addSubview:self.progressText];
    }

    [self fetchRemoteVersionList];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(receiveNotification:) 
        name:@"InstallModpack"
        object:nil];

    if ([BaseAuthenticator.current isKindOfClass:MicrosoftAuthenticator.class]) {
        // Perform token refreshment on startup
        [self setInteractionEnabled:NO forDownloading:NO];
        id callback = ^(id status, BOOL success) {
            status = [status description];
            self.progressText.text = status;
            if (status == nil) {
                [self setInteractionEnabled:YES forDownloading:NO];
            } else if (!success) {
                showDialog(localize(@"Error", nil), status);
            }
        };
        [BaseAuthenticator.current refreshTokenWithCallback:callback];
    }
}

- (void)setViewControllers:(NSArray<UIViewController *> *)viewControllers animated:(BOOL)animated {
    [super setViewControllers:viewControllers animated:animated];
    if (!viewControllers.firstObject.toolbarItems && self.globalToolbarItems) {
        viewControllers.firstObject.toolbarItems = self.globalToolbarItems;
    }
}

- (BOOL)isVersionInstalled:(NSString *)versionId {
    NSString *localPath = [NSString stringWithFormat:@"%s/versions/%@", getenv("GAME_DIR"), versionId];
    BOOL isDirectory;
    [NSFileManager.defaultManager fileExistsAtPath:localPath isDirectory:&isDirectory];
    return isDirectory;
}

- (void)fetchLocalVersionList {
    if (!localVersionList) {
        localVersionList = [NSMutableArray new];
    }
    [localVersionList removeAllObjects];

    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *versionPath = [NSString stringWithFormat:@"%s/versions/", getenv("GAME_DIR")];
    NSArray *list = [fileManager contentsOfDirectoryAtPath:versionPath error:Nil];
    for (NSString *versionId in list) {
        if (![self isVersionInstalled:versionId]) continue;
        [localVersionList addObject:@{
            @"id": versionId,
            @"type": @"custom"
        }];
    }
}

- (void)fetchRemoteVersionList {
    [(id)(self.buttonInstall ?: self.buttonInstallItem) setEnabled:NO];
    remoteVersionList = @[
        @{@"id": @"latest-release", @"type": @"release"},
        @{@"id": @"latest-snapshot", @"type": @"snapshot"}
    ].mutableCopy;

    AFHTTPSessionManager *manager = [AFHTTPSessionManager manager];
    [manager GET:@"https://piston-meta.mojang.com/mc/game/version_manifest_v2.json" parameters:nil headers:nil progress:^(NSProgress * _Nonnull progress) {
        self.progressViewMain.progress = progress.fractionCompleted;
    } success:^(NSURLSessionTask *task, NSDictionary *responseObject) {
        [remoteVersionList addObjectsFromArray:responseObject[@"versions"]];
        NSDebugLog(@"[VersionList] Got %d versions", remoteVersionList.count);
        setPrefObject(@"internal.latest_version", responseObject[@"latest"]);
        [(id)(self.buttonInstall ?: self.buttonInstallItem) setEnabled:YES];
    } failure:^(NSURLSessionTask *operation, NSError *error) {
        NSDebugLog(@"[VersionList] Warning: Unable to fetch version list: %@", error.localizedDescription);
        [(id)(self.buttonInstall ?: self.buttonInstallItem) setEnabled:YES];
    }];
}

// Invoked by: startup, instance change event
- (void)reloadProfileList {
    HanaSeedProfile(); // 하나: 설치 직후에도 '하나월드' 프로필이 골라져 있게
    // Reload local version list
    [self fetchLocalVersionList];
    // Reload launcher_profiles.json
    [PLProfiles updateCurrent];
    [self.versionPickerView reloadAllComponents];
    // Reload selected profile info
    self.profileSelectedAt = [PLProfiles.current.profiles.allKeys indexOfObject:PLProfiles.current.selectedProfileName];
    if (self.profileSelectedAt == -1) {
        // This instance has no profiles?
        return;
    }
    [self.versionPickerView selectRow:self.profileSelectedAt inComponent:0 animated:NO];
    [self pickerView:self.versionPickerView didSelectRow:self.profileSelectedAt inComponent:0];
}

#pragma mark - Options
- (void)enterCustomControls {
    CustomControlsViewController *vc = [[CustomControlsViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.setDefaultCtrl = ^(NSString *name){
        setPrefObject(@"control.default_ctrl", name);
    };
    vc.getDefaultCtrl = ^{
        return getPrefObject(@"control.default_ctrl");
    };
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)enterModInstaller {
    UIDocumentPickerViewController *documentPicker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[[UTType typeWithMIMEType:@"application/java-archive"]]
        asCopy:YES];
    documentPicker.delegate = self;
    documentPicker.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:documentPicker animated:YES completion:nil];
}

- (void)enterModInstallerWithPath:(NSString *)path hitEnterAfterWindowShown:(BOOL)hitEnter {
    JavaGUIViewController *vc = [[JavaGUIViewController alloc] init];
    vc.filepath = path;
    vc.hitEnterAfterWindowShown = hitEnter;
    if (!vc.requiredJavaVersion) {
        return;
    }
    [self invokeAfterJITEnabled:^{
        vc.modalPresentationStyle = UIModalPresentationFullScreen;
        NSLog(@"[ModInstaller] launching %@", vc.filepath);
        [self presentViewController:vc animated:YES completion:nil];
    }];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentAtURL:(NSURL *)url {
    [self enterModInstallerWithPath:url.path hitEnterAfterWindowShown:NO];
}

- (void)setInteractionEnabled:(BOOL)enabled forDownloading:(BOOL)downloading {
    self.versionTextField.alpha = enabled ? 1 : 0.2;
    self.versionTextField.enabled = enabled;
    self.progressViewMain.hidden = enabled;
    self.progressText.text = nil;
    if (downloading) {
        if(self.buttonInstall) {
            [self.buttonInstall setTitle:localize(enabled ? @"Play" : @"Details", nil) forState:UIControlStateNormal];
            self.buttonInstall.enabled = YES;
        } else {
            self.buttonInstallItem.title = localize(enabled ? @"Play" : @"Details", nil);
            self.buttonInstallItem.enabled = YES;
        }
    } else {
        self.buttonInstall.enabled = enabled;
        self.buttonInstallItem.enabled = enabled;
    }
    UIApplication.sharedApplication.idleTimerDisabled = !enabled;
}

- (void)launchMinecraft:(UIButton *)sender {
    if (!self.versionTextField.hasText) {
        [self.versionTextField becomeFirstResponder];
        return;
    }

    if (BaseAuthenticator.current == nil) {
        // Present the account selector if none selected
        UIViewController *view = [(UINavigationController *)self.splitViewController.viewControllers[0]
        viewControllers][0];
        [view performSelector:@selector(selectAccount:) withObject:sender];
        return;
    }

    // 하나: 게임이 '디스코드 안 이어짐'이라고 알려 준 계정이면 먼저 묻는다(안드로이드·PC 와 같은 규칙). 답한 뒤 다시 여기로 온다.
    NSString *hanaVersion = PLProfiles.current.profiles[self.versionTextField.text][@"lastVersionId"];
    if ([hanaVersion isEqualToString:HanaVersionId] && HanaDiscordBeforePlay(currentVC(), ^{ [self launchMinecraft:sender]; })) {
        return;
    }

    [self setInteractionEnabled:NO forDownloading:YES];

    NSString *versionId = PLProfiles.current.profiles[self.versionTextField.text][@"lastVersionId"];
    NSDictionary *object = [remoteVersionList filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"(id == %@)", versionId]].firstObject;
    if (!object) {
        object = @{
            @"id": versionId,
            @"type": @"custom"
        };
    }

    self.task = [MinecraftResourceDownloadTask new];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        __weak LauncherNavigationController *weakSelf = self;
        self.task.handleError = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf setInteractionEnabled:YES forDownloading:YES];
                weakSelf.task = nil;
                weakSelf.progressVC = nil;
            });
        };
        // 하나: 하나월드 프로필이면 실행 전에 서버 인증·모드팩 맞추기(안드로이드 하나 앱과 같은 순서)
        if ([versionId isEqualToString:HanaVersionId]) {
            NSString *failure = HanaPrepare(^(NSString *text, float fraction) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    weakSelf.progressText.text = text;
                    [weakSelf.progressViewMain setProgress:fraction animated:NO];
                });
            });
            if (failure) {
                showDialog(@"하나월드 준비 실패", failure);
                self.task.handleError();
                return;
            }
        }
        [self.task downloadVersion:object];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.progressViewMain.observedProgress = self.task.progress;
            [self.task.progress addObserver:self
                forKeyPath:@"fractionCompleted"
                options:NSKeyValueObservingOptionInitial
                context:ProgressObserverContext];
        });
    });
}

- (void)performInstallOrShowDetails:(id)sender {
    BOOL usesBarButtonItem = [sender isKindOfClass:UIBarButtonItem.class];
    if (self.task) {
        if (!self.progressVC) {
            UIViewController *vc = [[DownloadProgressViewController alloc] initWithTask:self.task];
            self.progressVC = [[UINavigationController alloc] initWithRootViewController:vc];
            self.progressVC.modalPresentationStyle = UIModalPresentationPopover;
        } else if (self.progressVC.popoverPresentationController._isDismissing) {
            // FIXME: stock bug? it crashes when users dismisses and presents this vc too fast
            // "UIPopoverPresentationController () should have a non-nil sourceView or barButtonItem set before the presentation occurs."
            return;
        }
        
        if (usesBarButtonItem) {
            self.progressVC.popoverPresentationController.barButtonItem = sender;
        } else {
            self.progressVC.popoverPresentationController.sourceView = sender;
        }
        [self presentViewController:self.progressVC animated:YES completion:nil];
    } else {
        if (usesBarButtonItem) {
            sender = ((UIBarButtonItem *)sender).buttonGlassView;
        }
        [self launchMinecraft:sender];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != ProgressObserverContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }

    // Calculate download speed and ETA
    static CGFloat lastMsTime;
    static NSUInteger lastSecTime, lastCompletedUnitCount;
    NSProgress *progress = self.task.textProgress;
    struct timeval tv;
    gettimeofday(&tv, NULL); 
    NSInteger completedUnitCount = self.task.progress.totalUnitCount * self.task.progress.fractionCompleted;
    progress.completedUnitCount = completedUnitCount;
    if (lastSecTime < tv.tv_sec) {
        CGFloat currentTime = tv.tv_sec + tv.tv_usec / 1000000.0;
        NSInteger throughput = (completedUnitCount - lastCompletedUnitCount) / (currentTime - lastMsTime);
        progress.throughput = @(throughput);
        progress.estimatedTimeRemaining = @((progress.totalUnitCount - completedUnitCount) / throughput);
        lastCompletedUnitCount = completedUnitCount;
        lastSecTime = tv.tv_sec;
        lastMsTime = currentTime;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        self.progressText.text = progress.localizedAdditionalDescription;

        if (!progress.finished) return;
        [self.progressVC dismissModalViewControllerAnimated:NO];

        self.progressViewMain.observedProgress = nil;
        if (self.task.metadata) {
            __block NSDictionary *metadata = self.task.metadata;
            [self invokeAfterJITEnabled:^{
                UIKit_launchMinecraftSurfaceVC(self.view.window, metadata);
            }];
        } else {
            [self reloadProfileList];
        }
        self.task = nil;
        [self setInteractionEnabled:YES forDownloading:YES];
    });
}

- (void)receiveNotification:(NSNotification *)notification {
    if (![notification.name isEqualToString:@"InstallModpack"]) {
        return;
    }
    [self setInteractionEnabled:NO forDownloading:YES];
    self.task = [MinecraftResourceDownloadTask new];
    NSDictionary *userInfo = notification.userInfo;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        __weak LauncherNavigationController *weakSelf = self;
        self.task.handleError = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf setInteractionEnabled:YES forDownloading:YES];
                weakSelf.task = nil;
                weakSelf.progressVC = nil;
            });
        };
        [self.task downloadModpackFromAPI:notification.object detail:userInfo[@"detail"] atIndex:[userInfo[@"index"] unsignedLongValue]];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.progressViewMain.observedProgress = self.task.progress;
            [self.task.progress addObserver:self
                forKeyPath:@"fractionCompleted"
                options:NSKeyValueObservingOptionInitial
                context:ProgressObserverContext];
        });
    });
}

// 앱 안 JIT 대기 창과 그 버튼
static __weak UIAlertController *hanaJITAlert;
static __weak UIAlertAction *hanaJITDetailAction, *hanaJITRetryAction;
static NSString *hanaJITDetail; // 영어 원문. 대기 창엔 안 보이고 '자세히'에서만 보인다
static NSInteger hanaJITResets; // 휴대폰이 연결을 끊은 횟수(연달아)

// 하나월드: 앱 안 JIT 를 켜고, 실패하면 쉬운 안내를 띄운 채 다시 시도한다(StikDebug 로 넘기지 않음).
// 도우미는 매번 em_proxy 를 열고 닫으며, 다음 시도는 앞 시도가 끝난 뒤에만 시작한다.
- (void)hanaTryJIT:(NSString *)script {
    __weak typeof(self) weakSelf = self;
    [HanaBuiltInJIT enableForPID:getpid() scriptBase64:script completion:^(BOOL ok, NSString *message) {
        if (ok || isJITEnabled(false)) return;
        message = message ?: @"";
        BOOL tunnel = HanaBuiltInJIT.tunnelUp, wifi = HanaBuiltInJIT.wifiUp;
        hanaJITDetail = [NSString stringWithFormat:@"%@\n\nHanaWorldJIT: %@ · Wi-Fi: %@", message, tunnel ? @"on" : @"off", wifi ? @"on" : @"off"];
        // 터널이 꺼졌거나 데이터만 켜졌으면 휴대폰이 받아 주지 않는다(12-15 실기기: 셀룰러는 거절·시간 초과). 원인부터 보이고 켜지면 이어서.
        if (!tunnel || !wifi) {
            hanaJITResets = 0;
            hanaJITAlert.message = !tunnel
                ? @"WireGuard 앱에서 HanaWorldJIT 를 켜 주세요.\n\n켜면 저절로 이어서 연결해요."
                : @"와이파이에 연결해 주세요.\n\n빠른 실행(JIT)은 휴대폰이 와이파이에서만 받아 줘요. 연결되면 저절로 이어서 켜요.\n(게임이 켜진 뒤에는 데이터로 해도 돼요.)";
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (!isJITEnabled(false)) [weakSelf hanaTryJIT:script];
            });
            return;
        }
        hanaJITDetailAction.enabled = message.length > 0;
        // RSD 터널을 맺다가 휴대폰이 끊음(ECONNRESET, 12-15 실기기). 유력한 원인: 짝 확인이 거절되면 idevice 가 PIN 없이
        // 새 짝 맺기로 넘어가고 휴대폰이 끊는다. 그래서 처음 끊기면 짝만 따로 확인해(HanaRefresh checkPairing) 거절이면
        // 바로 멈춘다. 거절이 아닌데 3번 이어지면 자동 시도를 멈추고 할 일을 보인다.
        BOOL reset = [message containsString:@"ConnectionReset"] || [message containsString:@"Connection reset"]
            || [message containsString:@"Broken pipe"];
        hanaJITResets = reset ? hanaJITResets + 1 : 0;
        if (reset && hanaJITResets == 1) {
            hanaJITAlert.message = @"연결 정보를 확인하고 있어요.";
            [HanaRefresh checkPairing:^(NSString *res) {
                if (isJITEnabled(false)) return;
                if (res) hanaJITDetail = [NSString stringWithFormat:@"%@\n\n짝 확인: %@", hanaJITDetail, res];
                if ([res hasPrefix:@"reject"]) {
                    hanaJITAlert.message = @"이 휴대폰과 맺은 빠른 실행(JIT) 연결 정보가 맞지 않아요.\n\n'자세히'를 눌러 복사한 내용을 운영진에게 보내 주세요.";
                    hanaJITRetryAction.enabled = YES;
                    return;
                }
                BOOL fine = [res isEqualToString:@"ok"]; // 짝은 맞음: 잠깐 끊긴 것이니 바로 다시
                hanaJITAlert.message = fine ? @"다시 연결하는 중이에요." : @"휴대폰이 빠른 실행(JIT) 연결을 끊었어요.\n\n잠시 뒤 다시 연결해요.";
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((fine ? 1 : 3) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (!isJITEnabled(false)) [weakSelf hanaTryJIT:script];
                });
            }];
            return;
        }
        NSTimeInterval wait = 3;
        BOOL stop = NO;
        NSString *text;
        if ([message containsString:@"10.7.0.1"] || [message containsString:@"Timed out"]) {
            // 10.7.0.1 연결 시간 초과 = 터널이 답하지 않음(12-13·12-14 실기기)
            text = @"빠른 실행(JIT) 연결이 막혔어요.\n\nWireGuard 에서 HanaWorldJIT 가 켜져 있는지 봐 주세요.\n\n저절로 다시 연결해요.";
        } else if (reset && hanaJITResets >= 3) {
            stop = YES;
            text = @"빠른 실행(JIT) 연결이 자꾸 끊겨요.\n\n1. WireGuard 에서 HanaWorldJIT 를 껐다가 다시 켜 주세요.\n2. '다시 시도'를 눌러 주세요.\n\n그래도 안 되면 '자세히'를 눌러 복사한 내용을 운영진에게 보내 주세요.";
        } else if (reset) {
            wait = 3 * hanaJITResets; // 두 번째는 6초 (첫 번째는 위 짝 확인 뒤)
            text = @"휴대폰이 빠른 실행(JIT) 연결을 끊었어요.\n\n잠시 뒤 다시 연결해요.";
        } else if ([message containsString:@"Pairing file"] || [message containsString:@"페어링 파일"]) {
            stop = YES;
            text = @"빠른 실행(JIT) 연결 파일을 읽지 못했어요.\n\n'자세히'를 눌러 복사한 내용을 운영진에게 보내 주세요.";
        } else if ([message containsString:@"Developer Disk Image"]) {
            text = @"빠른 실행(JIT)에 필요한 파일을 받지 못했어요.\n\n와이파이나 데이터가 켜져 있는지 봐 주세요. 잠시 뒤 다시 받아요.";
        } else if ([message rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange(0xAC00, 0xD7A4 - 0xAC00)]].location != NSNotFound) {
            // 도우미가 보낸 한국어 이유. 뒤에 붙은 영어 설명(": ...")은 '자세히'로만
            text = [NSString stringWithFormat:@"%@\n\n잠시 뒤 다시 시도해요.", [message componentsSeparatedByString:@": "].firstObject];
        } else {
            text = @"빠른 실행(JIT)을 켜지 못했어요.\n\n잠시 뒤 다시 시도해요.";
        }
        hanaJITAlert.message = text;
        if (stop) {
            hanaJITRetryAction.enabled = YES;
            return;
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!isJITEnabled(false)) [weakSelf hanaTryJIT:script];
        });
    }];
}

// 대기 창을 다시 띄운다(버튼을 누르면 UIAlertController 가 저절로 닫히므로)
- (void)hanaShowJITAlert:(UIAlertController *)alert {
    if (alert && !alert.presentingViewController && !self.presentedViewController && !isJITEnabled(false))
        [self presentViewController:alert animated:YES completion:nil];
}

// '자세히'(영어 원문 보기·복사)와 '다시 시도'(자동 시도를 멈췄을 때만 켜짐)
- (void)hanaAddJITActions:(UIAlertController *)alert script:(NSString *)script {
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *detail = [UIAlertAction actionWithTitle:@"자세히" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController *d = [UIAlertController alertControllerWithTitle:@"자세히" message:hanaJITDetail preferredStyle:UIAlertControllerStyleAlert];
            [d addAction:[UIAlertAction actionWithTitle:@"복사" style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
                UIPasteboard.generalPasteboard.string = hanaJITDetail;
                dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf hanaShowJITAlert:weakAlert]; });
            }]];
            [d addAction:[UIAlertAction actionWithTitle:@"돌아가기" style:UIAlertActionStyleCancel handler:^(UIAlertAction *b) {
                dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf hanaShowJITAlert:weakAlert]; });
            }]];
            if (!isJITEnabled(false)) [weakSelf presentViewController:d animated:YES completion:nil];
        });
    }];
    UIAlertAction *retry = [UIAlertAction actionWithTitle:@"다시 시도" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        a.enabled = NO;
        hanaJITResets = 0;
        weakAlert.message = @"다시 연결하는 중이에요.";
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf hanaShowJITAlert:weakAlert];
            [weakSelf hanaTryJIT:script];
        });
    }];
    detail.enabled = retry.enabled = NO;
    [alert addAction:detail];
    [alert addAction:retry];
    hanaJITDetailAction = detail;
    hanaJITRetryAction = retry;
}

- (void)invokeAfterJITEnabled:(void(^)(void))handler {
    localVersionList = remoteVersionList = nil;
    BOOL hasTrollStoreJIT = getEntitlementValue(@"jb.pmap_cs.custom_trust");
    BOOL isLiveContainer = getenv("LC_HOME_PATH") != NULL;
    NSString *hanaWhy = nil; // 앱 안 JIT 를 못 쓰는 이유(있으면 대기 창에 보임)
    NSString *hanaScript = nil; // 앱 안 JIT 로 켤 때만 있음

    if (isJITEnabled(false)) {
        [ALTServerManager.sharedManager stopDiscovering];
        handler();
        return;
    } else if (hasTrollStoreJIT) {
        NSURL *jitURL = [NSURL URLWithString:[NSString stringWithFormat:@"apple-magnifier://enable-jit?bundle-id=%@", NSBundle.mainBundle.bundleIdentifier]];
        [UIApplication.sharedApplication openURL:jitURL options:@{} completionHandler:nil];
        // Do not return, wait for TrollStore to enable JIT and jump back
    } else if (getPrefBool(@"debug.debug_skip_wait_jit")) {
        NSLog(@"Debug option skipped waiting for JIT. Java might not work.");
        handler();
        return;
    } else if (@available(iOS 17.4, *)) {
        // 하나월드: 앱 안 JIT 는 WireGuard 터널이 있어야 한다. 꺼져 있으면 먼저 켜게 하고 다시 온다.
        __weak typeof(self) weakSelf = self;
        if ([HanaBuiltInJIT askTunnelFrom:self retry:^{ [weakSelf invokeAfterJITEnabled:handler]; }]) return;
        NSString *scriptDataString = @"";
        NSString *scriptBase64 = @"";
        if(DeviceHasJITFlags(JIT_FLAG_FORCE_MIRRORED | JIT_FLAG_HAS_TXM)) {
            NSData *scriptData = [NSData dataWithContentsOfFile:[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"UniversalJIT26.js"]];
            scriptBase64 = [scriptData base64EncodedStringWithOptions:0];
            scriptDataString = [@"&script-data=" stringByAppendingString:scriptBase64];
        }
        NSURL *stikURL = [NSURL URLWithString:[NSString stringWithFormat:@"stikjit://enable-jit?bundle-id=%@&pid=%d%@", NSBundle.mainBundle.bundleIdentifier, getpid(), scriptDataString]];
        // 하나월드: 앱 안 JIT 가 되는 기기면 앱 안에서만 켠다. 도우미·페어링 파일이 없으면 그 이유를 대기 창에 보인다.
        // 앱 안 JIT 를 못 쓰는 기기(스크립트 없음)만 StikDebug 로 넘긴다.
        if (scriptBase64.length) {
            hanaWhy = HanaBuiltInJIT.unavailableReason;
            if (!hanaWhy) hanaScript = scriptBase64;
        } else {
            [UIApplication.sharedApplication openURL:stikURL options:@{} completionHandler:nil];
        }
    } else {
        // Assuming 16.7-17.3.1. SideStore still lacks this URL scheme at the time of writing, so it only jumps to SideStore.
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:[NSString stringWithFormat:@"sidestore://sidejit-enable?pid=%d", getpid()]] options:@{} completionHandler:nil];
    }

    self.progressText.text = localize(@"launcher.wait_jit.title", nil);

    UIAlertController* alert = hanaJITAlert = [UIAlertController alertControllerWithTitle:localize(@"launcher.wait_jit.title", nil)
        message:hanaWhy ?: (hasTrollStoreJIT ? localize(@"launcher.wait_jit_trollstore.message", nil) : localize(@"launcher.wait_jit.message", nil))
        preferredStyle:UIAlertControllerStyleAlert];
    if (hanaScript) {
        hanaJITResets = 0;
        hanaJITDetail = nil;
        [self hanaAddJITActions:alert script:hanaScript];
    }
/* TODO:
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:localize(@"Cancel", nil) style:UIAlertActionStyleCancel handler:^{
        
    }];
    [alert addAction:cancel];
*/
    [self presentViewController:alert animated:YES completion:nil];
    if (hanaScript) [self hanaTryJIT:hanaScript]; // 창을 띄운 뒤에 시작해야 첫 실패 안내가 창에 들어간다

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        while (!isJITEnabled(false)) {
            // Perform check for every 200ms
            usleep(1000*200);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            // '자세히' 창이 떠 있거나 대기 창이 잠깐 내려가 있을 수도 있다
            UIViewController *shown = alert.presentingViewController ? alert : self.presentedViewController;
            if (shown) [shown dismissViewControllerAnimated:YES completion:handler];
            else handler();
        });
    });
}

#pragma mark - UIPopoverPresentationControllerDelegate
- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller traitCollection:(UITraitCollection *)traitCollection {
    return UIModalPresentationNone;
}

#pragma mark - UIPickerView stuff
- (void)pickerView:(PLPickerView *)pickerView didSelectRow:(NSInteger)row inComponent:(NSInteger)component {
    self.profileSelectedAt = row;
    //((UIImageView *)self.versionTextField.leftView).image = [pickerView imageAtRow:row column:component];
    ((UIImageView *)self.versionTextField.leftView).image = [pickerView imageAtRow:row column:component];
    self.versionTextField.text = [self pickerView:pickerView titleForRow:row forComponent:component];
    PLProfiles.current.selectedProfileName = self.versionTextField.text;
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView *)pickerView {
    return 1;
}

- (NSInteger)pickerView:(UIPickerView *)pickerView numberOfRowsInComponent:(NSInteger)component {
    return PLProfiles.current.profiles.count;
}

- (NSString *)pickerView:(UIPickerView *)pickerView titleForRow:(NSInteger)row forComponent:(NSInteger)component {
    return PLProfiles.current.profiles.allValues[row][@"name"];
}

- (void)pickerView:(UIPickerView *)pickerView enumerateImageView:(UIImageView *)imageView forRow:(NSInteger)row forComponent:(NSInteger)component {
    UIImage *fallbackImage = [[UIImage imageNamed:@"DefaultProfile"] _imageWithSize:CGSizeMake(40, 40)];
    NSString *urlString = PLProfiles.current.profiles.allValues[row][@"icon"];
    [imageView setImageWithURL:[NSURL URLWithString:urlString] placeholderImage:fallbackImage];
}

- (void)versionClosePicker {
    [self.versionTextField endEditing:YES];
    [self pickerView:self.versionPickerView didSelectRow:[self.versionPickerView selectedRowInComponent:0] inComponent:0];
}

#pragma mark - View controller UI mode

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [sidebarViewController updateAccountInfo];
    if (self.globalToolbarItems) {
        if (!self.viewControllers.firstObject.toolbarItems) {
            self.viewControllers.firstObject.toolbarItems = self.globalToolbarItems;
        }
        // resize textFieldContainer to fit, need dispatch queue or it freezes for some reason...
        dispatch_async(dispatch_get_main_queue(), ^{
            self.versionTextField.superview.frame = CGRectMake(0, 0, MIN(self.view.frame.size.width,self.view.frame.size.height)*0.8 - 40, 36);
        });
    }
}

@end
