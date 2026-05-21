//! Generic bridge protocol between a host adapter and the TUI frontend.
//!
//! The protocol intentionally describes visible UI state and user intent only.
//! Provider-specific objects, thread ids, raw app-server items, and backend
//! debug state belong in host adapters, not in this crate.

use serde::{Deserialize, Serialize};
use serde_json::Value;

pub const PROTOCOL_VERSION: u8 = 1;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Envelope<T> {
    pub v: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seq: Option<u64>,
    pub kind: String,
    #[serde(default)]
    pub payload: T,
}

impl<T> Envelope<T> {
    pub fn new(kind: impl Into<String>, payload: T) -> Self {
        Self {
            v: PROTOCOL_VERSION,
            seq: None,
            kind: kind.into(),
            payload,
        }
    }
}

pub type RawEnvelope = Envelope<Value>;

/// One visible transcript item.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    pub kind: EntryKind,
    #[serde(default)]
    pub role: Option<MessageRole>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub streaming: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum EntryKind {
    Message,
    Activity,
    Notice,
    Divider,
    Attachment,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum MessageRole {
    User,
    Assistant,
    System,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct EntryPatch {
    pub id: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub text: Option<String>,
    #[serde(default)]
    pub append_text: Option<String>,
    #[serde(default)]
    pub streaming: Option<bool>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
pub struct StatusState {
    #[serde(default)]
    pub provider: Option<String>,
    #[serde(default)]
    pub mode: Option<String>,
    #[serde(default)]
    pub state: Option<String>,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub safety: Option<String>,
    #[serde(default)]
    pub context: Option<String>,
    #[serde(default)]
    pub project: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ComposerState {
    pub enabled: bool,
    #[serde(default)]
    pub placeholder: Option<String>,
    #[serde(default)]
    pub mode: ComposerMode,
    #[serde(default)]
    pub modes: Vec<ComposerMode>,
}

impl Default for ComposerState {
    fn default() -> Self {
        Self {
            enabled: true,
            placeholder: Some("Message agent".to_string()),
            mode: ComposerMode::Send,
            modes: vec![ComposerMode::Send, ComposerMode::Steer, ComposerMode::Queue],
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CompletionItem {
    pub label: String,
    #[serde(default)]
    pub detail: Option<String>,
    #[serde(default)]
    pub insert_text: Option<String>,
    #[serde(default)]
    pub value: Value,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum ComposerMode {
    #[default]
    Send,
    Steer,
    Queue,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct QueueItem {
    pub id: String,
    pub text: String,
    pub state: QueueState,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum QueueState {
    Draft,
    Queued,
    Sending,
    Sent,
    Failed,
    Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Picker {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub items: Vec<PickerItem>,
    #[serde(default)]
    pub selected: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PickerItem {
    pub label: String,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub status: Option<String>,
    #[serde(default)]
    pub value: Value,
}

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
pub struct ResetPayload {
    #[serde(default)]
    pub entries: Vec<Entry>,
    #[serde(default)]
    pub status: StatusState,
    #[serde(default)]
    pub composer: ComposerState,
    #[serde(default)]
    pub queue: Vec<QueueItem>,
    #[serde(default)]
    pub picker: Option<Picker>,
    #[serde(default)]
    pub completions: Vec<CompletionItem>,
}

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
pub struct EntryIdPayload {
    pub id: String,
}

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
pub struct NoticePayload {
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HostEvent {
    Reset(ResetPayload),
    EntryAppend(Entry),
    EntryPatch(EntryPatch),
    EntryFinish(EntryIdPayload),
    EntryRemove(EntryIdPayload),
    StatusSet(StatusState),
    ComposerSet(ComposerState),
    CompletionsSet(Vec<CompletionItem>),
    QueueSet(Vec<QueueItem>),
    QueuePatch(Vec<QueueItem>),
    PickerOpen(Picker),
    Notice(NoticePayload),
}

impl HostEvent {
    /// Parse a raw envelope into a typed host-to-TUI event.
    pub fn from_raw(raw: RawEnvelope) -> serde_json::Result<Option<Self>> {
        let event = match raw.kind.as_str() {
            "reset" => Some(Self::Reset(serde_json::from_value(raw.payload)?)),
            "entry_append" => Some(Self::EntryAppend(serde_json::from_value(raw.payload)?)),
            "entry_patch" => Some(Self::EntryPatch(serde_json::from_value(raw.payload)?)),
            "entry_finish" => Some(Self::EntryFinish(serde_json::from_value(raw.payload)?)),
            "entry_remove" => Some(Self::EntryRemove(serde_json::from_value(raw.payload)?)),
            "status_set" => Some(Self::StatusSet(serde_json::from_value(raw.payload)?)),
            "composer_set" => Some(Self::ComposerSet(serde_json::from_value(raw.payload)?)),
            "completions_set" => Some(Self::CompletionsSet(serde_json::from_value(raw.payload)?)),
            "queue_set" => Some(Self::QueueSet(serde_json::from_value(raw.payload)?)),
            "queue_patch" => Some(Self::QueuePatch(serde_json::from_value(raw.payload)?)),
            "picker_open" => Some(Self::PickerOpen(serde_json::from_value(raw.payload)?)),
            "notice" => Some(Self::Notice(serde_json::from_value(raw.payload)?)),
            _ => None,
        };
        Ok(event)
    }
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct HelloPayload {
    pub client: String,
    pub protocol_version: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub token: Option<String>,
    pub capabilities: Vec<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct TextPayload {
    pub text: String,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct QueueEditPayload {
    pub id: String,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct PickPayload {
    pub picker_id: String,
    pub value: Value,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct ActionPayload {
    pub name: String,
    #[serde(default)]
    pub value: Value,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[allow(dead_code)]
pub enum ClientEvent {
    Hello(HelloPayload),
    Submit(TextPayload),
    Steer(TextPayload),
    QueueAdd(TextPayload),
    QueueRemove(QueueEditPayload),
    QueueReorder { from: usize, to: usize },
    Interrupt,
    Pick(PickPayload),
    Action(ActionPayload),
    Close,
}

impl ClientEvent {
    /// Build the initial capability announcement sent after connecting to a host.
    pub fn hello() -> Self {
        Self::Hello(HelloPayload {
            client: "codex-ide-tui".to_string(),
            protocol_version: PROTOCOL_VERSION,
            token: std::env::var("CODEX_IDE_BRIDGE_TOKEN").ok(),
            capabilities: vec![
                "entries".to_string(),
                "composer_modes".to_string(),
                "queue".to_string(),
                "picker".to_string(),
                "static_completions".to_string(),
                "statusline".to_string(),
            ],
        })
    }

    /// Convert a typed TUI-to-host intent into a raw bridge envelope.
    pub fn into_raw(self) -> serde_json::Result<RawEnvelope> {
        match self {
            Self::Hello(payload) => raw("hello", payload),
            Self::Submit(payload) => raw("submit", payload),
            Self::Steer(payload) => raw("steer", payload),
            Self::QueueAdd(payload) => raw("queue_add", payload),
            Self::QueueRemove(payload) => raw("queue_remove", payload),
            Self::QueueReorder { from, to } => raw(
                "queue_reorder",
                serde_json::json!({ "from": from, "to": to }),
            ),
            Self::Interrupt => raw("interrupt", serde_json::json!({})),
            Self::Pick(payload) => raw("pick", payload),
            Self::Action(payload) => raw("action", payload),
            Self::Close => raw("close", serde_json::json!({})),
        }
    }
}

fn raw(kind: &str, payload: impl Serialize) -> serde_json::Result<RawEnvelope> {
    Ok(RawEnvelope::new(kind, serde_json::to_value(payload)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_entry_append_event() {
        let raw = RawEnvelope::new(
            "entry_append",
            serde_json::json!({
                "id": "a1",
                "kind": "message",
                "role": "assistant",
                "text": "hello",
                "streaming": true
            }),
        );

        let event = HostEvent::from_raw(raw).unwrap().unwrap();
        assert_eq!(
            event,
            HostEvent::EntryAppend(Entry {
                id: "a1".to_string(),
                kind: EntryKind::Message,
                role: Some(MessageRole::Assistant),
                title: None,
                status: None,
                text: "hello".to_string(),
                streaming: true,
            })
        );
    }

    #[test]
    fn serializes_submit_intent_with_protocol_envelope() {
        let raw = ClientEvent::Submit(TextPayload {
            text: "hi".to_string(),
        })
        .into_raw()
        .unwrap();

        assert_eq!(raw.v, PROTOCOL_VERSION);
        assert_eq!(raw.kind, "submit");
        assert_eq!(raw.payload["text"], "hi");
    }
}
