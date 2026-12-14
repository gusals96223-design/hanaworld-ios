#import "TrackedTextField.h"
#import "ios_uikit_bridge.h"
#import "utils.h"
#include "glfw_keycodes.h"

extern bool isUseStackQueueCall;

// 하나(12-14, 안드로이드 HanaTyping.mirror 와 같은 방식): 키보드가 칸을 바꿀 때마다 게임 채팅 칸을 이 칸 글(앞 빈칸 뺌)과 똑같이 맞춘다.
// 키보드 신호(표시 글·자동 완성·삽입)대로 옮기면 한글 키보드가 낱자만 남겼다(사용자 사진 "ㅇㅇㅇㅇㄴㄴㄴ"). 게임 칸 커서는 늘 끝이라
// 칸 안 커서 옮기기(스페이스 꾹 누르기)는 게임에 화살표로 보내지 않는다 — 가운데를 고쳐도 끝에서 지우고 다시 쳐서 맞춘다.
@interface TrackedTextField()
@property(nonatomic) NSMutableString *sent;   // 지금까지 게임 칸에 옮긴 글
@end

@implementation TrackedTextField

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.sent = [NSMutableString string];
    [self addTarget:self action:@selector(hanaMirror) forControlEvents:UIControlEventEditingChanged];
    return self;
}

- (void)sendMultiBackspaces:(int)times {
    for (int i = 0; i < times; i++) {
        self.sendKey(GLFW_KEY_BACKSPACE, 0, 1, 0);
        self.sendKey(GLFW_KEY_BACKSPACE, 0, 0, 0);
    }
}

- (void)sendText:(NSString *)text {
    for (int i = 0; i < text.length; i++) {
        // Directly convert unichar to jchar since both are in UTF-16 encoding.
        unichar theChar = [text characterAtIndex:i];
        if (isUseStackQueueCall && self.sendCharMods != nil) {
            self.sendCharMods(theChar, 0);
        } else {
            self.sendChar(theChar);
        }
    }
}

// 여러 길에서 불려도 결과가 같다(이미 맞으면 아무것도 안 보냄)
- (void)hanaMirror {
    NSString *field = self.text ?: @"";
    NSUInteger lead = 0;
    while (lead < field.length && [field characterAtIndex:lead] == ' ') lead++;
    NSString *want = [field substringFromIndex:lead];
    NSUInteger p = 0, n = MIN(self.sent.length, want.length);
    while (p < n && [self.sent characterAtIndex:p] == [want characterAtIndex:p]) p++;
    if (p > 0 && CFStringIsSurrogateHighCharacter([want characterAtIndex:p - 1])) p--;
    int erase = 0;   // 코드 포인트 수(게임 지우기는 이모지 한 개를 한 번에 지움)
    for (NSUInteger i = p; i < self.sent.length; i++)
        if (!CFStringIsSurrogateLowCharacter([self.sent characterAtIndex:i])) erase++;
    if (erase == 0 && p == want.length) return;
    [self sendMultiBackspaces:erase];
    [self sendText:[want substringFromIndex:p]];
    [self.sent setString:want];
}

- (void)paste:(id)sender {
    [super paste:sender];
    [self hanaMirror];
}

- (void)deleteBackward {
    if (self.text.length > 1) {
        // Keep the first character (a space)
        [super deleteBackward];
        [self hanaMirror];
    } else {
        // 칸이 비어도 게임 칸에 원래 있던 글은 지운다
        self.text = @" ";
        [self sendMultiBackspaces:1];
    }
}

- (BOOL)hasText {
    return YES;
}

- (void)insertText:(NSString *)text {
    [super insertText:text];
    [self hanaMirror];
}

- (void)setAttributedMarkedText:(NSAttributedString *)markedText selectedRange:(NSRange)selectedRange {
    [super setAttributedMarkedText:markedText selectedRange:selectedRange];
    [self hanaMirror];
}

- (void)setMarkedText:(NSString *)markedText selectedRange:(NSRange)selectedRange {
    [super setMarkedText:markedText selectedRange:selectedRange];
    [self hanaMirror];
}

- (void)replaceRange:(UITextRange *)range withText:(NSString *)text {
    [super replaceRange:range withText:text];
    [self hanaMirror];
}

- (void)unmarkText {
    [super unmarkText];
    [self hanaMirror];
}

- (void)setText:(NSString *)text {
    [super setText:text];
    // 앱이 칸을 비울 때(키보드 열기·보내기 뒤 " ")만 처음부터. 게임 칸 글은 그대로라 이어서 친다.
    if (text.length <= 1) [self.sent setString:@""];
}

@end
