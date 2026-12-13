"""하나월드 iOS: USB 로 연결된 아이폰의 하나월드 앱 Documents 에 페어링 파일을 넣는다.

앱 안 JIT(HanaJITHelper)가 이 파일로 기기에 붙는다. 비밀값이라 화면·로그에 내용을 찍지 않는다.

쓰는 법:
  python -I hana_pair.py                 # PC 가 이미 가진 이 폰의 페어링 기록을 넣음
  python -I hana_pair.py --pairing X     # iloader 등이 만든 .mobiledevicepairing / .plist 를 넣음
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
NEEDED = {"DeviceCertificate", "HostCertificate", "HostID", "HostPrivateKey",
          "RootCertificate", "RootPrivateKey", "SystemBUID"}


def load_record(path, lockdown):
    if path:
        with open(path, "rb") as f:
            return plistlib.load(f)
    return dict(lockdown.pair_record or {})


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pairing")
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()

    lockdown = await create_using_usbmux()
    record = load_record(args.pairing, lockdown)
    missing = NEEDED - record.keys()
    if missing:
        sys.exit(f"페어링 기록이 모자라요(빠진 칸 {len(missing)}개). 폰 잠금을 풀고 '이 컴퓨터 신뢰'를 누른 뒤 다시 해 주세요.")

    async with InstallationProxyService(lockdown) as ip:
        apps = await ip.get_apps(application_type="User")
    found = sorted(b for b in apps if b == APP_PREFIX or b.startswith(APP_PREFIX + "."))
    found = [b for b in found if not b.endswith(".HanaJITHelper")]
    if not found:
        sys.exit("폰에 하나월드 앱이 없어요. 먼저 설치해 주세요.")
    if len(found) > 1:
        print(f"하나월드 앱이 {len(found)}개 있어요. 모두에 넣을게요.")

    data = plistlib.dumps(record, fmt=plistlib.FMT_XML)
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
