//! Frontend settings and runtime setting metadata.

use crate::terminal::TerminalMode;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StartupSettings {
    pub terminal_mode: TerminalMode,
}

impl StartupSettings {
    pub fn from_args() -> Self {
        let embedded = std::env::args().any(|arg| arg == "--embedded");
        Self {
            terminal_mode: if embedded {
                TerminalMode::Embedded
            } else {
                TerminalMode::Fullscreen
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuntimeSettings {
    pub message_margin: u16,
}

impl Default for RuntimeSettings {
    fn default() -> Self {
        Self { message_margin: 0 }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RuntimeSettingId {
    MessageMargin,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuntimeSettingRow {
    pub id: RuntimeSettingId,
    pub label: &'static str,
    pub value: String,
    pub help: &'static str,
}

impl RuntimeSettings {
    pub fn rows(&self) -> Vec<RuntimeSettingRow> {
        vec![RuntimeSettingRow {
            id: RuntimeSettingId::MessageMargin,
            label: "Message margin",
            value: self.message_margin.to_string(),
            help: "Left/Right changes by one cell.",
        }]
    }

    pub fn increase(&mut self, id: RuntimeSettingId) {
        match id {
            RuntimeSettingId::MessageMargin => {
                self.message_margin = self.message_margin.saturating_add(1);
            }
        }
    }

    pub fn decrease(&mut self, id: RuntimeSettingId) {
        match id {
            RuntimeSettingId::MessageMargin => {
                self.message_margin = self.message_margin.saturating_sub(1);
            }
        }
    }
}
