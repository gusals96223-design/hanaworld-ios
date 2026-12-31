#import <Foundation/Foundation.h>

// 하나월드 접속 준비(안드로이드 하나 앱 HanaInstaller.prepare 와 같은 규약).
extern NSString *const HanaVersionId;

// 지금 프로필의 게임 폴더(AME_HOME/instances/<인스턴스>/<gameDir>).
NSString *HanaGameDirectory(void);

// 하나월드 프로필·Fabric 버전 파일이 없으면 만든다(설치 직후 바로 '하나월드'가 보이게). 메인 스레드에서 불러도 됨.
void HanaSeedProfile(void);

// 백그라운드 스레드에서 부른다. 성공하면 nil, 실패하면 유저에게 보여 줄 한국어 문장.
NSString *HanaPrepare(void (^progress)(NSString *text, float fraction));

// 게임이 도는 중에 유저가 껐거나(quit) 앱을 뒤로 보냈다(background)고 게임 폴더에 남긴다. nil 이면 지운다(다시 앞으로 옴).
// 코어 LastEnd 가 다음에 켤 때 읽어, 꺼진 것(gone)과 유저가 끈 것을 가른다.
void HanaMarkEnd(NSString *why);
