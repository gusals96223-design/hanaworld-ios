#import "HanaHudTouch.h"
#import "HanaPrepare.h"
#include "../glfw_keycodes.h"
#include "../utils.h"

#define HANA_ZONE_FIRST 1000
#define HANA_HOLD_FIRST 2000

static NSString *cachedJson;
static NSDate *cachedStamp;
static unsigned long long cachedSize;

// 파일이 바뀔 때만 다시 읽는다(코어는 화면 크기·보임이 바뀔 때만 쓴다). 64KB 넘거나 못 읽으면 구역 없음.
static NSString *zonesJson(void) {
    NSString *path = [HanaGameDirectory() stringByAppendingPathComponent:@"hana/mobile-touch.json"];
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (!attrs) return nil;
    if (![attrs.fileModificationDate isEqual:cachedStamp] || attrs.fileSize != cachedSize) {
        cachedStamp = attrs.fileModificationDate;
        cachedSize = attrs.fileSize;
        NSData *data = cachedSize > 65536 ? nil : [NSData dataWithContentsOfFile:path];
        cachedJson = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    }
    return cachedJson;
}

// HanaTouchZones.code: 구역 안이면 ZONE_FIRST/HOLD_FIRST + 키. 모르는 모양 · 터치 전용 키(F13~F25) 밖은 버린다.
static NSRegularExpression *zoneRegex(void) {
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:
            @"\\{\"x\":([0-9.]+),\"y\":([0-9.]+),\"w\":([0-9.]+),\"h\":([0-9.]+),\"key\":(\\d{1,3})(,\"hold\":true)?\\}" options:0 error:nil];
    });
    return re;
}

static int zoneCode(NSString *json, double fx, double fy) {
    if (![json hasPrefix:@"{\"v\":1,"]) return 0;
    NSRegularExpression *re = zoneRegex();
    __block int code = 0;
    [re enumerateMatchesInString:json options:0 range:NSMakeRange(0, json.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        double v[4];
        for (int i = 0; i < 4; i++) v[i] = [json substringWithRange:[m rangeAtIndex:i + 1]].doubleValue;
        int key = [json substringWithRange:[m rangeAtIndex:5]].intValue;
        if (key < GLFW_KEY_F13 || key > GLFW_KEY_F25) return;   // 게임 폴더를 쓸 수 있는 모드가 아무 키나 누르게 못 하게(안드로이드 11-20 보안 재검토와 같음)
        if (fx >= v[0] && fx < v[0] + v[2] && fy >= v[1] && fy < v[1] + v[3]) {
            code = ([m rangeAtIndex:6].location != NSNotFound ? HANA_HOLD_FIRST : HANA_ZONE_FIRST) + key;
            *stop = YES;
        }
    }];
    return code;
}

NSArray<NSValue *> *HanaTabPagerRects(void) {
    NSMutableArray<NSValue *> *rects = [NSMutableArray new];
    NSString *json = zonesJson();
    if (![json hasPrefix:@"{\"v\":1,"]) return rects;
    [zoneRegex() enumerateMatchesInString:json options:0 range:NSMakeRange(0, json.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        int key = [json substringWithRange:[m rangeAtIndex:5]].intValue;
        if (key != GLFW_KEY_F24 && key != GLFW_KEY_F25) return;
        double v[4];
        for (int i = 0; i < 4; i++) v[i] = [json substringWithRange:[m rangeAtIndex:i + 1]].doubleValue;
        [rects addObject:[NSValue valueWithCGRect:CGRectMake(v[0], v[1], v[2], v[3])]];
    }];
    return rects;
}

int HanaHudTouchHit(CGFloat fx, CGFloat fy) {
    NSString *json = zonesJson();
    if (!json || guiScale <= 0 || windowWidth <= 0 || windowHeight <= 0) return 0;   // 하나 코어가 아니면(구역 파일 없음) 원래 터치 그대로
    // HanaHudHitTest.hitGui 의 핫바(HanaDock): 가운데 198 × 아래에서 28~4, GUI 단위
    int width = (int)ceil(windowWidth / (double)guiScale), height = (int)ceil(windowHeight / (double)guiScale);
    double x = fx * width, y = fy * height, left = width / 2 - 99;
    if (x >= left && x < left + 198 && y >= height - 28 && y < height - 4) return MIN(8, (int)((x - left) / 22)) + 1;
    return zoneCode(json, fx, fy);
}

void HanaHudTouchSend(int code, BOOL down) {
    if (code > 0 && code < 10) {
        if (down) { CallbackBridge_nativeSendKey(GLFW_KEY_0 + code, 0, 1, 0); CallbackBridge_nativeSendKey(GLFW_KEY_0 + code, 0, 0, 0); }
    } else if (code >= HANA_HOLD_FIRST) {
        CallbackBridge_nativeSendKey(code - HANA_HOLD_FIRST, 0, down ? 1 : 0, 0);
    } else if (code >= HANA_ZONE_FIRST && !down) {
        CallbackBridge_nativeSendKey(code - HANA_ZONE_FIRST, 0, 1, 0);
        CallbackBridge_nativeSendKey(code - HANA_ZONE_FIRST, 0, 0, 0);
    }
}

NSString *HanaScreenKind(void) {
    static NSDate *since, *stamp;
    static NSString *kind = @"";
    if (!since) since = [NSDate dateWithTimeIntervalSinceNow:-1];
    NSString *path = [HanaGameDirectory() stringByAppendingPathComponent:@"hana/mobile-screen.txt"];
    NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
    if (!date || [date compare:since] == NSOrderedAscending) return @"";
    if (![date isEqual:stamp]) {
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (!text) return kind;   // 바꿔치기하는 순간이면 다음 차례에 다시
        stamp = date;
        kind = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    return kind;
}

NSString *HanaImeSignal(void) {
    static NSDate *since, *stamp;
    if (!since) since = [NSDate dateWithTimeIntervalSinceNow:-1];
    NSString *path = [HanaGameDirectory() stringByAppendingPathComponent:@"hana/mobile-ime.txt"];
    NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileModificationDate;
    if (!date || [date compare:since] == NSOrderedAscending || [date isEqual:stamp]) return nil;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text) return nil;   // 바꿔치기하는 순간이면 다음 차례에 다시
    stamp = date;
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

BOOL HanaScreenHidesControls(NSString *kind) {
    return [kind isEqualToString:@"battle"] || [kind isEqualToString:@"loading"] || [kind isEqualToString:@"menu"];
}
