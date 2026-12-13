"""하나월드 iOS: USB 로 연결된 아이폰의 하나월드 앱 Documents 에 페어링 파일을 넣는다.

앱 안 JIT(HanaJITHelper)가 이 파일로 기기에 붙는다. 비밀값이라 화면·로그에 내용을 찍지 않는다.

앱 안 JIT 는 RP 페어링(identifier·private_key·public_key 가 든 iOS 17.4+ 방식)이 있어야 한다.
PC 의 lockdown 기록만으로는 터널 짝 맞추기에서 끊긴다(12-13 실측). 그래서 iloader 가 SideStore·
StikDebug 에 넣어 둔 합본 파일을 그대로 옮겨 온다.

쓰는 법:
  python -I hana_pair.py                 # 폰의 SideStore·StikDebug 에 있는 RP 페어링을 복사해 넣음
  python -I hana_pair.py --pairing X     # iloader 가 내보낸 합본 .plist 를 넣음
  python -I hana_pair.py --check         # 넣지 않고 앱·기록만 확인
"""
import argparse
import asyncio
import plistlib
import sys

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.services.house_arrest import HouseArrestService
from pymobiledevice3.services.installation_proxy import InstallationProxyService

APP_PREFIX = "org.angelauramc.amethyst"  # 사이드로더가 뒤에 팀 ID 를 붙인다
TARGET = "/Documents/pairingFile.plist"   # HanaBuiltInJIT.pairingFilePath 와 같아야 함
NEEDED = {"identifier", "private_key", "public_key", "HostID", "SystemBUID"}
# iloader 가 짝 파일을 넣는 곳(iloader pairing.rs PAIRING_APPS)
SOURCES = [("com.SideStore.SideStore", "/Documents/PairingFile_RemoteRP.plist"),
           ("com.SideStore.SideStore", "/Documents/ALTPairingFile.mobiledevicepairing"),
           ("com.stik.", "/Documents/pairingFile.plist")]


def usable(data):
    try:
        return NEEDED <= plistlib.loads(data).keys()
    except Exception:
        return False


async def from_phone(lockdown, apps):
    for prefix, path in SOURCES:
        for bundle in sorted(b for b in apps if b.startswith(prefix) and "Extension" not in b):
            try:
                async with await HouseArrestService.create(lockdown, bundle, documents_only=True) as ha:
                    data = await ha.get_file_contents(path)
            except Exception:
                continue
            if usable(data):
                return data, bundle
    return None, None


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pairing")
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()

    lockdown = await create_using_usbmux()
    async with InstallationProxyService(lockdown) as ip:
        apps = await ip.get_apps(application_type="User")

    if args.pairing:
        with open(args.pairing, "rb") as f:
            data, origin = f.read(), "파일"
    else:
        data, origin = await from_phone(lockdown, apps)
    if not data or not usable(data):
        sys.exit("쓸 수 있는 짝 파일이 없어요. iloader 에서 SideStore 나 StikDebug 에 짝 파일(Pairing File)을 먼저 넣어 주세요.")
    print(f"짝 파일 출처: {origin}")
    found = sorted(b for b in apps if b == APP_PREFIX or b.startswith(APP_PREFIX + "."))
    found = [b for b in found if not b.endswith(".HanaJITHelper")]
    if not found:
        sys.exit("폰에 하나월드 앱이 없어요. 먼저 설치해 주세요.")
    if len(found) > 1:
        print(f"하나월드 앱이 {len(found)}개 있어요. 모두에 넣을게요.")

    for bundle in found:
        if args.check:
            print(f"확인: {bundle} 준비됨(넣지 않음)")
            continue
        async with await HouseArrestService.create(lockdown, bundle, documents_only=True) as ha:
            await ha.set_file_contents(TARGET, data)
            back = await ha.get_file_contents(TARGET)
        if back != data:
            sys.exit(f"{bundle}: 넣은 파일이 다르게 읽혀요. 다시 해 주세요.")
        print(f"넣음: {bundle} (페어링 파일 {len(data)}바이트)")


if __name__ == "__main__":
    asyncio.run(main())
