//! A bounded stdout schema is the only data crossing into the Swift app.
//! No logger, token serialization, secret file backend, or CLI license dump.
use futures_util::FutureExt;
use serde::Serialize;
use std::panic::AssertUnwindSafe;
use xodus::tokens::TokenManager;
use xodus::models::secrets::{LegacyToken, Token, User};
use xodus::tokens::store::TokenStoreError;
mod acquire;
mod signed_package;
mod bridge;
mod license;
mod package;
mod webview;
mod login;

mod game;
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Reply {
    schema: u8,
    status: &'static str,
    signed_in: bool,
    gamertag: Option<String>,
    entitlement: &'static str,
    available_version: Option<String>,
    available_revision: Option<String>,
    error_code: Option<&'static str>,
}
impl Reply {
    fn signed_out() -> Self { Self { schema:1, status:"ok", signed_in:false, gamertag:None, entitlement:"unknown", available_version:None, available_revision:None, error_code:None } }
    fn failure(code: &'static str) -> Self { let mut r = Self::signed_out(); r.status="error"; r.error_code=Some(code); r }
    fn signed_in() -> Self {
        Self { signed_in: true, ..Self::signed_out() }
    }
    fn signed_in_failure(code: &'static str) -> Self {
        Self { signed_in: true, ..Self::failure(code) }
    }
}

async fn add_optional_profile(
    mut reply: Reply,
    lookup: impl std::future::Future<Output = Result<Option<String>, std::io::Error>>,
) -> Reply {
    if let Ok(Ok(Ok(tag))) = tokio::time::timeout(
        std::time::Duration::from_secs(5),
        AssertUnwindSafe(lookup).catch_unwind(),
    ).await {
        reply.gamertag = tag.filter(|s| s.len() <= 256 && !s.chars().any(char::is_control));
    }
    reply
}
#[tokio::main]
async fn main() {
    // Upstream panics may include response contents. Never emit their payload.
    std::panic::set_hook(Box::new(|_| {}));
    let command = std::env::args().nth(1).unwrap_or_default();
    if command == "install" {
        let stage=std::env::args().nth(2).unwrap_or_default();
        let game = match game::Game::parse(&std::env::args().nth(3).unwrap_or_default()) { Ok(g)=>g,Err(_)=>{println!("{{\"schema\":1,\"type\":\"error\",\"code\":\"INSTALL_FAILED\"}}");std::process::exit(1)} };
        let mode=std::env::args().nth(4).unwrap_or_else(||"tested".into());
        let requested=std::env::args().nth(5).unwrap_or_else(||game.baseline().into());
        if !matches!(mode.as_str(),"tested"|"experimental") || game.validate_install(&requested,mode=="experimental").is_err() {
            println!("{{\"schema\":1,\"type\":\"error\",\"code\":\"INSTALL_FAILED\"}}");std::process::exit(1);
        }
        let result=AssertUnwindSafe(acquire::install(std::path::Path::new(&stage), game,mode=="experimental",&requested)).catch_unwind().await;
        if !matches!(result,Ok(Ok(()))) {
            let code=match result { Ok(Err(e))=>match e.to_string().as_str() {
                "BEDROCK_VERSION_TOO_OLD"=>"BEDROCK_VERSION_TOO_OLD",
                "BEDROCK_COMPATIBILITY_UNVERIFIED"=>"BEDROCK_COMPATIBILITY_UNVERIFIED",
                "BEDROCK_PACKAGE_INTEGRITY_UNVERIFIED"=>"BEDROCK_PACKAGE_INTEGRITY_UNVERIFIED",
                "PACKAGE_VERSION_CHANGED"=>"PACKAGE_VERSION_CHANGED",
                "SECURE_DOWNLOAD_UNAVAILABLE"=>"SECURE_DOWNLOAD_UNAVAILABLE",
                "PACKAGE_DOWNLOAD_UNAVAILABLE"=>"PACKAGE_DOWNLOAD_UNAVAILABLE",
                "PACKAGE_AUTHENTICITY_FAILED"=>"PACKAGE_AUTHENTICITY_FAILED",
                "PACKAGE_FORMAT_UNSUPPORTED"=>"PACKAGE_FORMAT_UNSUPPORTED",
                "PACKAGE_EXTRACTION_FAILED"=>"PACKAGE_EXTRACTION_FAILED",
                "TESTED_PACKAGE_UNAVAILABLE"=>"TESTED_PACKAGE_UNAVAILABLE",
                "PACKAGE_XBOX_AUTH_FAILED"=>"PACKAGE_XBOX_AUTH_FAILED",
                "PACKAGE_LOOKUP_FAILED"=>"PACKAGE_LOOKUP_FAILED",
                "PACKAGE_METADATA_UNAVAILABLE"=>"PACKAGE_METADATA_UNAVAILABLE",
                _=>"INSTALL_FAILED"
            },_=>"INSTALL_FAILED" };
            println!("{}",serde_json::json!({"schema":1,"type":"error","code":code}));std::process::exit(1);
        } return;
    }
    #[cfg(feature="bootstrap-pins")]
    if command == "bedrock-review-download" {
        let out = std::env::args().nth(2).unwrap_or_default();
        let result = AssertUnwindSafe(package::review_download(std::path::Path::new(&out))).catch_unwind().await;
        if !matches!(result, Ok(Ok(()))) { println!("{{\"schema\":1,\"code\":\"PACKAGE_REVIEW_FAILED\"}}"); std::process::exit(1); }
        return;
    }
    #[cfg(feature="bootstrap-pins")]
    if command == "package-audit" {
        let result = AssertUnwindSafe(package::audit_bedrock(std::env::args().nth(2).as_deref())).catch_unwind().await;
        if !matches!(result, Ok(Ok(()))) { println!("{{\"schema\":1,\"code\":\"PACKAGE_AUDIT_FAILED\"}}"); std::process::exit(1); }
        return;
    }
    if command == "package-probe" {
        let game=match game::Game::parse(&std::env::args().nth(2).unwrap_or_default()) {Ok(game)=>game,Err(_)=>std::process::exit(1)};
        let output=std::env::args().nth(3).unwrap_or_default();
        let full=std::env::args().nth(4).as_deref()==Some("full");
        let result=AssertUnwindSafe(package::probe_retail_header(game,std::path::Path::new(&output),full)).catch_unwind().await;
        if !matches!(result,Ok(Ok(()))) {println!("{{\"schema\":1,\"code\":\"PACKAGE_PROBE_FAILED\"}}");std::process::exit(1)}
        return;
    }
    if command == "bedrock-service" {
        let root = std::env::args().nth(2).unwrap_or_default();
        let _ = AssertUnwindSafe(bedrock_account_service::run(std::path::Path::new(&root))).catch_unwind().await;
        return;
    }
    #[cfg(feature="bootstrap-pins")]
    if command == "sdk-public-audit" {
        let args:Vec<_>=std::env::args().collect();
        if args.len()!=4 || acquire::extract_public_signing_keys(std::path::Path::new(&args[2]),std::path::Path::new(&args[3])).is_err(){std::process::exit(1)};return;
    }
    if command == "sdk-headers" {
        let args:Vec<_>=std::env::args().collect();
        if args.len()!=4 || acquire::extract_headers(std::path::Path::new(&args[2]),std::path::Path::new(&args[3])).is_err(){std::process::exit(1)}; return;
    }
    if command == "sdk-test" {
        let args:Vec<_>=std::env::args().collect();
        if args.len()!=4 || acquire::extract_sdk(std::path::Path::new(&args[2]),std::path::Path::new(&args[3])).is_err(){std::process::exit(1)}; return;
    }
    if command == "bridge" { let _ = bridge::run(); return; }
    let reply = AssertUnwindSafe(run(&command, &std::env::args().nth(2).unwrap_or_else(||"dungeons2".into()))).catch_unwind().await.unwrap_or_else(|_| Reply::failure("MICROSOFT_SERVICE_FAILED"));
    println!("{}", serde_json::to_string(&reply).unwrap());
}
async fn run(command: &str, game_id: &str) -> Reply {
    let game = match game::Game::parse(game_id) { Ok(g)=>g,Err(_)=>return Reply::failure("COMMAND_INVALID") };
    if !matches!(command, "status" | "login" | "logout" | "check" | "authorize") { return Reply::failure("COMMAND_INVALID"); }
    if xodus::secrets::init_secrets().is_err() { return Reply::failure("KEYCHAIN_UNAVAILABLE"); }
    let tokens = TokenManager::with_keychain_and_memory();
    if command == "logout" {
        return match tokens.remove_user_session() {
            Ok(()) => Reply::signed_out(),
            Err(_) => Reply::failure("SIGN_OUT_FAILED"),
        };
    }
    if command == "status" {
        return match stored_user_session(&tokens) {
            Ok(_) => Reply::signed_in(),
            Err("SIGN_IN_REQUIRED") => Reply::signed_out(),
            Err(code) => Reply::failure(code),
        };
    }
    let client = match reqwest::Client::builder().https_only(true).timeout(std::time::Duration::from_secs(60)).user_agent("MinecraftMacLauncher/0.1").build() {
        Ok(c) => c, Err(_) => return Reply::failure("NETWORK_UNAVAILABLE")
    };
    if command == "login" {
        xodus::tokens::device::ensure_device_credentials(&client, &tokens).await;
        let Ok(Token::Legacy(device)) = tokens.get_device_sts_token() else { return Reply::failure("DEVICE_AUTH_REQUIRED"); };
        if let Err(code) = login::run(&client, &tokens, device.clone()) { return Reply::failure(code); }
        let (identity, user) = match stored_user_session(&tokens) {
            Ok(session) => session,
            Err(code) => return Reply::failure(code),
        };
        let profile = async {
            let xbox = xodus::api::xbox::run(&client, device, user, identity.username, "http://xboxlive.com").await?;
            Ok(xbox.gamertag().map(str::to_owned))
        };
        return add_optional_profile(Reply::signed_in(), profile).await;
    }
    if let Err(code) = stored_user_session(&tokens) { return Reply::failure(code); }
    xodus::tokens::device::ensure_device_credentials(&client, &tokens).await;
    if !matches!(tokens.get_device_sts_token(), Ok(Token::Legacy(_))) {
        return Reply::signed_in_failure("DEVICE_AUTH_REQUIRED");
    }
    let content_id = if command == "authorize" {
        game.content_id().to_owned()
    } else {
        match package::get_content_id(&client, game.store_id().to_owned(), Some("neutral".into())).await {
            Ok(id) => id,
            Err(_) => return Reply::signed_in_failure("STORE_LOOKUP_FAILED"),
        }
    };
    // Real content license authorization comes BEFORE package lookup. No game/CDN downloads here.
    if license::get_license(&client, &tokens, content_id.clone(), "neutral".into()).await.is_err() {
        return Reply::signed_in_failure("ENTITLEMENT_NOT_CONFIRMED");
    }
    let verified = Reply { entitlement: "verified", ..Reply::signed_in() };
    if command == "authorize" { return verified; }
    let package = match package::get_packages(&client, &tokens, content_id).await {
        Ok(package) => package,
        Err(error) => return Reply::signed_in_failure(error.code()),
    };
    let (version, revision) = match package::normalize_version(&package.version) {
        Ok(version) => version,
        Err(_) => return Reply::signed_in_failure("PACKAGE_VERSION_INVALID"),
    };
    Reply { available_version: Some(version), available_revision: revision, ..verified }
}

fn stored_user_session(tokens: &TokenManager) -> Result<(User, LegacyToken), &'static str> {
    let store_error = |error| match error {
        TokenStoreError::NotFound => "SIGN_IN_REQUIRED",
        _ => "KEYCHAIN_UNAVAILABLE",
    };
    let identity = tokens.get_user().map_err(store_error)?;
    let Token::Legacy(token) = tokens.get_user_sts_token().map_err(store_error)? else {
        return Err("SIGN_IN_REQUIRED");
    };
    Ok((identity, token))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn xbox_profile_failure_does_not_fail_microsoft_sign_in() {
        let reply = add_optional_profile(Reply::signed_in(), async {
            Err(std::io::Error::other("Xbox profile unavailable"))
        }).await;
        assert_eq!(reply.status, "ok");
        assert!(reply.signed_in);
        assert!(reply.gamertag.is_none());
        assert_eq!(reply.entitlement, "unknown");
        assert!(reply.available_version.is_none());
    }
    #[test]
    fn failure_is_unknown_not_a_license() {
        let reply = Reply::failure("ENTITLEMENT_NOT_CONFIRMED");
        assert_eq!(reply.entitlement, "unknown");
        assert!(reply.available_version.is_none());
    }
    #[test]
    fn reply_has_only_allowlisted_fields() {
        let json = serde_json::to_value(Reply::signed_out()).unwrap();
        let keys: std::collections::BTreeSet<_> = json.as_object().unwrap().keys().map(String::as_str).collect();
        assert_eq!(keys, ["schema", "status", "signedIn", "gamertag", "entitlement", "availableVersion", "availableRevision", "errorCode"].into_iter().collect());
    }
}
