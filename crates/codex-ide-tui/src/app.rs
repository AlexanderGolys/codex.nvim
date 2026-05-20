//! Frontend state and user-intent handling.
//!
//! `App` is the provider-neutral model behind the TUI. It stores visible chat
//! state and translates terminal key events into generic host intents. It does
//! not know Codex, OpenClaw, app-server threads, or provider-specific schemas.

use crate::input::InputEvent;
use crate::protocol::{
    ClientEvent, ComposerMode, ComposerState, Entry, EntryKind, EntryPatch, HostEvent, MessageRole,
    NoticePayload, Picker, QueueItem, StatusState, TextPayload,
};
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use tui_textarea::TextArea;

pub struct App {
    /// Visible transcript entries in display order.
    pub entries: Vec<Entry>,
    /// Compact statusline state supplied by the host.
    pub status: StatusState,
    /// Composer mode, placeholder, and enabled state.
    pub composer: ComposerState,
    /// User-visible queue items. Execution semantics are host-owned.
    pub queue: Vec<QueueItem>,
    /// Optional host-driven picker overlay.
    pub picker: Option<Picker>,
    /// Editable composer widget.
    pub textarea: TextArea<'static>,
    /// Current transcript scroll offset.
    pub scroll: u16,
    /// Whether new output should keep the transcript pinned to the bottom.
    pub follow_bottom: bool,
    pub should_quit: bool,
    pub disconnected: bool,
}

impl App {
    pub fn new() -> Self {
        let mut textarea = TextArea::default();
        textarea.set_cursor_line_style(ratatui::style::Style::default());
        textarea.set_placeholder_text("Message agent");

        Self {
            entries: Vec::new(),
            status: StatusState::default(),
            composer: ComposerState::default(),
            queue: Vec::new(),
            picker: None,
            textarea,
            scroll: 0,
            follow_bottom: true,
            should_quit: false,
            disconnected: false,
        }
    }

    pub fn load_demo(&mut self) {
        self.status = StatusState {
            provider: Some("demo".to_string()),
            mode: Some("Agent".to_string()),
            state: Some("idle".to_string()),
            model: Some("frontend-only".to_string()),
            safety: Some("host-owned".to_string()),
            context: Some("n/a".to_string()),
            project: Some("codex-ide.nvim".to_string()),
        };
        self.entries = vec![
            Entry {
                id: "demo-user".to_string(),
                kind: EntryKind::Message,
                role: Some(MessageRole::User),
                title: None,
                status: None,
                text: "Build a generic agent chat TUI.".to_string(),
                streaming: false,
            },
            Entry {
                id: "demo-assistant".to_string(),
                kind: EntryKind::Message,
                role: Some(MessageRole::Assistant),
                title: None,
                status: None,
                text: "This frontend renders messages, activities, status, queue state, and composer modes without knowing which backend drives it.".to_string(),
                streaming: false,
            },
            Entry {
                id: "demo-activity".to_string(),
                kind: EntryKind::Activity,
                role: None,
                title: Some("Bridge".to_string()),
                status: Some("ready".to_string()),
                text: "Waiting for a host over CODEX_IDE_BRIDGE_PORT, or running in demo mode.".to_string(),
                streaming: false,
            },
        ];
    }

    /// Apply one host event to the visible frontend state.
    pub fn apply_host_event(&mut self, event: HostEvent) {
        match event {
            HostEvent::Reset(payload) => {
                self.entries = payload.entries;
                self.status = payload.status;
                self.composer = payload.composer;
                self.queue = payload.queue;
                self.picker = payload.picker;
                self.sync_textarea_placeholder();
                self.follow_bottom = true;
            }
            HostEvent::EntryAppend(entry) => {
                self.entries.push(entry);
                self.follow_bottom = true;
            }
            HostEvent::EntryPatch(patch) => self.patch_entry(patch),
            HostEvent::EntryFinish(payload) => {
                if let Some(entry) = self.entry_mut(&payload.id) {
                    entry.streaming = false;
                }
            }
            HostEvent::EntryRemove(payload) => {
                self.entries.retain(|entry| entry.id != payload.id);
            }
            HostEvent::StatusSet(status) => self.status = status,
            HostEvent::ComposerSet(composer) => {
                self.composer = composer;
                self.sync_textarea_placeholder();
            }
            HostEvent::QueueSet(queue) | HostEvent::QueuePatch(queue) => {
                self.queue = queue;
            }
            HostEvent::PickerOpen(picker) => self.picker = Some(picker),
            HostEvent::Notice(payload) => self.push_notice(payload),
        }
    }

    /// Convert terminal input into an optional host intent.
    pub fn handle_input(&mut self, event: InputEvent) -> Option<ClientEvent> {
        match event {
            InputEvent::Key(key) => self.handle_key(key),
            InputEvent::Resize => None,
        }
    }

    pub fn show_error(&mut self, message: String) {
        self.push_notice(NoticePayload { message });
        self.status.state = Some("error".to_string());
    }

    pub fn set_disconnected(&mut self) {
        if self.disconnected {
            return;
        }

        self.disconnected = true;
        self.composer.enabled = false;
        self.status.state = Some("disconnected".to_string());
        self.push_notice(NoticePayload {
            message: "Host bridge disconnected.".to_string(),
        });
    }

    /// Build non-empty cells for the one-line status renderer.
    pub fn status_cells(&self) -> Vec<String> {
        [
            self.status.provider.as_deref(),
            self.status.mode.as_deref(),
            self.status.state.as_deref(),
            self.status.model.as_deref(),
            self.status.safety.as_deref(),
            self.status.context.as_deref(),
            self.status.project.as_deref(),
        ]
        .into_iter()
        .flatten()
        .filter(|value| !value.is_empty())
        .map(ToString::to_string)
        .collect()
    }

    /// Route a key through global commands, picker handling, mode switches, then composer input.
    fn handle_key(&mut self, key: KeyEvent) -> Option<ClientEvent> {
        if let Some(intent) = self.handle_global_key(key) {
            return Some(intent);
        }

        if self.picker.is_some() {
            return self.handle_picker_key(key);
        }

        if self.handle_mode_key(key) {
            return None;
        }

        match key.code {
            KeyCode::Enter => self.submit_current_text(),
            KeyCode::Esc => {
                self.should_quit = true;
                Some(ClientEvent::Close)
            }
            KeyCode::PageUp => {
                self.scroll = self.scroll.saturating_sub(10);
                self.follow_bottom = false;
                None
            }
            KeyCode::PageDown => {
                self.scroll = self.scroll.saturating_add(10);
                None
            }
            _ => {
                if self.composer.enabled {
                    self.textarea.input(key);
                }
                None
            }
        }
    }

    /// Handle shortcuts that should work regardless of focused UI area.
    fn handle_global_key(&mut self, key: KeyEvent) -> Option<ClientEvent> {
        if key.modifiers == KeyModifiers::CONTROL
            && matches!(key.code, KeyCode::Char('c') | KeyCode::Char('d'))
        {
            self.should_quit = true;
            return Some(ClientEvent::Close);
        }

        if key.modifiers == KeyModifiers::CONTROL && key.code == KeyCode::Char('x') {
            return Some(ClientEvent::Interrupt);
        }

        None
    }

    /// Let a host-opened picker consume navigation/selection keys before the composer sees them.
    fn handle_picker_key(&mut self, key: KeyEvent) -> Option<ClientEvent> {
        let picker = self.picker.as_mut().expect("picker checked by caller");
        match key.code {
            KeyCode::Up => {
                picker.selected = picker.selected.saturating_sub(1);
                None
            }
            KeyCode::Down => {
                let last = picker.items.len().saturating_sub(1);
                picker.selected = (picker.selected + 1).min(last);
                None
            }
            KeyCode::Enter => {
                let picker = self.picker.take().expect("picker checked by caller");
                picker.items.get(picker.selected).map(|item| {
                    ClientEvent::Pick(crate::protocol::PickPayload {
                        picker_id: picker.id,
                        value: item.value.clone(),
                    })
                })
            }
            KeyCode::Esc => {
                self.picker = None;
                None
            }
            _ => None,
        }
    }

    /// Switch composer intent without changing the draft text.
    fn handle_mode_key(&mut self, key: KeyEvent) -> bool {
        if key.modifiers != KeyModifiers::ALT {
            return false;
        }

        self.composer.mode = match key.code {
            KeyCode::Char('s') => ComposerMode::Send,
            KeyCode::Char('t') => ComposerMode::Steer,
            KeyCode::Char('q') => ComposerMode::Queue,
            _ => return false,
        };
        true
    }

    /// Turn the current draft into the intent selected by the active composer mode.
    fn submit_current_text(&mut self) -> Option<ClientEvent> {
        if !self.composer.enabled {
            return None;
        }

        let text = self.textarea.lines().join("\n").trim().to_string();
        if text.is_empty() {
            return None;
        }

        self.textarea = TextArea::default();
        self.sync_textarea_placeholder();

        let payload = TextPayload { text };
        Some(match self.composer.mode {
            ComposerMode::Send => ClientEvent::Submit(payload),
            ComposerMode::Steer => ClientEvent::Steer(payload),
            ComposerMode::Queue => ClientEvent::QueueAdd(payload),
        })
    }

    /// Merge a host patch into an existing transcript entry.
    fn patch_entry(&mut self, patch: EntryPatch) {
        if let Some(entry) = self.entry_mut(&patch.id) {
            if let Some(title) = patch.title {
                entry.title = Some(title);
            }
            if let Some(status) = patch.status {
                entry.status = Some(status);
            }
            if let Some(text) = patch.text {
                entry.text = text;
            }
            if let Some(append_text) = patch.append_text {
                entry.text.push_str(&append_text);
            }
            if let Some(streaming) = patch.streaming {
                entry.streaming = streaming;
            }
        }
    }

    fn entry_mut(&mut self, id: &str) -> Option<&mut Entry> {
        self.entries.iter_mut().find(|entry| entry.id == id)
    }

    fn push_notice(&mut self, payload: NoticePayload) {
        self.entries.push(Entry {
            id: format!("notice-{}", self.entries.len() + 1),
            kind: EntryKind::Notice,
            role: Some(MessageRole::System),
            title: Some("Notice".to_string()),
            status: None,
            text: payload.message,
            streaming: false,
        });
    }

    fn sync_textarea_placeholder(&mut self) {
        let placeholder = self
            .composer
            .placeholder
            .clone()
            .unwrap_or_else(|| "Message agent".to_string());
        self.textarea.set_placeholder_text(placeholder);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{EntryIdPayload, HostEvent};

    #[test]
    fn patch_appends_streaming_text() {
        let mut app = App::new();
        app.apply_host_event(HostEvent::EntryAppend(Entry {
            id: "a1".to_string(),
            kind: EntryKind::Message,
            role: Some(MessageRole::Assistant),
            title: None,
            status: None,
            text: "hello".to_string(),
            streaming: true,
        }));

        app.apply_host_event(HostEvent::EntryPatch(EntryPatch {
            id: "a1".to_string(),
            title: None,
            status: None,
            text: None,
            append_text: Some(" world".to_string()),
            streaming: None,
        }));
        app.apply_host_event(HostEvent::EntryFinish(EntryIdPayload {
            id: "a1".to_string(),
        }));

        assert_eq!(app.entries[0].text, "hello world");
        assert!(!app.entries[0].streaming);
    }

    #[test]
    fn status_cells_skip_empty_values() {
        let mut app = App::new();
        app.status.provider = Some("codex".to_string());
        app.status.model = Some("".to_string());
        app.status.state = Some("running".to_string());

        assert_eq!(app.status_cells(), vec!["codex", "running"]);
    }
}
