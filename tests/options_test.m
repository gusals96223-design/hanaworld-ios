// tests/run.sh 가 맥에서 돌린다. options-cases.json 은 안드로이드 저장소 tests/ 와 같은 파일.
#import "../Natives/hana/HanaOptions.h"

static int failed;
static void check(BOOL ok, NSString *what) {
    printf("%s %s\n", ok ? "PASS" : "FAIL", what.UTF8String);
    if (!ok) failed++;
}
static BOOL has(NSString *text, NSString *line) {
    return [[text componentsSeparatedByString:@"\n"] containsObject:line];
}

int main(int argc, char **argv) { @autoreleasepool {
    NSDictionary *file = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[1])] options:0 error:nil];
    NSArray *cases = file[@"cases"];
    check(cases.count >= 4, @"공통 입력을 읽음");
    for (NSDictionary *c in cases) {
        NSString *out = HanaMergeOptions(c[@"saved"], [c[@"distance"] intValue], [c[@"fps"] intValue], file[@"server"], @"[\"vanilla\"]", [c[@"reset"] boolValue]);
        for (NSString *k in c[@"expect"]) {
            NSString *line = [NSString stringWithFormat:@"%@:%@", k, c[@"expect"][k]];
            check(has(out, line), [NSString stringWithFormat:@"%@ / %@", c[@"name"], line]);
        }
        check([HanaMergeOptions(out, 5, 60, file[@"server"], @"[]", NO) isEqualToString:out], @"두 번 돌려도 같음");
    }
    // version 줄이 맨 앞에 없으면 게임이 설정을 전부 버린다(12-31)
    check([HanaMergeOptions(@"fov:0.0\n", 5, 60, @"h", @"[]", NO) hasPrefix:@"version:3955\n"], @"version 줄이 맨 앞");
    // 설정이 버려졌던 폰: 기본값 그대로인 줄만 낮추고, 유저가 고른 값 · 언어 · 장수는 둔다
    NSString *low = HanaLowerDefaults(@"version:3955\nrenderDistance:12\nparticles:0\nao:true\nbiomeBlendRadius:4\nmaxFps:120\nlang:ko_kr\n", 5);
    for (NSString *line in @[@"renderDistance:5", @"particles:2", @"ao:false", @"biomeBlendRadius:4", @"maxFps:120", @"lang:ko_kr"])
        check(has(low, line), [@"기본값 낮추기 / " stringByAppendingString:line]);
    check(has(HanaLowerDefaults(@"renderDistance:8\n", 5), @"renderDistance:8"), @"유저가 고른 시야는 둔다");
    check(has(HanaLowerDefaults(@"chatVisibility:2\n", 5), @"chatVisibility:0"), @"대화 숨김을 되돌림");
    check(HanaLowerDefaults(nil, 5).length == 0, @"파일이 없는 새 폰");
    printf("%s\n", failed ? "실패" : "모두 통과");
    return failed ? 1 : 0;
} }
