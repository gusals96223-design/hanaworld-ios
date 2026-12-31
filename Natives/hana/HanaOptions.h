#import <Foundation/Foundation.h>

// options.txt 합치기. 안드로이드 HanaHudDefaults.options 와 같은 규칙이고, tests/options-cases.json(두 저장소에 같은 파일)으로 맞는지 본다.
// 단추가 보내는 키 · GUI 배율 · 서버 주소는 매번 맞추고, 맞춤값(시야 등)은 reset 이거나 줄이 없을 때만 넣는다.
NSString *HanaMergeOptions(NSString *saved, int distance, int fps, NSString *server, NSString *packs, BOOL reset);

// 게임 기본값 그대로인 맞춤값만 낮춘다. 유저가 바꾼 값과 언어 · 초당 장수는 그대로 둔다.
NSString *HanaLowerDefaults(NSString *text, int distance);
