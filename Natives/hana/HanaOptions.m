#import "HanaOptions.h"

static NSMutableDictionary<NSString *, NSString *> *parse(NSString *text, NSMutableArray<NSString *> *keys) {
    NSMutableDictionary<NSString *, NSString *> *o = [NSMutableDictionary dictionary];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound || colon.location == 0) continue;
        NSString *k = [line substringToIndex:colon.location];
        if (!o[k]) [keys addObject:k];
        o[k] = [line substringFromIndex:colon.location + 1];
    }
    return o;
}

static NSString *join(NSDictionary<NSString *, NSString *> *o, NSArray<NSString *> *keys) {
    NSMutableString *out = [NSMutableString string];
    for (NSString *k in keys) [out appendFormat:@"%@:%@\n", k, o[k]];
    return out;
}

NSString *HanaMergeOptions(NSString *saved, int distance, int fps, NSString *server, NSString *packs, BOOL reset) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *o = parse(saved ?: @"", keys);
    void (^put)(NSString *, NSString *) = ^(NSString *k, NSString *v) {
        if (!o[k]) [keys addObject:k];
        o[k] = v;
    };
    NSArray<NSString *> *tuning = @[@"renderDistance", @(distance).stringValue, @"maxFps", @(fps).stringValue, @"simulationDistance", @"5", @"graphicsMode", @"0",
        @"entityShadows", @"false", @"renderClouds", @"\"false\"", @"particles", @"2", @"ao", @"false", @"mipmapLevels", @"0",
        @"lang", @"ko_kr", @"entityDistanceScaling", @"0.5", @"biomeBlendRadius", @"0",
        @"resourcePacks", packs, @"incompatibleResourcePacks", @"[]",
        @"onboardAccessibility", @"false", @"skipMultiplayerWarning", @"true", @"tutorialStep", @"none", @"narrator", @"0"];
    for (NSUInteger i = 0; i < tuning.count; i += 2) if (reset || !o[tuning[i]]) put(tuning[i], tuning[i + 1]);

    put(@"guiScale", @"0");
    put(@"key_key.cobblemon.upshiftparty", @"key.keyboard.up");
    put(@"key_key.cobblemon.downshiftparty", @"key.keyboard.down");
    put(@"key_key.cobblemon.throwpartypokemon", @"key.keyboard.r");
    put(@"key_key.chat", @"key.keyboard.enter");
    NSArray<NSString *> *touch = @[@"move1", @"move2", @"move3", @"move4", @"attack", @"block", @"dodge", @"lock"];
    for (NSUInteger i = 0; i < touch.count; i++)
        put([@"key_key.hanarealtime.touch_" stringByAppendingString:touch[i]], [NSString stringWithFormat:@"key.keyboard.f%lu", (unsigned long)(13 + i)]);
    put(@"lastServer", server);
    // version 줄이 없으면 게임이 아주 옛 파일로 보고 전부 버린다 → 영어 첫 화면 + 창 크기 854x480 이라 터치 자리가 3배 밀림(12-31 실기기 확인)
    if (!o[@"version"]) { [keys insertObject:@"version" atIndex:0]; o[@"version"] = @"3955"; }
    return join(o, keys);
}

NSString *HanaLowerDefaults(NSString *text, int distance) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *o = parse(text ?: @"", keys);
    // 이름, 게임 1.21.1 기본값, 낮춘 값. 마지막 줄은 대화 '숨김' → '표시': 숨김이면 서버가 명령까지 버려 스폰·탐험이 안 된다(터치가 밀리던 판에서 잘못 눌린 폰, 12-31)
    NSArray<NSArray<NSString *> *> *moves = @[@[@"renderDistance", @"12", @(distance).stringValue], @[@"simulationDistance", @"12", @"5"],
        @[@"graphicsMode", @"1", @"0"], @[@"entityShadows", @"true", @"false"], @[@"renderClouds", @"\"true\"", @"\"false\""],
        @[@"particles", @"0", @"2"], @[@"ao", @"true", @"false"], @[@"mipmapLevels", @"4", @"0"],
        @[@"entityDistanceScaling", @"1.0", @"0.5"], @[@"biomeBlendRadius", @"2", @"0"],
        @[@"chatVisibility", @"2", @"0"]];
    for (NSArray<NSString *> *m in moves) if ([o[m[0]] isEqualToString:m[1]]) o[m[0]] = m[2];
    return join(o, keys);
}
