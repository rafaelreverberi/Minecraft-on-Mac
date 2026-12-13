use crate::models::xbox::{
    UserAuthProperties, UserAuthRequest, XstsPropertyBag, XstsRequest, XstsResponse,
};

pub async fn authenticate_xbox_user(
    client: &reqwest::Client,
    rps_ticket: String,
) -> reqwest::Result<XstsResponse> {
    let result = request_user_authentication(client, &rps_ticket).await;
    if let Some(retry_ticket) = result
        .as_ref()
        .err()
        .and_then(|error| retry_delegation_ticket(error.status(), &rps_ticket))
    {
        return request_user_authentication(client, &retry_ticket).await;
    }
    result
}

// Xbox can reject the delegation prefix on compact JWE tickets. Keep the
// original wire format for existing tickets and retry only an HTTP 400.
fn retry_delegation_ticket(status: Option<reqwest::StatusCode>, ticket: &str) -> Option<String> {
    if status != Some(reqwest::StatusCode::BAD_REQUEST) {
        return None;
    }
    let value = ticket.strip_prefix("d=")?;
    let parts: Vec<_> = value.split('.').collect();
    let [header, _encrypted_key, iv, ciphertext, tag] = parts.as_slice() else {
        return None;
    };
    if !header.starts_with("eyJ")
        || iv.is_empty()
        || ciphertext.is_empty()
        || tag.is_empty()
        || !parts.iter().all(|part| {
            part.bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
        })
    {
        return None;
    }
    Some(format!("t={value}"))
}

async fn request_user_authentication(
    client: &reqwest::Client,
    rps_ticket: &str,
) -> reqwest::Result<XstsResponse> {
    let body = UserAuthRequest {
        relying_party: "http://auth.xboxlive.com".to_string(),
        token_type: "JWT".to_string(),
        properties: UserAuthProperties {
            auth_method: "RPS".to_string(),
            site_name: "user.auth.xboxlive.com".to_string(),
            rps_ticket: rps_ticket.to_owned(),
        },
    };

    let resp = client
        .post("https://user.auth.xboxlive.com/user/authenticate")
        .header("Content-Type", "application/json")
        .header("x-xbl-contract-version", "1")
        .json(&body)
        .send()
        .await?
        .error_for_status()?;

    resp.json().await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_rejected_compact_jwe_delegation_tickets_are_retried() {
        let rejected = Some(reqwest::StatusCode::BAD_REQUEST);
        let ticket = "d=eyJhbGciOiJkaXIifQ..encoded-iv.encoded_body.encoded_tag";
        assert_eq!(
            retry_delegation_ticket(rejected, ticket),
            Some(ticket.replacen("d=", "t=", 1))
        );
        assert!(retry_delegation_ticket(Some(reqwest::StatusCode::UNAUTHORIZED), ticket).is_none());
        for ticket in [
            "d=legacy",
            "t=eyJfoo.key.iv.body.tag",
            "d=eyJfoo.key.iv.body",
            "d=eyJfoo.key..body.tag",
            "d=eyJfoo.key.iv.bo%dy.tag",
        ] {
            assert!(retry_delegation_ticket(rejected, ticket).is_none());
        }
    }
}

pub async fn request_xsts_token(
    client: &reqwest::Client,
    token: String,
    relying_party: &str,
) -> reqwest::Result<XstsResponse> {
    let body = XstsRequest {
        relying_party: Some(relying_party.to_string()),
        token_type: Some("JWT".to_string()),
        properties: XstsPropertyBag {
            user_tokens: Some(vec![token]),
            sandbox_id: Some("RETAIL".to_string()),
            delegation_token: None,
            service_token: None,
        },
    };

    let resp = client
        .post("https://xsts.auth.xboxlive.com/xsts/authorize")
        .header("Content-Type", "application/json")
        .header("x-xbl-contract-version", "1")
        .json(&body)
        .send()
        .await?
        .error_for_status()?;

    resp.json().await
}

pub fn get_xsts_auth_header(xsts: XstsResponse) -> Result<String, std::io::Error> {
    let uhs = xsts
        .user_hash()
        .ok_or_else(|| std::io::Error::other("XSTS response missing user hash"))?;
    Ok(format!("XBL3.0 x={uhs};{}", xsts.token))
}
