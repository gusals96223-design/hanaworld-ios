//! 하나월드 앱 안 7일 갱신.
//! 무료 애플 계정 앱은 프로필이 7일이면 끝난다. 인증서(1년)는 그대로 두고 새 프로필만 받아
//! 이 폰에 설치하면 앱을 다시 깔지 않아도 7일이 다시 시작된다(SideStore 0.6 과 같은 방식).
//! PC 없이: 애플 서버(HTTPS) + 원격 anisette + em_proxy 터널로 자기 폰 원격 짝(RSD) misagent. JIT(StikJIT)과 같은 길.

use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use idevice::{
    misagent::MisagentClient,
    remote_pairing::{connect_tls_psk_tunnel_native, RemotePairingClient, RpPairingFile, RpPairingSocket},
    rsd::RsdHandshake,
    tcp::adapter::Adapter,
    RsdService,
};
use isideload::{
    anisette::{remote_v3::RemoteV3AnisetteProvider, AnisetteClientInfo},
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{app_ids::AppIdsApi, developer_session::DeveloperSession, teams::TeamsApi},
    util::fs_storage::FsStorage,
};
use serde::Deserialize;

/// 2단계 인증 코드 묻기. params_json 을 받아 malloc 한 문자열을 돌려준다(이쪽에서 free).
/// NULL·빈 문자열 = 그만두기, "sms:<번호 id>" = 문자로 받기, 그 밖 = 코드.
pub type TfaFn = unsafe extern "C" fn(ctx: *mut c_void, params_json: *const c_char) -> *mut c_char;

static ABORTED: AtomicBool = AtomicBool::new(false);

#[derive(Deserialize)]
struct Req {
    email: String,
    password: String,
    anisette: String,
    storage_dir: String,
    pairing_file: String,
    bundle_id: String,
    device_ip: String,
}

#[derive(Clone, Copy)]
struct Cb {
    f: TfaFn,
    ctx: usize,
}
unsafe impl Send for Cb {}
unsafe impl Sync for Cb {}

/// 갱신 한 번. 오래 걸리니 메인 스레드가 아닌 곳에서 부른다(cb 가 화면을 기다리므로).
/// 돌려주는 JSON: {"ok":true,"expires":유닉스초} 또는 {"ok":false,"step":"cancel|auth|login|apple|device","error":"..."}.
/// auth = 애플이 계정을 거절(비밀번호 등), login = 그 밖 로그인 실패(인터넷·anisette).
/// 돌려받은 문자열은 hana_refresh_free 로 푼다.
#[no_mangle]
pub unsafe extern "C" fn hana_refresh(req: *const c_char, cb: TfaFn, ctx: *mut c_void) -> *mut c_char {
    let cb = Cb { f: cb, ctx: ctx as usize };
    let out = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i64, (&'static str, String)> {
        let text = CStr::from_ptr(req).to_str().map_err(|e| ("input", e.to_string()))?;
        let req: Req = serde_json::from_str(text).map_err(|e| ("input", e.to_string()))?;
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .map_err(|e| ("input", e.to_string()))?;
        rt.block_on(run(req, cb))
    }));
    let json = match out {
        Ok(Ok(exp)) => serde_json::json!({ "ok": true, "expires": exp }),
        Ok(Err((step, e))) => serde_json::json!({ "ok": false, "step": step, "error": e }),
        Err(_) => serde_json::json!({ "ok": false, "step": "panic", "error": "panic" }),
    };
    CString::new(json.to_string()).unwrap_or_default().into_raw()
}

#[no_mangle]
pub unsafe extern "C" fn hana_refresh_free(s: *mut c_char) {
    if !s.is_null() {
        drop(CString::from_raw(s));
    }
}

fn ask(cb: Cb, params: TwoFactorCallbackParams) -> Option<String> {
    let pj = CString::new(serde_json::to_string(&params).unwrap_or_default()).ok()?;
    unsafe {
        let r = (cb.f)(cb.ctx as *mut c_void, pj.as_ptr());
        if r.is_null() {
            return None;
        }
        let s = CStr::from_ptr(r).to_string_lossy().trim().to_string();
        libc::free(r as *mut c_void);
        Some(s)
    }
}

async fn run(req: Req, cb: Cb) -> Result<i64, (&'static str, String)> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let _ = isideload::init();
    ABORTED.store(false, Ordering::Relaxed);
    let apple = |e: rootcause::Report| ("apple", e.to_string());

    let tfa = move |params: TwoFactorCallbackParams| async move {
        let ans = tokio::task::spawn_blocking(move || ask(cb, params)).await.ok().flatten();
        Ok::<_, rootcause::Report>(match ans.as_deref() {
            None | Some("") => {
                ABORTED.store(true, Ordering::Relaxed);
                TwoFactorCallbackResponse::Abort
            }
            Some(s) => match s.strip_prefix("sms:") {
                Some(id) => TwoFactorCallbackResponse::SendSms(id.parse().unwrap_or(0)),
                None => TwoFactorCallbackResponse::SubmitCode(s.to_string()),
            },
        })
    };

    // PC 설치기(installer/src-tauri/src/account.rs)와 같은 anisette 설정. 상태(adi)는 앱 폴더에 남겨 다음엔 2단계 인증을 덜 묻게.
    let anisette = RemoteV3AnisetteProvider::default_provider()
        .map_err(apple)?
        .set_serial_number("0".to_string())
        .set_storage(Box::new(FsStorage::new(req.storage_dir.clone().into())))
        .set_client_info_override(Some(AnisetteClientInfo {
            client_info: "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>".to_string(),
            user_agent: "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0".to_string(),
        }))
        .set_url(&if req.anisette.starts_with("http") { req.anisette.clone() } else { format!("https://{}", req.anisette) });

    let mut account = AppleAccount::builder(&req.email.to_lowercase())
        .anisette_provider(anisette)
        .login(&req.password, tfa)
        .await
        .map_err(|e| {
            if ABORTED.load(Ordering::Relaxed) {
                return ("cancel", e.to_string());
            }
            let auth = e.iter_reports().any(|c| {
                matches!(
                    c.downcast_current_context::<isideload::SideloadError>(),
                    Some(isideload::SideloadError::AuthWithMessage(..))
                )
            });
            (if auth { "auth" } else { "login" }, format!("{e:?}"))
        })?;

    let mut dev = DeveloperSession::from_account(&mut account).await.map_err(apple)?;
    let teams = dev.list_teams().await.map_err(apple)?;
    // 설치기는 앱 ID 를 '<원래 번들>.<팀 ID>' 로 만든다. 그 팀을 고르고, 없으면 첫 팀.
    let team = teams
        .iter()
        .find(|t| req.bundle_id.ends_with(&format!(".{}", t.team_id)))
        .or(teams.first())
        .cloned()
        .ok_or(("apple", "no team".to_string()))?;
    let app_id = dev
        .list_app_ids(&team, None)
        .await
        .map_err(apple)?
        .app_ids
        .into_iter()
        .find(|a| a.identifier == req.bundle_id)
        // ponytail: 앱 ID 가 지워졌으면(다른 계정·삭제) 여기서 다시 만들지 않는다. 그땐 PC 설치기로 다시 설치.
        .ok_or(("apple", format!("app id {} not found", req.bundle_id)))?;
    let profile = dev
        .download_team_provisioning_profile(&team, &app_id, None)
        .await
        .map_err(apple)?;
    let expires = SystemTime::from(profile.date_expire)
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let bytes: Vec<u8> = profile.encoded_profile.into();

    // pairingFile.plist 는 설치기가 lockdown 짝 + 원격 짝(RP)을 한 dict 로 합친 것. iOS 27 은 터널 위 lockdown TLS 를
    // 받지 않아 'socket io failed' 가 났다(12-13). JIT 처럼 RP 로 터널을 열고 그 안의 misagent(RSD)에 넣는다.
    let file = std::fs::read(&req.pairing_file).map_err(|e| ("device", e.to_string()))?;
    RpPairingFile::from_bytes(&file).map_err(|e| ("device", format!("rp pairing: {e}")))?;
    let ip: std::net::IpAddr = req.device_ip.parse().map_err(|_| ("device", "bad ip".to_string()))?;
    let addr = std::net::SocketAddr::new(ip, 49152); // 기기 원격 짝 포트(StikJIT rsdPort 기본값)
    let rc = unsafe { em_proxy::start_emotional_damage(c"127.0.0.1:51830".as_ptr()) };
    let started = rc == 0;
    let mut last = String::new();
    let res = tokio::time::timeout(Duration::from_secs(30), async {
        // 새 프록시는 WireGuard 앱의 다음 핸드셰이크(보통 5초 안)를 기다려야 해서, 빨리 실패하면 다시 붙는다.
        loop {
            match install_rsd(&file, addr, bytes.clone()).await {
                Ok(()) => break Ok(()),
                // 짝을 거절당하면 다시 해도 같다. 연결 실패만 다시.
                Err(e @ Fail::Pairing(_)) => break Err(e),
                Err(e) => last = format!("{e:?}"), // Debug: io 오류 종류(거절·도달 불가·끊김)까지 보이게
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    })
    .await;
    if started {
        unsafe { em_proxy::stop_emotional_damage() };
    }
    let port = if started { String::new() } else { format!(" (51830 busy {rc})") };
    match res {
        Ok(Ok(())) => Ok(expires),
        Ok(Err(e)) => Err(("device", format!("{e:?}{port}"))),
        Err(_) => Err(("device", format!("timeout {last}{port}"))),
    }
}

#[derive(Debug)]
enum Fail {
    Net(String),
    Pairing(String),
    Device(idevice::IdeviceError),
}
impl From<idevice::IdeviceError> for Fail {
    fn from(e: idevice::IdeviceError) -> Self {
        Fail::Device(e)
    }
}
impl From<std::io::Error> for Fail {
    fn from(e: std::io::Error) -> Self {
        Fail::Net(format!("{e:?}"))
    }
}

/// 원격 짝 확인 → TLS-PSK 터널 → 터널 안 RSD → misagent 에 프로필 설치.
/// 같은 idevice 0.1.68 로 iOS 27 에서 돌아가는 madeira SigningRefresh 의 순서를 따랐다.
async fn install_rsd(file: &[u8], addr: std::net::SocketAddr, profile: Vec<u8>) -> Result<(), Fail> {
    let mut rp = RpPairingFile::from_bytes(file)?;
    let stream = tokio::net::TcpStream::connect(addr).await?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "HanaRefresh");
    // verify 만. connect() 는 거절되면 새 짝 맺기(PIN)로 넘어가 아무도 못 보는 코드를 기다린다.
    client.attempt_pair_verify().await.map_err(|e| Fail::Pairing(format!("verify {e:?}")))?;
    client.validate_pairing(&mut rp).await.map_err(|e| Fail::Pairing(format!("validate {e:?}")))?;
    let port = client.create_tcp_listener().await?;
    let stream = tokio::net::TcpStream::connect((addr.ip(), port)).await?;
    let tunnel = connect_tls_psk_tunnel_native(stream, client.encryption_key()).await?;
    let parse = |s: &str| s.parse::<std::net::IpAddr>().map_err(|e| Fail::Net(format!("tunnel addr {e}")));
    let (ours, theirs) = (parse(&tunnel.info.client_address)?, parse(&tunnel.info.server_address)?);
    let (mtu, rsd_port) = (tunnel.info.mtu as usize, tunnel.info.server_rsd_port);
    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), ours, theirs);
    adapter.set_mss(mtu.saturating_sub(60));
    let mut adapter = adapter.to_async_handle();
    let mut handshake = RsdHandshake::new(adapter.connect(rsd_port).await?).await?;
    let mut mis = MisagentClient::connect_rsd(&mut adapter, &mut handshake).await?;
    mis.install(profile).await?;
    Ok(())
}
