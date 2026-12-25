#import <UIKit/UIKit.h>

// 하나월드 첫 화면 — 안드로이드 하나 앱 MainMenuFragment 가로 배치와 같은 색·문구·자리.
// 원래 Amethyst 화면(split) 위에 덮고, 시작·계정·준비 상태는 원래 화면 것을 그대로 쓴다.
#define HanaHomeTag 0x484e
void HanaHomeAttach(UISplitViewController *split);

// 게임 준비 실패 창: 이유 + 다시 시도 · 새로 받기(홈페이지) · 닫기. 메인 스레드에서 부른다.
void HanaShowPrepareFailure(NSString *reason, void (^retry)(void));
