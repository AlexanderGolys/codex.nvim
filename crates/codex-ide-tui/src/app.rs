//! Frontend state and user-intent handling.
//!
//! `App` is the provider-neutral model behind the TUI. It stores visible chat
//! state and translates terminal key events into generic host intents. It does
//! not know Codex, OpenClaw, app-server threads, or provider-specific schemas.

use crate::input::InputEvent;
use crate::protocol::{
    ActionPayload, ClientEvent, CompletionItem, ComposerIntent, ComposerState, Entry, EntryKind,
    EntryPatch, HostEvent, MessageRole, NoticePayload, Picker, QueueItem, StatusState, TextPayload,
};
use crate::settings::RuntimeSettings;
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use serde_json::Value;
use tui_textarea::{CursorMove, TextArea};

const MAX_COMPLETION_MATCHES: usize = 5;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeymapInfo {
    pub key: &'static str,
    pub description: &'static str,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SettingsPicker {
    pub selected: usize,
}

pub struct App {
    /// Visible transcript entries in display order.
    pub entries: Vec<Entry>,
    /// Compact statusline state supplied by the host.
    pub status: StatusState,
    /// Composer intent, placeholder, and enabled state.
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
    /// Whether the in-CLI keymap reference overlay is visible.
    pub show_keymaps: bool,
    /// Registered keymaps shown by the in-TUI keymap reference overlay.
    pub keymaps: Vec<KeymapInfo>,
    /// Runtime settings exposed by the frontend.
    pub settings: RuntimeSettings,
    /// Optional local settings picker overlay.
    pub settings_picker: Option<SettingsPicker>,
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
            show_keymaps: false,
            keymaps: default_keymaps(),
            settings: RuntimeSettings::default(),
            settings_picker: None,
            should_quit: false,
            disconnected: false,
        }
    }

    pub fn load_demo(&mut self) {
        self.status = StatusState {
            provider: Some("demo".to_string()),
            mode: Some("Agent".to_string()),
            state: Some("idle".to_string()),
            thread: Some("Demo thread".to_string()),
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
                text: "This frontend renders messages, activities, status, queue state, and composer intents without knowing which backend drives it.".to_string(),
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
            HostEvent::PickerOpen(picker) => {
                self.settings_picker = None;
                self.picker = Some(picker);
            }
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

    /// Route a key through global commands, picker handling, completions, then composer input.
    fn handle_key(&mut self, key: KeyEvent) -> Option<ClientEvent> {
        if let Some(intent) = self.handle_global_key(key) {
            return intent;
        }

        if self.picker.is_some() {
            return self.handle_picker_key(key);
        }

        if self.settings_picker.is_some() {
            self.handle_settings_key(key);
            return None;
        }

        if self.handle_completion_key(key) {
            return None;
        }

        match key.code {
            KeyCode::Enter => self.submit_current_text(),
            KeyCode::Esc => None,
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
    fn handle_global_key(&mut self, key: KeyEvent) -> Option<Option<ClientEvent>> {
        if key.modifiers == KeyModifiers::CONTROL && key.code == KeyCode::Char('c') {
            self.should_quit = true;
            return Some(Some(ClientEvent::Close));
        }

        if key.modifiers == KeyModifiers::CONTROL && key.code == KeyCode::Char('x') {
            return Some(Some(ClientEvent::Interrupt));
        }

        if key.modifiers == KeyModifiers::CONTROL && key.code == KeyCode::Char('r') {
            return Some(Some(ClientEvent::Action(ActionPayload {
                name: "thread_picker".to_string(),
                value: Value::Null,
            })));
        }

        if key.modifiers == KeyModifiers::CONTROL && key.code == KeyCode::Char('o') {
            self.picker = None;
            self.show_keymaps = false;
            self.settings_picker = Some(SettingsPicker::default());
            return Some(None);
        }

        if matches!(key.code, KeyCode::Char('?')) {
            self.show_keymaps = !self.show_keymaps;
            return Some(None);
        }

        if self.show_keymaps {
            if matches!(key.code, KeyCode::Esc) {
                self.show_keymaps = false;
            }
            return Some(None);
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

    /// Let the local runtime settings picker consume navigation and adjustment keys.
    fn handle_settings_key(&mut self, key: KeyEvent) {
        let rows = self.settings.rows();
        if rows.is_empty() {
            self.settings_picker = None;
            return;
        }

        let picker = self
            .settings_picker
            .as_mut()
            .expect("settings picker checked by caller");
        match key.code {
            KeyCode::Up => picker.selected = picker.selected.saturating_sub(1),
            KeyCode::Down => picker.selected = (picker.selected + 1).min(rows.len() - 1),
            KeyCode::Left => {
                let id = rows[picker.selected.min(rows.len() - 1)].id;
                self.settings.decrease(id);
            }
            KeyCode::Right => {
                let id = rows[picker.selected.min(rows.len() - 1)].id;
                self.settings.increase(id);
            }
            KeyCode::Esc | KeyCode::Enter => self.settings_picker = None,
            _ => {}
        }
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

    /// Turn the current draft into the selected composer intent.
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
        Some(match self.composer.intent {
            ComposerIntent::Send => ClientEvent::Submit(payload),
            ComposerIntent::Steer => ClientEvent::Steer(payload),
            ComposerIntent::Queue => ClientEvent::QueueAdd(payload),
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

fn default_keymaps() -> Vec<KeymapInfo> {
    let mut keymaps = Vec::new();
    register_keymap(&mut keymaps, "Ctrl-X", "interrupt current run");
    register_keymap(&mut keymaps, "Ctrl-C", "close the CLI");
    register_keymap(&mut keymaps, "Ctrl-R", "switch thread");
    register_keymap(&mut keymaps, "Ctrl-O", "open settings");
    register_keymap(&mut keymaps, "Enter", "submit composer text");
    register_keymap(&mut keymaps, "Tab", "accept completion");
    register_keymap(&mut keymaps, "Up / Down", "move picker or completion");
    register_keymap(&mut keymaps, "Ctrl-N / Ctrl-P", "move completion");
    register_keymap(&mut keymaps, "PgUp / PgDown", "scroll transcript");
    register_keymap(&mut keymaps, "Esc", "close picker or help");
    keymaps
}

fn register_keymap(keymaps: &mut Vec<KeymapInfo>, key: &'static str, description: &'static str) {
    keymaps.push(KeymapInfo { key, description });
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

    #[test]
    fn question_mark_toggles_keymap_overlay_without_typing() {
        let mut app = App::new();

        let intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('?'),
            KeyModifiers::SHIFT,
        )));

        assert!(intent.is_none());
        assert!(app.show_keymaps);
        assert_eq!(app.textarea.lines(), [""]);

        app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Esc,
            KeyModifiers::NONE,
        )));

        assert!(!app.show_keymaps);
    }

    #[test]
    fn q_does_not_close_keymap_overlay() {
        let mut app = App::new();
        app.show_keymaps = true;

        let intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('q'),
            KeyModifiers::NONE,
        )));

        assert!(intent.is_none());
        assert!(app.show_keymaps);
    }

    #[test]
    fn ctrl_d_is_not_a_cli_close_shortcut() {
        let mut app = App::new();

        let intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('d'),
            KeyModifiers::CONTROL,
        )));

        assert!(intent.is_none());
        assert!(!app.should_quit);
    }

    #[test]
    fn modifier_keys_do_not_switch_composer_intent() {
        let mut app = App::new();

        let alt_intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('q'),
            KeyModifiers::ALT,
        )));
        let ctrl_intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char(']'),
            KeyModifiers::CONTROL,
        )));

        assert!(alt_intent.is_none());
        assert!(ctrl_intent.is_none());
        assert_eq!(app.composer.intent, ComposerIntent::Send);
    }

    #[test]
    fn ctrl_x_interrupts_current_run() {
        let mut app = App::new();

        let intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('x'),
            KeyModifiers::CONTROL,
        )));

        assert_eq!(intent, Some(ClientEvent::Interrupt));
        assert!(!app.should_quit);
    }

    #[test]
    fn ctrl_r_requests_thread_picker() {
        let mut app = App::new();

        let intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('r'),
            KeyModifiers::CONTROL,
        )));

        assert_eq!(
            intent,
            Some(ClientEvent::Action(ActionPayload {
                name: "thread_picker".to_string(),
                value: Value::Null,
            }))
        );
    }

    #[test]
    fn default_keymap_registry_includes_thread_picker() {
        let app = App::new();

        assert!(app
            .keymaps
            .iter()
            .any(|keymap| keymap.key == "Ctrl-R" && keymap.description == "switch thread"));
    }

    #[test]
    fn ctrl_o_opens_settings_picker_and_arrows_adjust_margin() {
        let mut app = App::new();

        app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('o'),
            KeyModifiers::CONTROL,
        )));
        assert!(app.settings_picker.is_some());

        app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Right,
            KeyModifiers::NONE,
        )));
        assert_eq!(app.settings.message_margin, 1);

        app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Left,
            KeyModifiers::NONE,
        )));
        app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Left,
            KeyModifiers::NONE,
        )));
        assert_eq!(app.settings.message_margin, 0);
    }

    #[test]
    fn ctrl_c_closes_the_cli() {
        let mut app = App::new();

        let intent = app.handle_input(InputEvent::Key(KeyEvent::new(
            KeyCode::Char('c'),
            KeyModifiers::CONTROL,
        )));

        assert_eq!(intent, Some(ClientEvent::Close));
        assert!(app.should_quit);
    }
}
