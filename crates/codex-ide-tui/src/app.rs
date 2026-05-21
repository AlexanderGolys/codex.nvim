//! Frontend state and user-intent handling.
//!
//! `App` is the provider-neutral model behind the TUI. It stores visible chat
//! state and translates terminal key events into generic host intents. It does
//! not know Codex, OpenClaw, app-server threads, or provider-specific schemas.

use crate::input::InputEvent;
use crate::protocol::{
    ClientEvent, CompletionItem, ComposerMode, ComposerState, Entry, EntryKind, EntryPatch,
    HostEvent, MessageRole, NoticePayload, Picker, QueueItem, StatusState, TextPayload,
};
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use tui_textarea::{CursorMove, TextArea};

const MAX_COMPLETION_MATCHES: usize = 5;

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
    /// Static host-provided completion candidates for composer tokens.
    pub completions: Vec<CompletionItem>,
    /// Selected row inside the currently visible completion list.
    pub completion_selected: usize,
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
            completions: Vec::new(),
            completion_selected: 0,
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
                self.completions = payload.completions;
                self.completion_selected = 0;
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
            HostEvent::CompletionsSet(completions) => {
                self.completions = completions;
                self.completion_selected = 0;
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

        if self.handle_completion_key(key) {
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
                    if self.textarea.input(key) {
                        self.completion_selected = 0;
                    }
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

    /// Let static composer completions handle selection keys when an `@...` token is active.
    fn handle_completion_key(&mut self, key: KeyEvent) -> bool {
        let matches = self.completion_matches();
        if matches.is_empty() {
            return false;
        }

        match key.code {
            KeyCode::Tab => {
                self.accept_completion(&matches);
                true
            }
            KeyCode::Down if key.modifiers.is_empty() || key.modifiers == KeyModifiers::CONTROL => {
                self.completion_selected = (self.completion_selected + 1) % matches.len();
                true
            }
            KeyCode::Up if key.modifiers.is_empty() || key.modifiers == KeyModifiers::CONTROL => {
                self.completion_selected =
                    (self.completion_selected + matches.len() - 1) % matches.len();
                true
            }
            KeyCode::Char('n') if key.modifiers == KeyModifiers::CONTROL => {
                self.completion_selected = (self.completion_selected + 1) % matches.len();
                true
            }
            KeyCode::Char('p') if key.modifiers == KeyModifiers::CONTROL => {
                self.completion_selected =
                    (self.completion_selected + matches.len() - 1) % matches.len();
                true
            }
            _ => false,
        }
    }

    fn accept_completion(&mut self, matches: &[CompletionItem]) {
        let Some(token) = self.completion_token() else {
            return;
        };
        let Some(item) = matches.get(self.completion_selected.min(matches.len() - 1)) else {
            return;
        };
        let replacement = item
            .insert_text
            .as_deref()
            .filter(|value| !value.is_empty())
            .unwrap_or(item.label.as_str());

        for _ in 0..token.chars().count() {
            self.textarea.move_cursor(CursorMove::Back);
        }
        self.textarea.delete_str(token.chars().count());
        self.textarea.insert_str(format!("@{replacement}"));
        self.completion_selected = 0;
    }

    /// Return the current `@...` token immediately before the cursor.
    fn completion_token(&self) -> Option<String> {
        if !self.composer.enabled || self.completions.is_empty() {
            return None;
        }

        let (row, col) = self.textarea.cursor();
        let line = self.textarea.lines().get(row)?;
        let before_cursor = line.chars().take(col).collect::<String>();
        let token_start = before_cursor
            .char_indices()
            .rev()
            .find_map(|(index, ch)| ch.is_whitespace().then_some(index + ch.len_utf8()))
            .unwrap_or(0);
        let token = &before_cursor[token_start..];
        if token.starts_with('@') && token.len() > 1 {
            Some(token.to_string())
        } else {
            None
        }
    }

    /// Return a small static match list for the active `@...` token.
    pub fn completion_matches(&self) -> Vec<CompletionItem> {
        let Some(token) = self.completion_token() else {
            return Vec::new();
        };
        let query = token.trim_start_matches('@').to_lowercase();
        if query.is_empty() {
            return Vec::new();
        }

        let mut matches = self
            .completions
            .iter()
            .filter_map(|item| {
                let label = item.label.to_lowercase();
                let score = if label.starts_with(&query) {
                    Some(0usize)
                } else if label.contains(&query) {
                    Some(1usize)
                } else {
                    None
                }?;
                Some((score, item.label.len(), item.clone()))
            })
            .collect::<Vec<_>>();
        matches.sort_by(|left, right| {
            left.0
                .cmp(&right.0)
                .then(left.1.cmp(&right.1))
                .then(left.2.label.cmp(&right.2.label))
        });
        matches
            .into_iter()
            .take(MAX_COMPLETION_MATCHES)
            .map(|(_, _, item)| item)
            .collect()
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
    use serde_json::json;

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

    #[test]
    fn completes_at_file_token_with_tab() {
        let mut app = App::new();
        app.completions = vec![CompletionItem {
            label: "lua/codex_ide/context.lua".to_string(),
            detail: Some("file".to_string()),
            insert_text: None,
            value: json!({"type": "file", "path": "lua/codex_ide/context.lua"}),
        }];
        app.textarea.insert_str("read @context");

        assert_eq!(
            app.completion_matches()[0].label,
            "lua/codex_ide/context.lua"
        );
        assert!(app.handle_completion_key(KeyEvent::new(KeyCode::Tab, KeyModifiers::NONE)));
        assert_eq!(app.textarea.lines(), ["read @lua/codex_ide/context.lua"]);
    }

    #[test]
    fn caps_completion_matches_to_visible_rows() {
        let mut app = App::new();
        app.completions = (0..8)
            .map(|index| CompletionItem {
                label: format!("lua/file_{index}.lua"),
                detail: Some("file".to_string()),
                insert_text: None,
                value: json!({"type": "file", "path": format!("lua/file_{index}.lua")}),
            })
            .collect();
        app.textarea.insert_str("open @lua");

        assert_eq!(app.completion_matches().len(), 5);
        for _ in 0..8 {
            assert!(app.handle_completion_key(KeyEvent::new(KeyCode::Down, KeyModifiers::NONE)));
            assert!(app.completion_selected < 5);
        }
    }
}
