package hana.iosfix.mixin;

import java.io.IOException;
import java.nio.file.*;
import java.util.Set;
import org.apache.logging.log4j.LogManager;
import org.apache.logging.log4j.Logger;
import org.spongepowered.asm.mixin.*;
import org.spongepowered.asm.mixin.injection.*;
import org.spongepowered.asm.mixin.injection.callback.*;

// iOS 의 자바 21 toRealPath 는 맨 위 폴더부터 목록을 읽어서, 앱이 못 읽는 상위 폴더에서 AccessDenied 가 난다.
// Cobblemon Showdown 파일 검사가 이걸로 실패하므로, 거부될 때만 절대 경로 비교로 대신한다.
@Mixin(targets = "com.cobblemon.mod.common.battles.runner.graal.GraalShowdownService$createContext$1", remap = false)
public abstract class ShowdownFsMixin {
    private static final Logger HANA_LOG = LogManager.getLogger("HanaIosFix");
    
    @Shadow(remap = false) @Final Path $wd;

    private static int hanaCalls;

    private static Path hanaReal(Path p) throws IOException {
        boolean say = hanaCalls++ < 1;
        try {
            return p.toRealPath(LinkOption.NOFOLLOW_LINKS);
        } catch (NoSuchFileException e) {
            throw e;
        } catch (IOException e) {
            if (say) HANA_LOG.warn("toRealPath 실패 {} abs={} : {}", p, p.toAbsolutePath(), e.toString());
            Path a = p.toAbsolutePath().normalize();
            if (!Files.exists(a, LinkOption.NOFOLLOW_LINKS)) throw new NoSuchFileException(a.toString());
            return a;
        }
    }

    @Inject(method = "checkAccess", at = @At("HEAD"), cancellable = true, remap = false)
    private void hana$checkAccess(Path path, Set<? extends AccessMode> modes, LinkOption[] opts, CallbackInfo ci) throws IOException {
        if (!hanaReal(path).startsWith(hanaReal($wd)))
            throw new IOException("Showdown 폴더 밖 접근: " + path);
        ci.cancel();
    }

    @Inject(method = "toRealPath", at = @At("HEAD"), cancellable = true, remap = false)
    private void hana$toRealPath(Path path, LinkOption[] opts, CallbackInfoReturnable<Path> cir) throws IOException {
        cir.setReturnValue(hanaReal(path));
    }
}
