//! Blocking Crossterm input collection.
//!
//! Crossterm event reads are blocking, so this module owns a small thread that
//! forwards key and resize events into Tokio via a channel.

use crossterm::event::{self, Event, KeyEventKind};
use tokio::sync::mpsc;

#[derive(Debug, Clone)]
pub enum InputEvent {
    Key(crossterm::event::KeyEvent),
    Resize,
}

/// Spawn the terminal input reader and forward relevant events to the main loop.
pub fn spawn_input_loop(tx: mpsc::Sender<InputEvent>) {
    std::thread::spawn(move || loop {
        let Ok(event) = event::read() else {
            break;
        };

        let input = match event {
            Event::Key(key) if key.kind == KeyEventKind::Press => Some(InputEvent::Key(key)),
            Event::Resize(_, _) => Some(InputEvent::Resize),
            _ => None,
        };

        if let Some(input) = input {
            if tx.blocking_send(input).is_err() {
                break;
            }
        }
    });
}
