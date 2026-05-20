//! Local TCP bridge used when the TUI is driven by a host adapter.
//!
//! Terminal stdin/stdout are reserved for Crossterm/Ratatui rendering, so host
//! protocol messages travel over a separate newline-delimited JSON socket.

use crate::protocol::{ClientEvent, HostEvent, RawEnvelope};
use anyhow::{Context, Result};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::tcp::{OwnedReadHalf, OwnedWriteHalf};
use tokio::net::TcpStream;

pub struct Bridge {
    reader: BufReader<OwnedReadHalf>,
    writer: OwnedWriteHalf,
}

impl Bridge {
    /// Connect to the host bridge described by CODEX_IDE_BRIDGE_* env vars.
    pub async fn connect_from_env() -> Result<Option<Self>> {
        let Some(port) = std::env::var("CODEX_IDE_BRIDGE_PORT").ok() else {
            return Ok(None);
        };

        let host =
            std::env::var("CODEX_IDE_BRIDGE_HOST").unwrap_or_else(|_| "127.0.0.1".to_string());
        let stream = TcpStream::connect(format!("{host}:{port}"))
            .await
            .with_context(|| format!("failed to connect to bridge at {host}:{port}"))?;
        let (read, write) = stream.into_split();

        Ok(Some(Self {
            reader: BufReader::new(read),
            writer: write,
        }))
    }

    /// Receive one host event. `None` means the host closed the bridge.
    pub async fn recv(&mut self) -> Option<Result<HostEvent>> {
        let mut line = String::new();
        match self.reader.read_line(&mut line).await {
            Ok(0) => None,
            Ok(_) => Some(parse_host_event(&line)),
            Err(err) => Some(Err(err.into())),
        }
    }

    /// Send one user-intent event to the host.
    pub async fn send(&mut self, event: ClientEvent) -> Result<()> {
        let raw = event.into_raw()?;
        let mut line = serde_json::to_string(&raw)?;
        line.push('\n');
        self.writer.write_all(line.as_bytes()).await?;
        self.writer.flush().await?;
        Ok(())
    }
}

fn parse_host_event(line: &str) -> Result<HostEvent> {
    let raw: RawEnvelope =
        serde_json::from_str(line.trim_end()).context("invalid bridge envelope")?;
    HostEvent::from_raw(raw)
        .context("invalid bridge payload")?
        .context("unknown bridge event kind")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_status_event() {
        let event = parse_host_event(
            r#"{"v":1,"kind":"status_set","payload":{"provider":"codex","state":"running"}}"#,
        )
        .unwrap();

        match event {
            HostEvent::StatusSet(status) => {
                assert_eq!(status.provider.as_deref(), Some("codex"));
                assert_eq!(status.state.as_deref(), Some("running"));
            }
            _ => panic!("expected status event"),
        }
    }
}
