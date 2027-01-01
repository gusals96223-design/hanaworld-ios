//! 하나월드 앱 안 7일 갱신.
//! 무료 애플 계정 앱은 프로필이 7일이면 끝난다. 인증서(1년)는 그대로 두고 새 프로필만 받아
//! 이 폰에 설치하면 앱을 다시 깔지 않아도 7일이 다시 시작된다(SideStore 0.6 과 같은 방식).
//! PC 없이: 애플 서버(HTTPS) + 원격 anisette + em_proxy 터널로 자기 폰 원격 짝(RSD) misagent. JIT(StikJIT)과 같은 길.
//! ipa_url 이 오면 앱 새 판: 공개 릴리스 ipa 를 받아 이 폰에서 서명(isideload)하고 같은 터널로 AFC+installation_proxy 설치.
//! 새로 서명한 앱엔 새 프로필이 들어가므로 업데이트가 곧 7일 연장이다.

use std::ffi::{c_char, c_void, CStr, CString};
use std::io::Write;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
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
    dev::{
        app_ids::AppIdsApi,
        developer_session::DeveloperSession,
        teams::{DeveloperTeam, TeamsApi},
    },
    sideload::{
        builder::{ExtensionsBehavior, ExtensionsBehaviorSelection},
        SideloaderBuilder,
    },
    util::{
        callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox},
        fs_storage::FsStorage,
        storage::SideloadingStorage,
    },
};
use sha2::{Digest, Sha256};
use serde::Deserialize;

/// 2단계 인증 코드 묻기. params_json 을 받아 malloc 한 문자열을 돌려준다(이쪽에서 free).
/// NULL·빈 문자열 = 그만두기, "sms:<번호 id>" = 문자로 받기, 그 밖 = 코드.
pub type TfaFn = unsafe extern "C" fn(ctx: *mut c_void, params_json: *const c_char) -> *mut c_char;

static ABORTED: AtomicBool = AtomicBool::new(false);
/// 지금 단계(1 애플 로그인 · 2 서명 · 3 앱 설치 · 4 기간 설치) * 1000 + 그 단계 진행(0~1000). 본앱 진행 막대가 읽는다.
static PROGRESS: AtomicU32 = AtomicU32::new(0);
fn prog(stage: u32, permille: u32) {
    PROGRESS.store(stage * 1000 + permille.min(1000), Ordering::Relaxed);
}

#[no_mangle]
pub extern "C" fn hana_refresh_progress() -> u32 {
    PROGRESS.load(Ordering::Relaxed)
}

#[derive(Deserialize)]
struct Req {
    email: String,
    password: String,
    anisette: String,
    storage_dir: String,
    pairing_file: String,
    bundle_id: String,
    device_ip: String,
    /// 본앱이 Bonjour 로 찾은 원격 짝 포트(iOS 27 은 켤 때마다 바뀐다). 비면 49152 만.
    #[serde(default)]
    rsd_ports: Vec<u16>,
    /// 있으면 앱 새 판을 받아 다시 설치(없으면 프로필만 연장).
    #[serde(default)]
    ipa_url: Option<String>,
    /// 본앱이 미리(백그라운드로) 받아 둔 새 판 파일. 있으면 ipa_url 로 다시 받지 않는다. 정리는 본앱 몫.
    #[serde(default)]
    ipa_file: Option<String>,
    /// PC 설치기가 Documents 에 넣어 준 인증서 개인 키(pkcs8 der) 경로.
    #[serde(default)]
    cert_key: Option<String>,
}

#[derive(Clone, Copy)]
struct Cb {
    f: TfaFn,
    ctx: usize,
}
unsafe impl Send for Cb {}
unsafe impl Sync for Cb {}

/// 갱신 한 번. 오래 걸리니 메인 스레드가 아닌 곳에서 부른다(cb 가 화면을 기다리므로).
/// 돌려주는 JSON: {"ok":true,"expires":유닉스초} 또는 {"ok":false,"step":"cancel|auth|blocked|login|apple|download|sign|install|device","error":"..."}.
/// auth = 애플이 계정을 거절(비밀번호 등), blocked = 애플이 이 앱을 거절한 것일 수 있음(계정 탓으로 단정하지 않음), login = 그 밖 로그인 실패(인터넷·anisette).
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

/// 애플 오류 번호 → 앱이 보여 줄 단계. 셋은 비밀번호를 보내기 전에도 나온다(-20970 은 12-27 에 직접 확인, 나머지는 원작 제보).
fn login_step(code: Option<i64>) -> &'static str {
    match code {
        Some(-20970 | -29004 | -22410) => "blocked",
        Some(_) => "auth",
        None => "login",
    }
}

async fn run(req: Req, cb: Cb) -> Result<i64, (&'static str, String)> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let _ = isideload::init();
    ABORTED.store(false, Ordering::Relaxed);
    prog(1, 0);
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
            let code = e.iter_reports().find_map(|c| match c.downcast_current_context::<isideload::SideloadError>() {
                Some(isideload::SideloadError::AuthWithMessage(code, _)) => Some(*code),
                _ => None,
            });
            (login_step(code), format!("{e:?}"))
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
    let url = req.ipa_url.clone().unwrap_or_default();
    if !url.is_empty() || req.ipa_file.is_some() {
        prog(2, 0);
        let app = sign_new_build(&req, dev, team, &url).await?;
        prog(3, 0);
        let res = deliver(&req, Job::App(app.clone())).await;
        let _ = std::fs::remove_dir_all(&app);
        res?;
        // ponytail: 새 프로필 만료일 대신 7일 뒤. 앱이 다시 켜지면 embedded.mobileprovision 에서 정확한 날을 읽는다.
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
        return Ok(now + 7 * 86400);
    }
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
    prog(4, 0);
    deliver(&req, Job::Profile(profile.encoded_profile.into())).await?;
    Ok(expires)
}

/// 새 판 받기 → 이 폰에서 서명. 서명된 .app 폴더 경로를 돌려준다.
async fn sign_new_build(
    req: &Req,
    dev: DeveloperSession,
    team: DeveloperTeam,
    url: &str,
) -> Result<PathBuf, (&'static str, String)> {
    let store = PathBuf::from(&req.storage_dir);
    let email = req.email.to_lowercase();
    let fs = FsStorage::new(store.clone());
    // PC 설치기의 키를 쓰면 설치기가 만든 'iloader' 인증서를 그대로 다시 써서 무료 계정 인증서 한도에 안 걸린다.
    if let Some(path) = req.cert_key.as_deref() {
        if let Ok(key) = std::fs::read(path) {
            let name = format!("{}/key", hex::encode(Sha256::digest(email.as_bytes())));
            fs.store_data(&name, &key).map_err(|e| ("sign", format!("key {e:?}")))?;
            let _ = std::fs::remove_file(path); // Documents(파일 앱에 보임)에 개인 키를 남기지 않는다
        }
    }

    // 본앱이 받아 둔 파일이 있으면 그대로 쓴다(서명이 실패해도 200MB 를 다시 받지 않게 남겨 둔다).
    if let Some(ipa) = req.ipa_file.as_deref().map(PathBuf::from).filter(|p| p.is_file()) {
        return sign_ipa(dev, team, email, fs, ipa, false).await;
    }
    let dl = |e: reqwest::Error| ("download", format!("{e:?}"));
    let ipa = store.join("update.ipa");
    let mut resp = reqwest::Client::new()
        .get(url)
        .send()
        .await
        .map_err(dl)?
        .error_for_status()
        .map_err(dl)?;
    let mut out = std::fs::File::create(&ipa).map_err(|e| ("download", e.to_string()))?;
    while let Some(chunk) = resp.chunk().await.map_err(dl)? {
        out.write_all(&chunk).map_err(|e| ("download", e.to_string()))?;
    }
    drop(out);
    sign_ipa(dev, team, email, fs, ipa, true).await
}

async fn sign_ipa(
    dev: DeveloperSession,
    team: DeveloperTeam,
    email: String,
    fs: FsStorage,
    ipa: PathBuf,
    own_file: bool,
) -> Result<PathBuf, (&'static str, String)> {
    // 설치기(installer/src-tauri/src/account.rs)와 같은 설정. 인증서 한도에 걸리면 남의 인증서를 지우지 않고 실패(MaxCertsBehavior 기본 Error).
    let mut sideloader = SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(dev, email)
        .machine_name("iloader".into())
        .storage(Box::new(fs))
        .extensions_behavior(ExtensionsBehaviorSelection::Fixed(ExtensionsBehavior::ReuseMain))
        .build();
    let signed = sideloader
        // 서명 진행은 0~0.3 까지만 알려 주고 나머지(실제 서명)는 말이 없다. 0.3 을 단계 절반으로 본다.
        .sign_app(ipa.clone(), Some(team), true, Some(|p: f32| { prog(2, (p / 0.3 * 500.0) as u32); std::future::ready(()) }), None, None)
        .await;
    if own_file {
        let _ = std::fs::remove_file(&ipa);
    }
    signed.map(|(app, _)| app).map_err(|e| ("sign", format!("{e:?}")))
}

enum Job {
    Profile(Vec<u8>),
    App(PathBuf),
}

/// em_proxy 를 켜고 터널로 이 폰에 넣는다(프로필 또는 앱).
async fn deliver(req: &Req, job: Job) -> Result<(), (&'static str, String)> {

    // pairingFile.plist 는 설치기가 lockdown 짝 + 원격 짝(RP)을 한 dict 로 합친 것. iOS 27 은 터널 위 lockdown TLS 를
    // 받지 않아 'socket io failed' 가 났다(12-13). JIT 처럼 RP 로 터널을 열고 그 안의 misagent(RSD)에 넣는다.
    let file = std::fs::read(&req.pairing_file).map_err(|e| ("device", e.to_string()))?;
    RpPairingFile::from_bytes(&file).map_err(|e| ("device", format!("rp pairing: {e}")))?;
    let ip: std::net::IpAddr = req.device_ip.parse().map_err(|_| ("device", "bad ip".to_string()))?;
    let ports = port_list(&req.rsd_ports);
    let mut turn = 0usize;
    let rc = unsafe { em_proxy::start_emotional_damage(c"127.0.0.1:51830".as_ptr()) };
    let started = rc == 0;
    let mut last = String::new();
    // 앱은 수백 MB 를 터널로 올리므로 길게.
    let limit = if matches!(job, Job::App(_)) { 1200 } else { 30 };
    let res = tokio::time::timeout(Duration::from_secs(limit), async {
        // 새 프록시는 WireGuard 앱의 다음 핸드셰이크(보통 5초 안)를 기다려야 해서, 빨리 실패하면 다시 붙는다.
        loop {
            let p = ports[turn % ports.len()];
            turn += 1;
            match install_rsd(&file, std::net::SocketAddr::new(ip, p), &job).await {
                Ok(()) => break Ok(()),
                // 짝을 거절당하면 다시 해도 같다. 연결 실패만 다시.
                Err(e @ (Fail::Pairing(_) | Fail::Install(_))) => break Err(e),
                Err(e) => last = format!("{p}: {e:?}"), // Debug: io 오류 종류(거절·도달 불가·끊김)까지 보이게
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    })
    .await;
    if started {
        // 닫는 신호(FIN)가 폰에 닿은 뒤 끈다. 바로 끄면 폰 쪽 연결이 남아 다음 JIT 가 끊길 수 있다(12-15).
        tokio::time::sleep(Duration::from_secs(2)).await;
        unsafe { em_proxy::stop_emotional_damage() };
    }
    let port = if started { String::new() } else { format!(" (51830 busy {rc})") };
    match res {
        Ok(Ok(())) => Ok(()),
        Ok(Err(Fail::Install(m))) => Err(("install", m)),
        Ok(Err(e)) => Err(("device", format!("{e:?}{port}"))),
        Err(_) => Err(("device", format!("timeout {last}{port}"))),
    }
}

#[derive(Debug)]
enum Fail {
    Net(String),
    Pairing(String),
    Install(String),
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

/// 원격 짝 확인 → TLS-PSK 터널 → 터널 안 RSD → misagent 에 프로필 설치(또는 AFC+installation_proxy 로 앱 설치).
/// 같은 idevice 0.1.68 로 iOS 27 에서 돌아가는 madeira SigningRefresh 의 순서를 따랐다.
async fn install_rsd(file: &[u8], addr: std::net::SocketAddr, job: &Job) -> Result<(), Fail> {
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
    match job {
        Job::Profile(profile) => {
            let mut mis = MisagentClient::connect_rsd(&mut adapter, &mut handshake).await?;
            mis.install(profile.clone()).await?;
        }
        Job::App(path) => isideload::sideload::install::install_app_rsd(&mut adapter, &mut handshake, path, |p| prog(3, p as u32 * 10))
            .await
            .map_err(|e| Fail::Install(format!("{e:?}")))?,
    }
    Ok(())
}

/// 앱 안 JIT 이 휴대폰에 끊길 때 원격 짝만 확인한다. StikJIT(idevice connect)는 짝이 거절되면 PIN 없이
/// 새 짝 맺기로 넘어가고 휴대폰이 연결을 끊어(12-15) 무엇 때문인지 안 보인다. 여기선 verify 만 하고 끝낸다.
/// 돌려주는 글: "ok" | "reject <원문>"(짝 거절: 설치기에서 짝을 새로) | "net <원문>"(연결 문제) | "file <원문>".
/// hana_refresh_free 로 푼다. 오래 걸릴 수 있어 메인 스레드가 아닌 곳에서 부른다.
#[no_mangle]
pub unsafe extern "C" fn hana_rp_check(pairing_file: *const c_char, device_ip: *const c_char, ports: *const c_char) -> *mut c_char {
    let out = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> String {
        let (Ok(path), Ok(ip)) = (CStr::from_ptr(pairing_file).to_str(), CStr::from_ptr(device_ip).to_str()) else {
            return "file bad input".into();
        };
        let Ok(ip) = ip.parse::<std::net::IpAddr>() else { return "file bad ip".into() };
        let file = match std::fs::read(path) {
            Ok(f) => f,
            Err(e) => return format!("file {e}"),
        };
        if let Err(e) = RpPairingFile::from_bytes(&file) {
            return format!("file rp pairing: {e}");
        }
        match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
            Ok(rt) => {
                // "49898,49152" 처럼 본앱이 찾은 포트. 못 읽으면 49152 만.
                let given: Vec<u16> = if ports.is_null() { vec![] } else {
                    CStr::from_ptr(ports).to_str().unwrap_or("").split(',').filter_map(|s| s.trim().parse().ok()).collect()
                };
                rt.block_on(rp_check(&file, ip, &port_list(&given)))
            }
            Err(e) => format!("net runtime {e}"),
        }
    }));
    CString::new(out.unwrap_or_else(|_| "net panic".into())).unwrap_or_default().into_raw()
}

/// 찾은 포트(중복·49152 빼고 앞 3개) 뒤에 49152. iOS 27 은 원격 짝 포트를 켤 때마다 고른다(Husk #153).
fn port_list(found: &[u16]) -> Vec<u16> {
    let mut v: Vec<u16> = Vec::new();
    for &p in found {
        if p != 0 && p != 49152 && !v.contains(&p) && v.len() < 3 {
            v.push(p);
        }
    }
    v.push(49152);
    v
}

async fn rp_check(file: &[u8], ip: std::net::IpAddr, ports: &[u16]) -> String {
    let rc = unsafe { em_proxy::start_emotional_damage(c"127.0.0.1:51830".as_ptr()) };
    let started = rc == 0;
    let mut last = String::new();
    let mut turn = 0usize;
    // deliver 와 같이: 새 프록시는 WireGuard 앱의 다음 핸드셰이크를 기다려야 해서 연결 실패는 다시 붙는다.
    // 새 프록시는 WireGuard 키를 다시 맞출 때까지 약 15초 답이 없어 30초(12-15).
    let res = tokio::time::timeout(Duration::from_secs(30), async {
        loop {
            // 한 번에 4초: 막 켠 프록시로 보낸 첫 SYN 이 답 없이 오래 매달려 다시 붙을 틈이 없었다(12-15 'net timeout' 빈칸).
            let p = ports[turn % ports.len()];
            turn += 1;
            match tokio::time::timeout(Duration::from_secs(4), verify_only(file, std::net::SocketAddr::new(ip, p))).await {
                Ok(Ok(())) => break "ok".to_string(),
                Ok(Err(Fail::Pairing(m))) => break format!("reject {m}"),
                Ok(Err(e)) => last = format!("{p}: {e:?}"),
                Err(_) => last = format!("{p}: attempt 4s"),
            }
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    })
    .await;
    if started {
        // 닫는 신호(FIN)가 폰에 닿은 뒤 끈다. 바로 끄면 폰 쪽 연결이 남아 다음 JIT 가 끊길 수 있다(12-15).
        tokio::time::sleep(Duration::from_secs(2)).await;
        unsafe { em_proxy::stop_emotional_damage() };
    }
    let port = if started { String::new() } else { format!(" (51830 busy {rc})") };
    res.unwrap_or_else(|_| format!("net timeout {last}{port}"))
}

/// install_rsd 의 앞부분. 휴대폰이 확인 요청에 오류로 답한 것(PairVerifyFailed)만 짝 거절로 본다.
/// 끊김·시간 초과는 연결 문제(다른 JIT 앱, 프록시 막 켬)라 다시 해 볼 만하다.
async fn verify_only(file: &[u8], addr: std::net::SocketAddr) -> Result<(), Fail> {
    let mut rp = RpPairingFile::from_bytes(file)?;
    let stream = tokio::net::TcpStream::connect(addr).await?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "HanaRefresh");
    client.attempt_pair_verify().await?;
    client.validate_pairing(&mut rp).await.map_err(|e| {
        let m = format!("{e:?}");
        if m.contains("PairVerifyFailed") { Fail::Pairing(m) } else { Fail::Device(e) }
    })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn port_list_puts_found_first_and_49152_last() {
        assert_eq!(super::port_list(&[]), vec![49152]);
        assert_eq!(super::port_list(&[49152, 49898, 49898, 0]), vec![49898, 49152]);
        assert_eq!(super::port_list(&[1, 2, 3, 4]), vec![1, 2, 3, 49152]);
    }

    #[test]
    fn only_client_rejections_keep_the_saved_account() {
        assert_eq!(super::login_step(Some(-20970)), "blocked");
        assert_eq!(super::login_step(Some(-22406)), "auth"); // 비밀번호 틀림
        assert_eq!(super::login_step(None), "login");
    }

    /// 없는 계정으로 진짜 애플 서버에 첫 요청까지만 보낸다. 애플이 또 이 앱을 막으면 여기서 걸린다.
    #[test]
    #[ignore = "인터넷 필요: cargo test -- --include-ignored"]
    fn apple_does_not_reject_this_client() {
        unsafe extern "C" fn no_code(_: *mut std::ffi::c_void, _: *const std::ffi::c_char) -> *mut std::ffi::c_char {
            std::ptr::null_mut()
        }
        let dir = std::env::temp_dir().join(format!("hana-login-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let req = serde_json::json!({
            "email": format!("hana-probe-{}@example.com", std::process::id()), "password": "not-a-real-password",
            "anisette": "mac-ani.jkcoxson.com", "storage_dir": dir, "pairing_file": "", "bundle_id": "", "device_ip": "",
        });
        let req = std::ffi::CString::new(req.to_string()).unwrap();
        let out = unsafe {
            let p = super::hana_refresh(req.as_ptr(), no_code, std::ptr::null_mut());
            let s = std::ffi::CStr::from_ptr(p).to_str().unwrap().to_string();
            super::hana_refresh_free(p);
            s
        };
        println!("{out}");
        let res: serde_json::Value = serde_json::from_str(&out).unwrap();
        // "auth" = 애플이 앱은 받아들이고 계정만 거절. "blocked" 면 앱이 막힌 것, "login" 이면 인터넷·anisette 문제.
        assert_eq!(res["step"], "auth", "{out}");

        // 깃허브의 최신 값을 못 읽어도 로그인은 되므로 따로 본다.
        use isideload::auth::grandslam::{GrandSlam, latest_login_headers};
        let client = GrandSlam::build_reqwest_client(false, None).unwrap();
        let latest = tokio::runtime::Runtime::new().unwrap().block_on(latest_login_headers(&client));
        assert!(!latest.is_empty(), "apple-login/headers.json 을 못 읽음");
    }
}
