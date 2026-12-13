#import <UIKit/UIKit.h>

// 디스코드 계정 잇기 — 안드로이드 하나 앱 HanaDiscord·MainMenuFragment(PC 접속기 안 C)와 같은 앱 id·돌아올 주소·안내 규칙.
// [게임 시작] 앞에 부른다. 안내 창을 띄웠으면 YES 를 돌려주고, 유저가 답한 뒤 start 를 한 번 부른다(그때는 다시 묻지 않음).
// 받은 토큰은 메모리와 이 프로세스의 환경 변수 HANA_DISCORD_LINK 에만 둔다(iOS 는 게임이 같은 프로세스라 파일이 필요 없다).
BOOL HanaDiscordBeforePlay(UIViewController *host, void (^start)(void));
