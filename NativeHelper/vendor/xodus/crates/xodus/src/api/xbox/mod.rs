use crate::models::live::ExchangeUserTokenOutcome;
use crate::models::secrets::{LegacyToken, Token};
use crate::models::soap;
use crate::models::xbox::XstsResponse;

pub mod auth;
pub mod title;
pub use auth::{authenticate_xbox_user, get_xsts_auth_header, request_xsts_token};

pub async fn run(
    client: &reqwest::Client,
    dev_token: LegacyToken,
    legacy: LegacyToken,
    username: String,
    relying_party: &str,
) -> Result<XstsResponse, std::io::Error> {
    let failed = || std::io::Error::other("Xbox authentication failed");
    let user_token = crate::api::live::exchange_user_token(
        client,
        legacy,
        username,
        dev_token,
        None,
        Some("Silent".to_string()),
        "{d6d5a677-0872-4ab0-9442-bb792fce85c5}".to_string(),
        &[(
            "user.auth.xboxlive.com".to_owned(),
            Some(soap::PolicyReference::mbi_ssl()),
        )],
    )
    .await
    .map_err(|_| failed())?;

    let user_token: Token = match user_token {
        ExchangeUserTokenOutcome::Fault(_) => return Err(failed()),
        ExchangeUserTokenOutcome::Issued(
            soap::BodyContent::RequestSecurityTokenResponseCollection(collection),
        ) => {
            let token = collection
                .security_tokens
                .into_iter()
                .next()
                .ok_or_else(failed)?;
            token.into()
        }
        ExchangeUserTokenOutcome::Issued(soap::BodyContent::RequestSecurityTokenResponse(
            token,
        )) => (*token).into(),
        _ => return Err(failed()),
    };
    let Token::Compact(user_token) = user_token else {
        return Err(failed());
    };
    let resp = authenticate_xbox_user(client, user_token)
        .await
        .map_err(|_| failed())?;

    request_xsts_token(client, resp.token, relying_party)
        .await
        .map_err(|_| failed())
}
