use std::{path::PathBuf, sync::Mutex};

use crate::{
    device::{DeviceInfoMutex, get_provider, get_provider_from_connection, get_usbmuxd},
    error::AppError,
    operation::Operation,
    pairing::{get_sidestore_info, hana_bundle_id, place_file},
    secure_storage::create_sideloading_storage,
};
use sha2::{Digest, Sha256};
use isideload::{
    sideload::{application::SpecialApp, sideloader::Sideloader},
    util::callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
};
use tauri::{AppHandle, Manager, State, Window};

pub type SideloaderMutex =
    Mutex<Option<Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>>>;

pub struct SideloaderGuard<'a> {
    state: &'a SideloaderMutex,
    sideloader: Option<Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>>,
}

impl<'a> SideloaderGuard<'a> {
    pub fn take(state: &'a SideloaderMutex) -> Result<Self, AppError> {
        let mut guard = state.lock().unwrap();
        let sideloader = guard.take().ok_or(AppError::NotLoggedIn)?;
        Ok(Self {
            state,
            sideloader: Some(sideloader),
        })
    }

    pub fn get_mut(
        &mut self,
    ) -> &mut Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox> {
        self.sideloader
            .as_mut()
            .expect("Sideloader should be present")
    }
}

impl Drop for SideloaderGuard<'_> {
    fn drop(&mut self) {
        let mut guard = self.state.lock().unwrap();
        *guard = self.sideloader.take();
    }
}

pub async fn sideload(
    device_state: State<'_, DeviceInfoMutex>,
    sideloader_state: State<'_, SideloaderMutex>,
    app_path: String,
) -> Result<Option<SpecialApp>, AppError> {
    let device = {
        let device_lock = device_state.lock().unwrap();
        match &*device_lock {
            Some(d) => d.clone(),
            None => return Err(AppError::NoDeviceSelected),
        }
    };

    let provider = get_provider(&device.info).await?;

    let mut sideloader = SideloaderGuard::take(&sideloader_state)?;

    let special = sideloader
        .get_mut()
        .install_app(
            &provider,
            app_path.into(),
            true,
            None::<fn(f32) -> std::future::Ready<()>>,
            Some(&device.pairing),
        )
        .await?;

    Ok(special)
}

#[tauri::command]
pub async fn sideload_operation(
    window: Window,
    device_state: State<'_, DeviceInfoMutex>,
    sideloader_state: State<'_, SideloaderMutex>,
    app_path: String,
) -> Result<(), AppError> {
    let op = Operation::new("sideload".to_string(), &window);
    op.start("install")?;
    op.fail_if_err(
        "install",
        sideload(device_state, sideloader_state, app_path).await,
    )?;
    op.complete("install")?;
    Ok(())
}

#[tauri::command]
pub async fn install_sidestore_operation(
    handle: AppHandle,
    window: Window,
    device_state: State<'_, DeviceInfoMutex>,
    sideloader_state: State<'_, SideloaderMutex>,
    nightly: bool,
    live_container: bool,
) -> Result<(), AppError> {
    let op = Operation::new("install_sidestore".to_string(), &window);
    op.start("download")?;
    // TODO: Cache & check version to avoid re-downloading
    let (filename, url) = if live_container {
        if nightly {
            (
                "LiveContainerSideStore-Nightly.ipa",
                "https://github.com/LiveContainer/LiveContainer/releases/download/nightly/LiveContainer+SideStore.ipa",
            )
        } else {
            (
                "LiveContainerSideStore.ipa",
                "https://github.com/LiveContainer/LiveContainer/releases/latest/download/LiveContainer+SideStore.ipa",
            )
        }
    } else if nightly {
        (
            "SideStore-Nightly.ipa",
            "https://github.com/SideStore/SideStore/releases/download/nightly/SideStore.ipa",
        )
    } else {
        (
            "SideStore.ipa",
            "https://github.com/SideStore/SideStore/releases/latest/download/SideStore.ipa",
        )
    };

    let dest = handle
        .path()
        .temp_dir()
        .map_err(|e| AppError::Filesystem("Failed to get temp dir".into(), e.to_string()))?
        .join(filename);
    op.fail_if_err("download", download(url, &dest).await)?;
    op.move_on("download", "install")?;
    let device = {
        let device_guard = device_state.lock().unwrap();
        match &*device_guard {
            Some(d) => d.clone(),
            None => return op.fail("install", AppError::NoDeviceSelected),
        }
    };
    op.fail_if_err(
        "install",
        sideload(
            device_state,
            sideloader_state,
            dest.to_string_lossy().to_string(),
        )
        .await,
    )?;
    op.move_on("install", "pairing")?;
    let sidestore_info = op.fail_if_err(
        "pairing",
        get_sidestore_info(&device.info, live_container).await,
    )?;
    if let Some(info) = sidestore_info {
        let mut usbmuxd = op.fail_if_err("pairing", get_usbmuxd().await)?;

        let provider = op.fail_if_err(
            "pairing",
            get_provider_from_connection(&device.info, &mut usbmuxd).await,
        )?;

        op.fail_if_err(
            "pairing",
            place_file(device.pairing, &provider, info.bundle_id, info.path).await,
        )?;
    } else {
        return op.fail(
            "pairing",
            AppError::HouseArrest(
                "SideStore's not found".into(),
                "The device did not report SideStore's bundle ID as installed".into(),
            ),
        );
    }

    op.complete("pairing")?;
    Ok(())
}

pub async fn download(url: impl AsRef<str>, dest: &PathBuf) -> Result<(), AppError> {
    let response = reqwest::get(url.as_ref())
        .await
        .map_err(|e| AppError::Download(e.to_string()))?;
    if !response.status().is_success() {
        return Err(AppError::Download(format!(
            "Failed to download file: HTTP {}",
            response.status()
        )));
    }

    let bytes = response
        .bytes()
        .await
        .map_err(|e| AppError::Download(e.to_string()))?;
    tokio::fs::write(dest, &bytes).await.map_err(|e| {
        AppError::Filesystem("Failed to write downloaded file".into(), e.to_string())
    })?;

    Ok(())
}

/// 하나월드 앱 받을 곳. CI 가 HANA_IPA_URL 로 넣는다. 없으면 화면에서 ipa 파일을 고른다.
pub const HANA_IPA_URL: Option<&str> = option_env!("HANA_IPA_URL");

#[tauri::command]
pub fn hana_ipa_url() -> Option<String> {
    HANA_IPA_URL.filter(|u| !u.is_empty()).map(str::to_string)
}

/// 하나월드 설치(7일 갱신도 같은 길): 받기 → 설치 → 앱 안 JIT 용 짝 파일 넣기.
/// 짝 파일은 SideStore·StikDebug 에 넣는 것과 같은 RP 합본(device.pairing)이다.
#[tauri::command]
pub async fn install_hana_operation(
    handle: AppHandle,
    window: Window,
    device_state: State<'_, DeviceInfoMutex>,
    sideloader_state: State<'_, SideloaderMutex>,
    app_path: Option<String>,
) -> Result<(), AppError> {
    let op = Operation::new("install_hana".to_string(), &window);
    op.start("download")?;
    let path = match app_path.filter(|p| !p.is_empty()) {
        Some(p) => p,
        None => {
            let url = op.fail_if_err(
                "download",
                hana_ipa_url().ok_or(AppError::Download(
                    "하나월드 앱 주소가 없어요. ipa 파일을 골라 주세요.".into(),
                )),
            )?;
            let dest = handle
                .path()
                .temp_dir()
                .map_err(|e| AppError::Filesystem("Failed to get temp dir".into(), e.to_string()))?
                .join("HanaWorld.ipa");
            op.fail_if_err("download", download(url, &dest).await)?;
            dest.to_string_lossy().to_string()
        }
    };
    op.move_on("download", "install")?;
    let device = {
        let device_guard = device_state.lock().unwrap();
        match &*device_guard {
            Some(d) => d.clone(),
            None => return op.fail("install", AppError::NoDeviceSelected),
        }
    };
    let sideloader_ref: &SideloaderMutex = sideloader_state.inner(); // 설치 뒤 인증서 키 꺼낼 때 씀
    op.fail_if_err("install", sideload(device_state, sideloader_state, path).await)?;
    op.move_on("install", "pairing")?;
    let bundle_id = op.fail_if_err("pairing", hana_bundle_id(&device.info).await)?;
    let mut usbmuxd = op.fail_if_err("pairing", get_usbmuxd().await)?;
    let provider = op.fail_if_err(
        "pairing",
        get_provider_from_connection(&device.info, &mut usbmuxd).await,
    )?;
    op.fail_if_err(
        "pairing",
        place_file(device.pairing, &provider, bundle_id.clone(), "pairingFile.plist".into()).await,
    )?;
    // 폰 앱이 새 판을 받아 스스로 서명할 때 이 설치기 인증서('iloader')를 다시 쓰게 개인 키를 넘긴다.
    // 없으면 폰이 새 인증서를 만들다 무료 계정 한도(2개)에 걸린다. 앱이 읽자마자 Documents 에서 지운다.
    let email = sideloader_ref
        .lock()
        .unwrap()
        .as_ref()
        .map(|s| s.get_email().to_lowercase());
    if let Some(email) = email {
        let name = format!("{}/key", hex::encode(Sha256::digest(email.as_bytes())));
        if let Ok(Some(key)) = create_sideloading_storage(&handle).and_then(|st| {
            st.retrieve_data(&name)
                .map_err(|e| AppError::Misc(format!("cert key: {e:?}")))
        }) {
            op.fail_if_err(
                "pairing",
                place_file(key, &provider, bundle_id, "HanaRefresh-cert.key".into()).await,
            )?;
        }
    }
    op.complete("pairing")?;
    Ok(())
}
