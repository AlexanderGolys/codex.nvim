//! Entrypoint for the provider-neutral chat frontend.
//!
//! The binary is intentionally only a UI process. If bridge environment
//! variables are present it connects to a host adapter; otherwise it renders a
//! small demo transcript so the frontend can be developed independently.

mod app;
mod bridge;
mod input;
mod protocol;
mod settings;
mod terminal;
mod ui;

use anyhow::Result;
use app::App;
use bridge::Bridge;
use input::{spawn_input_loop, InputEvent};
use protocol::ClientEvent;
use settings::StartupSettings;
use tokio::sync::mpsc;
use tokio::time::{self, Duration};

#[tokio::main]
async fn main() -> Result<()> {
    let startup = StartupSettings::from_args();
    let mut app = App::new();

    // The bridge is optional so the TUI can be run directly during development.
    let mut bridge = Bridge::connect_from_env().await?;
    if bridge.is_none() {
        app.load_demo();
    }

    let mut terminal = terminal::TerminalSession::start(startup.terminal_mode)?;
    let (input_tx, mut input_rx) = mpsc::channel::<InputEvent>(64);
    spawn_input_loop(input_tx);

    // Announce frontend capabilities before accepting host-driven UI events.
    if let Some(bridge) = bridge.as_mut() {
        bridge.send(ClientEvent::hello()).await?;
    }

    // Draw, terminal input, and host messages all feed the same frontend state.
    let mut tick = time::interval(Duration::from_millis(80));
    while !app.should_quit {
        terminal.draw(&mut app)?;

        tokio::select! {
            _ = tick.tick() => {}
            Some(event) = input_rx.recv() => {
                if let Some(intent) = app.handle_input(event) {
                    if let Some(bridge) = bridge.as_mut() {
                        bridge.send(intent).await?;
                    }
                }
            }
            message = async {
                match bridge.as_mut() {
                    Some(bridge) => bridge.recv().await,
                    None => std::future::pending().await,
                }
            } => {
                match message {
                    Some(Ok(event)) => app.apply_host_event(event),
                    Some(Err(err)) => app.show_error(err.to_string()),
                    None => {
                        bridge = None;
                        app.set_disconnected();
                    }
                }
            }
        }
    }

    Ok(())
}
