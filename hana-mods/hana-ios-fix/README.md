# hana-ios-fix

아이폰(Amethyst)에서만 넣는 작은 Fabric 모드. 빌드된 jar 는 `Natives/resources/hana/mods/hana-ios-fix-1.0.0.jar`(sha256 e4755685…8741) 이고, 앱이 게임 시작 전에 `mods/` 로 넣는다(HanaPrepare.m installIosFixes).

- ShowdownFsMixin: iOS 자바 21 의 toRealPath 가 앱이 못 읽는 상위 폴더에서 막혀 Cobblemon Showdown(전투) 이 안 켜지는 것을 절대 경로 비교로 대신.
- OnePcMixin: ProcessHandle.info() 가 iOS 에서 막혀 OnePc 가 죽는 것을 피함.
- stubsrc/Narrator.java: Amethyst 의 Narrator 대체품에 없는 Narrator$InitializeException 클래스만 넣음.

빌드: Minecraft 1.21.1 + Fabric(mixin) 클래스패스로 javac 한 뒤 res/ 와 함께 jar.
