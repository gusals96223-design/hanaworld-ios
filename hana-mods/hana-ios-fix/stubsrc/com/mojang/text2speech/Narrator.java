package com.mojang.text2speech;
// Amethyst 의 옛 text2speech 대체품에 빠진 예외 클래스만 꺼내 쓴다(Narrator.class 는 jar 에 넣지 않음).
public interface Narrator {
    class InitializeException extends Exception {
        public InitializeException(String m, Throwable c) { super(m, c); }
        public InitializeException(String m) { super(m); }
    }
}
