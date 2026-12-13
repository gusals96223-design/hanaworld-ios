package hana.iosfix.mixin;

import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

// iOS 는 ProcessHandle.info() 를 막아 "Operation not permitted" 를 던진다. 원래 코드의 대체값(지금 시각)으로 돌려준다.
@Mixin(targets = "world.hana.client.onepc.OnePc", remap = false)
public abstract class OnePcMixin {
    @Inject(method = "processStart", at = @At("HEAD"), cancellable = true, remap = false)
    private static void hana$processStart(ProcessHandle ph, CallbackInfoReturnable<Long> cir) {
        long v;
        try {
            v = ph.info().startInstant().map(java.time.Instant::toEpochMilli).orElseGet(System::currentTimeMillis);
        } catch (RuntimeException e) {
            v = System.currentTimeMillis();
        }
        cir.setReturnValue(v);
    }
}
