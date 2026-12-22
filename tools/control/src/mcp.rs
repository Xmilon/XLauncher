//! The iPhone's screen as tools for Claude: an MCP server over HTTP on 127.0.0.1. XLauncher runs it on the iPhone itself
//! (ios.rs), so an agent on the iPhone needs no computer. `phone-control mcp PORT` runs the same server on a PC, to test it.
//! Every app on the iPhone can reach 127.0.0.1, so each request needs the token.

use crate::{Any, Phone, run_lines};
use base64::Engine;
use serde_json::{Value, json};
use std::time::Duration;
use tokio::{io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader}, net::{TcpListener, TcpStream}, time::timeout};

const LONGEST: u64 = 1 << 20;

fn shared() -> Value { serde_json::from_str(include_str!("tools.json")).unwrap() }

pub async fn run(port: u16, token: &str, connect: impl AsyncFn() -> Result<Phone, Any>, note: impl Fn(&str)) -> Result<(), Any> {
    let listener = TcpListener::bind(("127.0.0.1", port)).await?;
    // One request at a time: the iPhone has one screen.
    loop {
        let (socket, _) = listener.accept().await?;
        let mut socket = BufReader::new(socket);
        // An unused connection must not hold up the next one.
        let Ok(Ok((status, body))) = timeout(Duration::from_secs(5), request(&mut socket, token)).await else { continue };
        let (status, body) = match body {
            None => (status, String::new()),
            Some(request) => match answer(&request, &connect, &note).await {
                Some(reply) => (status, reply.to_string()),
                None => ("202 Accepted", String::new()),
            },
        };
        let head = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
        let _ = socket.write_all((head + &body).as_bytes()).await;
        let _ = socket.shutdown().await;
    }
}

/// The status to answer with, and the JSON when the request may be answered.
async fn request(socket: &mut BufReader<TcpStream>, token: &str) -> Result<(&'static str, Option<Value>), Any> {
    let mut head = (&mut *socket).take(LONGEST);
    let mut first = String::new();
    head.read_line(&mut first).await?;
    let (mut length, mut allowed, mut browser) = (0u64, false, false);
    loop {
        let mut line = String::new();
        if head.read_line(&mut line).await? == 0 { return Err("The request ended early.".into()); }
        let Some((name, value)) = line.trim_end().split_once(':') else { break };
        let value = value.trim();
        match name.to_ascii_lowercase().as_str() {
            "content-length" => length = value.parse()?,
            "authorization" => allowed = !token.is_empty() && value.strip_prefix("Bearer ") == Some(token),
            "origin" => browser = true, // a web page, which has no business here
            _ => {}
        }
    }
    if length > LONGEST { return Ok(("413 Content Too Large", None)); }
    let mut body = vec![0; length as usize];
    socket.read_exact(&mut body).await?;
    Ok(match first.split_whitespace().take(2).collect::<Vec<_>>()[..] {
        _ if !allowed || browser => ("401 Unauthorized", None),
        ["POST", "/mcp"] => match serde_json::from_slice(&body) { Ok(json) => ("200 OK", Some(json)), Err(_) => ("400 Bad Request", None) },
        [_, "/mcp"] => ("405 Method Not Allowed", None),
        _ => ("404 Not Found", None),
    })
}

async fn answer(request: &Value, connect: &impl AsyncFn() -> Result<Phone, Any>, note: &impl Fn(&str)) -> Option<Value> {
    let id = request.get("id")?; // without one it is a notification
    let params = &request["params"];
    let result = match request["method"].as_str() {
        Some("initialize") => json!({"protocolVersion": params["protocolVersion"].as_str().unwrap_or("2025-06-18"),
            "capabilities": {"tools": {}}, "serverInfo": {"name": "iphone", "version": "1.0.0"}}),
        Some("tools/list") => json!({"tools": shared()["tools"]}),
        Some("tools/call") => {
            let (worked, content) = call(params, connect, note).await;
            json!({"content": content, "isError": !worked})
        }
        Some("ping") => json!({}),
        _ => return Some(json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": "Method not found"}})),
    };
    Some(json!({"jsonrpc": "2.0", "id": id, "result": result}))
}

/// The commands of a call, or why they cannot run.
fn commands(params: &Value) -> Result<Vec<String>, String> {
    match params["name"].as_str() {
        Some("screenshot") => return Ok(Vec::new()),
        Some("act") => {}
        other => return Err(format!("No such tool: {}", other.unwrap_or_default())),
    }
    let list = params["arguments"]["commands"].as_array().filter(|l| !l.is_empty()).ok_or("commands must be a list of texts.")?;
    let shared = shared();
    let allowed = shared["allowed"].as_array().unwrap();
    list.iter().map(|command| {
        let text = command.as_str().ok_or("commands must be a list of texts.")?;
        let name = text.split_whitespace().next().unwrap_or_default();
        if text.contains('\n') || !allowed.iter().any(|a| a == name) { return Err(format!("Not a command: {text}")); }
        Ok(text.to_string())
    }).collect()
}

async fn call(params: &Value, connect: &impl AsyncFn() -> Result<Phone, Any>, note: &impl Fn(&str)) -> (bool, Vec<Value>) {
    let text = |text: String| json!({"type": "text", "text": text});
    let mut lines = match commands(params) { Ok(lines) => lines, Err(e) => return (false, vec![text(e)]) };
    note(&if lines.is_empty() { "screenshot".to_string() } else { lines.join(", ") });
    let mut phone = match connect().await { Ok(phone) => phone, Err(e) => return (false, vec![text(format!("Could not reach the iPhone: {e}"))]) };
    if !lines.is_empty() { lines.push("still 1.5".into()); }
    let result = run_lines(&mut phone, &lines).await;
    let mut content = Vec::new();
    let said = std::mem::take(&mut phone.said);
    if !said.is_empty() { content.push(text(said)); }
    let mut worked = result.is_ok();
    if let Err(e) = result { content.push(text(e.to_string())); }
    // Also after a failure, to show where it stopped.
    match phone.small_picture().await {
        Ok(jpeg) => content.push(json!({"type": "image", "mimeType": "image/jpeg", "data": base64::engine::general_purpose::STANDARD.encode(jpeg)})),
        Err(e) => { worked = false; content.push(text(e.to_string())); }
    }
    phone.finish().await;
    (worked, content)
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn ask(port: u16, head: &str, body: &str) -> String {
        let mut socket = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
        socket.write_all(format!("{head}\r\nContent-Length: {}\r\n\r\n{body}", body.len()).as_bytes()).await.unwrap();
        let mut answer = String::new();
        socket.read_to_string(&mut answer).await.unwrap();
        answer
    }

    #[tokio::test]
    async fn answers_only_with_the_token() {
        let port = 17311;
        let server = run(port, "secret", async || Err("no iPhone".into()), |_| {});
        let good = "POST /mcp HTTP/1.1\r\nAuthorization: Bearer secret";
        let call = |name: &str, commands: Value| json!({"id": 1, "method": "tools/call", "params": {"name": name, "arguments": {"commands": commands}}}).to_string();
        let test = async {
            tokio::time::sleep(Duration::from_millis(100)).await;
            let list = r#"{"id":1,"method":"tools/list"}"#;
            assert!(ask(port, good, list).await.contains("\"act\""));
            for bad in ["POST /mcp HTTP/1.1", "POST /mcp HTTP/1.1\r\nAuthorization: Bearer secre", "POST /mcp HTTP/1.1\r\nAuthorization: Bearer secret\r\nOrigin: https://example.com"] {
                assert!(ask(port, bad, list).await.starts_with("HTTP/1.1 401"), "{bad}");
            }
            assert!(ask(port, &good.replace("POST", "GET"), "").await.starts_with("HTTP/1.1 405"));
            assert!(ask(port, good, r#"{"method":"notifications/initialized"}"#).await.starts_with("HTTP/1.1 202"));
            assert!(ask(port, good, "{").await.starts_with("HTTP/1.1 400"));
            for bad in [json!(["shot /etc/x"]), json!(["home\nshot /etc/x"]), json!([]), json!("home"), json!([3])] {
                let answer = ask(port, good, &call("act", bad.clone())).await;
                assert!(answer.contains("\"isError\":true") && !answer.contains("no iPhone"), "{bad}");
            }
            assert!(ask(port, good, &call("act", json!(["home"]))).await.contains("no iPhone"));
        };
        tokio::select! { _ = server => panic!("the server ended"), _ = test => {} }
    }
}
