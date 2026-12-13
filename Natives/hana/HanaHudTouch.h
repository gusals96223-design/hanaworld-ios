#import <UIKit/UIKit.h>

// 게임 중(잡힘) 하나 HUD 누르기 — 안드로이드 하나 앱 HanaHudHitTest · HanaTouchZones · HanaHudTapRouter 와 같은 규약.
// fx, fy = 게임 화면 비율(0~1). 반환: 0 = HUD 밖, 1~9 = 하나 핫바 칸, 1000+키 = 톡 누르는 구역, 2000+키 = 누르는 동안 눌림 구역.
// 구역은 코어(HanaCoreClient MobileHud)가 <게임 폴더>/hana/mobile-touch.json 에 적어 준다(+ 단추 · 레이드 참가/거절 · 실시간 전투).
int HanaHudTouchHit(CGFloat fx, CGFloat fy);

// 누를 때(down=YES) · 뗄 때(down=NO) 부른다. 핫바 · 누르는 동안 구역은 누르는 순간, 톡 구역은 뗄 때 키를 보낸다.
void HanaHudTouchSend(int code, BOOL down);

// 지금 화면 종류 — 코어(MobileHud.screenKind)가 <게임 폴더>/hana/mobile-screen.txt 에 적는 한 단어(game · battle · loading · menu · hana · screen).
// 이번 실행에서 처음 부른 뒤에 쓰인 것만 믿는다(지난 실행에 남은 값으로 단추가 숨은 채 시작하지 않게). 없으면 "".
NSString *HanaScreenKind(void);

// 코어(MobileIme)가 <게임 폴더>/hana/mobile-ime.txt 에 적는 키보드 신호 — "1 <누른 횟수> [칸 아래 끝]" = 손가락으로 누른 입력 칸에 초점, "0" = 없음.
// 이번 실행에서 바뀐 때만 내용을 주고, 그 밖에는 nil(안드로이드 HanaScreenState.Watch 와 같은 규칙).
NSString *HanaImeSignal(void);

// 안드로이드 HanaScreenState.hidesControls 와 같은 규칙: 대전 · 로딩 · + 메뉴/폰 채팅 판이면 터치 단추를 전부 숨긴다.
BOOL HanaScreenHidesControls(NSString *kind);

// 접속자 명단(코어 HanaTab)의 [이전] [다음] 구역(게임 화면 비율 0~1). 명단이 안 떠 있거나 쪽이 하나면 빈 배열.
NSArray<NSValue *> *HanaTabPagerRects(void);
