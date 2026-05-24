use crate::app::App;
use crate::protocol::{ComposerIntent, Entry, EntryKind, MessageRole, Picker};
use ratatui::layout::{Alignment, Constraint, Direction, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span, Text};
use ratatui::widgets::{Block, Borders, Clear, List, ListItem, Paragraph, Wrap};
use ratatui::Frame;

const MIN_COMPOSER_HEIGHT: u16 = 3;
const MAX_COMPOSER_HEIGHT: u16 = 7;
const COMPOSER_BG: Color = Color::Rgb(24, 28, 34);
const DEBUG_PANEL_WIDTH: u16 = 38;
const DEBUG_PANEL_HEIGHT: u16 = 11;
const DEBUG_PANEL_MIN_TRANSCRIPT_WIDTH: u16 = 20;
const KEYMAP_PANEL_WIDTH: u16 = 48;
const KEYMAP_PANEL_HEIGHT: u16 = 11;
const SETTINGS_PANEL_WIDTH: u16 = 58;
const SETTINGS_PANEL_HEIGHT: u16 = 8;

pub fn render(frame: &mut Frame, app: &mut App) {
    let area = frame.area();
    let queue_height = if app.queue.is_empty() { 0 } else { 3 };
    let composer_height = composer_height(app);
    let chunks = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Min(1),
            Constraint::Length(queue_height),
            Constraint::Length(1),
            Constraint::Length(composer_height),
        ])
        .split(area);

    render_transcript(frame, app, chunks[0]);
    if queue_height > 0 {
        render_queue(frame, app, chunks[1]);
    }
    render_status(frame, app, chunks[2]);
    render_composer(frame, app, chunks[3]);
    if let Some(debug_area) = upper_right_debug_rect(area) {
        render_debug_panel(frame, app, debug_area);
    }
    if let Some(picker) = app.picker.as_ref() {
        render_picker(frame, picker, centered_rect(70, 60, area));
    }
    if app.settings_picker.is_some() {
        render_settings_panel(
            frame,
            app,
            centered_rect_px(SETTINGS_PANEL_WIDTH, SETTINGS_PANEL_HEIGHT, area),
        );
    }
    if app.show_keymaps {
        render_keymap_panel(
            frame,
            app,
            centered_rect_px(KEYMAP_PANEL_WIDTH, KEYMAP_PANEL_HEIGHT, area),
        );
    }
}

fn render_transcript(frame: &mut Frame, app: &mut App, area: Rect) {
    let lines = transcript_lines(
        &app.entries,
        area.width.saturating_sub(2) as usize,
        app.settings.message_margin as usize,
    );
    let visible = area.height.saturating_sub(2);
    let max_scroll = (lines.len() as u16).saturating_sub(visible);
    if app.follow_bottom {
        app.scroll = max_scroll;
    } else if app.scroll > max_scroll {
        app.scroll = max_scroll;
    }

    let block = Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(Color::DarkGray));
    let paragraph = Paragraph::new(Text::from(lines))
        .block(block)
        .scroll((app.scroll, 0))
        .wrap(Wrap { trim: false });
    frame.render_widget(paragraph, area);
}

fn render_queue(frame: &mut Frame, app: &App, area: Rect) {
    let text = app
        .queue
        .iter()
        .map(|item| format!("[{:?}] {}", item.state, item.text.replace('\n', " ")))
        .collect::<Vec<_>>()
        .join("  |  ");
    let paragraph = Paragraph::new(text)
        .style(Style::default().fg(Color::Yellow))
        .block(Block::default().borders(Borders::TOP).title(" queue "));
    frame.render_widget(paragraph, area);
}

fn render_status(frame: &mut Frame, app: &App, area: Rect) {
    let intent = match app.composer.intent {
        ComposerIntent::Send => "send",
        ComposerIntent::Steer => "steer",
        ComposerIntent::Queue => "queue",
    };
    let mut cells = app.status_cells();
    cells.insert(0, format!(" intent:{intent}"));
    let text = if cells.is_empty() {
        "ready".to_string()
    } else {
        cells.join(" | ")
    };
    let paragraph = Paragraph::new(text).style(Style::default().fg(Color::DarkGray));
    frame.render_widget(paragraph, area);
}

fn render_composer(frame: &mut Frame, app: &mut App, area: Rect) {
    let style = if app.composer.enabled {
        Style::default().fg(Color::White).bg(COMPOSER_BG)
    } else {
        Style::default().fg(Color::DarkGray).bg(COMPOSER_BG)
    };
    frame.render_widget(
        Block::default().style(Style::default().bg(COMPOSER_BG)),
        area,
    );
    app.textarea.set_block(Block::default());
    app.textarea.set_style(style);
    app.textarea
        .set_placeholder_style(Style::default().fg(Color::DarkGray).bg(COMPOSER_BG));
    app.textarea
        .set_cursor_line_style(Style::default().bg(COMPOSER_BG));
    app.textarea
        .set_cursor_style(Style::default().fg(COMPOSER_BG).bg(Color::White));
    frame.render_widget(&app.textarea, composer_input_area(area));
}

fn render_debug_panel(frame: &mut Frame, app: &App, area: Rect) {
    if area.width < 28 || area.height < 8 {
        return;
    }

    frame.render_widget(Clear, area);
    let block = Block::default()
        .borders(Borders::ALL)
        .title(" debug ")
        .border_style(Style::default().fg(Color::DarkGray));
    let paragraph = Paragraph::new(Text::from(debug_lines(app)))
        .block(block)
        .style(Style::default().fg(Color::Gray))
        .wrap(Wrap { trim: true });
    frame.render_widget(paragraph, area);
}

fn render_keymap_panel(frame: &mut Frame, app: &App, area: Rect) {
    frame.render_widget(Clear, area);
    let block = Block::default()
        .borders(Borders::ALL)
        .title(" keymaps ")
        .border_style(Style::default().fg(Color::Yellow));
    let paragraph = Paragraph::new(Text::from(keymap_lines(app)))
        .block(block)
        .style(Style::default().fg(Color::White));
    frame.render_widget(paragraph, area);
}

fn render_settings_panel(frame: &mut Frame, app: &App, area: Rect) {
    frame.render_widget(Clear, area);
    let rows = app.settings.rows();
    let selected = app
        .settings_picker
        .as_ref()
        .map(|picker| picker.selected)
        .unwrap_or_default();
    let items = rows
        .iter()
        .enumerate()
        .map(|(index, row)| {
            let is_selected = index == selected;
            let marker = if is_selected { "> " } else { "  " };
            let line = format!("{marker}{:<24} {:>4}  {}", row.label, row.value, row.help);
            let style = if is_selected {
                Style::default().fg(Color::Black).bg(Color::White)
            } else {
                Style::default()
            };
            ListItem::new(line).style(style)
        })
        .collect::<Vec<_>>();
    let list = List::new(items).block(
        Block::default()
            .borders(Borders::ALL)
            .title(" settings ")
            .border_style(Style::default().fg(Color::Yellow)),
    );
    frame.render_widget(list, area);
}

fn composer_input_area(area: Rect) -> Rect {
    Rect {
        x: area.x.saturating_add(1),
        y: area.y.saturating_add(1),
        width: area.width.saturating_sub(2),
        height: area.height.saturating_sub(2).max(1),
    }
}

fn debug_lines(app: &App) -> Vec<Line<'static>> {
    let thread = app
        .status
        .thread
        .as_deref()
        .or_else(|| transcript_thread_label(&app.entries))
        .unwrap_or("unknown");
    let host_mode = app.status.mode.as_deref().unwrap_or("unknown");
    let model = app.status.model.as_deref().unwrap_or("unknown");
    let project = app.status.project.as_deref().unwrap_or("unknown");
    let context = app.status.context.as_deref().unwrap_or("n/a");
    let streaming = app.entries.iter().filter(|entry| entry.streaming).count();

    vec![
        debug_line("thread", thread),
        debug_line("state", conversation_state(app)),
        debug_line("host", host_mode),
        debug_line("composer", composer_intent_label(app.composer.intent)),
        debug_line("model", model),
        debug_line("project", project),
        debug_line("context", context),
        debug_line(
            "entries",
            format!("{} ({} live)", app.entries.len(), streaming),
        ),
        debug_line("queue", app.queue.len().to_string()),
    ]
}

fn debug_line(label: &'static str, value: impl Into<String>) -> Line<'static> {
    Line::from(vec![
        Span::styled(format!("{label}: "), Style::default().fg(Color::DarkGray)),
        Span::raw(value.into()),
    ])
}

fn transcript_thread_label(entries: &[Entry]) -> Option<&str> {
    entries.iter().find_map(|entry| {
        if entry.kind == EntryKind::Divider {
            entry
                .title
                .as_deref()
                .filter(|title| !title.is_empty())
                .or_else(|| (!entry.text.is_empty()).then_some(entry.text.as_str()))
        } else {
            None
        }
    })
}

fn conversation_state(app: &App) -> String {
    if app.disconnected {
        "disconnected".to_string()
    } else if app.picker.is_some() {
        "picker".to_string()
    } else if app.entries.iter().any(|entry| entry.streaming) {
        "streaming".to_string()
    } else if app.entries.is_empty() {
        "empty".to_string()
    } else {
        app.status
            .state
            .clone()
            .filter(|state| !state.is_empty())
            .unwrap_or_else(|| "idle".to_string())
    }
}

fn composer_intent_label(intent: ComposerIntent) -> &'static str {
    match intent {
        ComposerIntent::Send => "send",
        ComposerIntent::Steer => "steer",
        ComposerIntent::Queue => "queue",
    }
}

fn keymap_lines(app: &App) -> Vec<Line<'static>> {
    app.keymaps
        .iter()
        .map(|keymap| {
            Line::from(vec![
                Span::styled(
                    format!("{:<18}", keymap.key),
                    Style::default().fg(Color::Yellow),
                ),
                Span::raw(keymap.description),
            ])
        })
        .collect()
}

fn render_picker(frame: &mut Frame, picker: &Picker, area: Rect) {
    frame.render_widget(Clear, area);
    let row_width = area.width.saturating_sub(4) as usize;
    let items = picker
        .items
        .iter()
        .enumerate()
        .map(|(index, item)| {
            let selected = index == picker.selected;
            let marker = if selected { "> " } else { "  " };
            let mut line = format!(
                "{marker}{}",
                compact_text(&item.label, row_width.saturating_sub(2))
            );
            if let Some(description) = item.description.as_ref() {
                line.push_str(" - ");
                line.push_str(&compact_text(
                    description,
                    row_width.saturating_sub(line.len()),
                ));
            }
            if let Some(status) = item.status.as_ref() {
                line.push_str(" [");
                line.push_str(&compact_text(
                    status,
                    row_width.saturating_sub(line.len() + 1),
                ));
                line.push(']');
            }
            line = compact_text(&line, row_width);
            let style = if selected {
                Style::default().fg(Color::Black).bg(Color::White)
            } else {
                Style::default()
            };
            ListItem::new(line).style(style)
        })
        .collect::<Vec<_>>();
    let list = List::new(items).block(
        Block::default()
            .borders(Borders::ALL)
            .title(picker.title.as_str()),
    );
    frame.render_widget(list, area);
}

fn compact_text(text: &str, max_chars: usize) -> String {
    if max_chars == 0 {
        return String::new();
    }
    if max_chars <= 3 {
        return text.chars().take(max_chars).collect();
    }

    let mut chars = text.chars();
    let mut compact = chars.by_ref().take(max_chars).collect::<String>();
    if chars.next().is_some() {
        compact.truncate(
            compact
                .char_indices()
                .nth(max_chars - 3)
                .map_or(0, |(index, _)| index),
        );
        compact.push_str("...");
    }
    compact
}

fn transcript_lines(entries: &[Entry], width: usize, message_margin: usize) -> Vec<Line<'static>> {
    if entries.is_empty() {
        return vec![Line::from(Span::styled(
            "Waiting for host...",
            Style::default().fg(Color::DarkGray),
        ))];
    }

    let mut lines = Vec::new();
    for entry in entries {
        match entry.kind {
            EntryKind::Message => push_message(&mut lines, entry, width, message_margin),
            EntryKind::Activity => push_activity(&mut lines, entry, width, message_margin),
            EntryKind::Notice => push_notice(&mut lines, entry, width, message_margin),
            EntryKind::Divider => push_divider(&mut lines, entry, message_margin),
            EntryKind::Attachment => push_attachment(&mut lines, entry, width, message_margin),
        }
        lines.push(Line::raw(""));
    }
    lines
}

fn push_message(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize, margin: usize) {
    let text_width = content_width(width, margin);
    match entry.role {
        Some(MessageRole::User) => {
            let style = Style::default().fg(Color::Cyan);
            lines.push(margin_line(
                Span::styled("  ┌ user", style.add_modifier(Modifier::BOLD)),
                margin,
            ));
            for wrapped in wrap_text(&entry.text, text_width.saturating_sub(4)) {
                lines.push(margin_spans(
                    vec![Span::styled("  │ ", style), Span::styled(wrapped, style)],
                    margin,
                ));
            }
            lines.push(margin_line(Span::styled("  └", style), margin));
        }
        Some(MessageRole::System) => push_notice(lines, entry, width, margin),
        _ => {
            for wrapped in wrap_text(&streaming_text(entry), text_width) {
                lines.push(margin_raw(wrapped, margin));
            }
        }
    }
}

fn push_activity(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize, margin: usize) {
    let title = entry.title.as_deref().unwrap_or("Activity");
    let status = entry.status.as_deref().unwrap_or("pending");
    let style = Style::default().fg(Color::Magenta);
    let text_width = content_width(width, margin);
    lines.push(margin_line(
        Span::styled(
            format!("  ┌ {title} [{status}]"),
            style.add_modifier(Modifier::BOLD),
        ),
        margin,
    ));
    for wrapped in wrap_text(&streaming_text(entry), text_width.saturating_sub(4)) {
        lines.push(margin_spans(
            vec![Span::styled("  │ ", style), Span::raw(wrapped)],
            margin,
        ));
    }
    lines.push(margin_line(Span::styled("  └", style), margin));
}

fn push_notice(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize, margin: usize) {
    let style = Style::default().fg(Color::Yellow);
    for wrapped in wrap_text(&entry.text, content_width(width, margin).saturating_sub(2)) {
        lines.push(margin_spans(
            vec![
                Span::styled("! ", style.add_modifier(Modifier::BOLD)),
                Span::styled(wrapped, style),
            ],
            margin,
        ));
    }
}

fn push_divider(lines: &mut Vec<Line<'static>>, entry: &Entry, margin: usize) {
    let text = if entry.text.is_empty() {
        entry.title.as_deref().unwrap_or("section")
    } else {
        entry.text.as_str()
    };
    lines.push(
        margin_line(
            Span::styled(format!("── {text} "), Style::default().fg(Color::DarkGray)),
            margin,
        )
        .alignment(Alignment::Center),
    );
}

fn push_attachment(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize, margin: usize) {
    let title = entry.title.as_deref().unwrap_or("Attachment");
    lines.push(margin_line(
        Span::styled(
            format!("  @ {title}"),
            Style::default()
                .fg(Color::Green)
                .add_modifier(Modifier::BOLD),
        ),
        margin,
    ));
    for wrapped in wrap_text(&entry.text, content_width(width, margin).saturating_sub(4)) {
        lines.push(margin_spans(
            vec![Span::raw("    "), Span::raw(wrapped)],
            margin,
        ));
    }
}

fn content_width(width: usize, margin: usize) -> usize {
    width.saturating_sub(margin.saturating_mul(2)).max(1)
}

fn margin_prefix(margin: usize) -> Span<'static> {
    Span::raw(" ".repeat(margin))
}

fn margin_raw(text: String, margin: usize) -> Line<'static> {
    if margin == 0 {
        return Line::raw(text);
    }
    Line::from(vec![margin_prefix(margin), Span::raw(text)])
}

fn margin_line(span: Span<'static>, margin: usize) -> Line<'static> {
    if margin == 0 {
        return Line::from(span);
    }
    Line::from(vec![margin_prefix(margin), span])
}

fn margin_spans(mut spans: Vec<Span<'static>>, margin: usize) -> Line<'static> {
    if margin > 0 {
        spans.insert(0, margin_prefix(margin));
    }
    Line::from(spans)
}

fn streaming_text(entry: &Entry) -> String {
    if entry.streaming {
        format!("{}▋", entry.text)
    } else {
        entry.text.clone()
    }
}

fn wrap_text(text: &str, width: usize) -> Vec<String> {
    let width = width.max(8);
    let mut result = Vec::new();
    for line in text.lines() {
        if line.is_empty() {
            result.push(String::new());
            continue;
        }
        let mut current = String::new();
        for word in line.split_whitespace() {
            let separator = if current.is_empty() { 0 } else { 1 };
            if current.chars().count() + separator + word.chars().count() > width
                && !current.is_empty()
            {
                result.push(current);
                current = String::new();
            }
            if !current.is_empty() {
                current.push(' ');
            }
            current.push_str(word);
        }
        if !current.is_empty() {
            result.push(current);
        }
    }
    if result.is_empty() {
        result.push(String::new());
    }
    result
}

fn composer_height(app: &App) -> u16 {
    let text_height = app.textarea.lines().len() as u16 + 2;
    text_height.clamp(MIN_COMPOSER_HEIGHT, MAX_COMPOSER_HEIGHT)
}

fn centered_rect(percent_x: u16, percent_y: u16, area: Rect) -> Rect {
    let vertical = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Percentage((100 - percent_y) / 2),
            Constraint::Percentage(percent_y),
            Constraint::Percentage((100 - percent_y) / 2),
        ])
        .split(area);
    let horizontal = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([
            Constraint::Percentage((100 - percent_x) / 2),
            Constraint::Percentage(percent_x),
            Constraint::Percentage((100 - percent_x) / 2),
        ])
        .split(vertical[1]);
    horizontal[1]
}

fn centered_rect_px(width: u16, height: u16, area: Rect) -> Rect {
    let width = width.min(area.width);
    let height = height.min(area.height);
    Rect {
        x: area.x + area.width.saturating_sub(width) / 2,
        y: area.y + area.height.saturating_sub(height) / 2,
        width,
        height,
    }
}

fn upper_right_debug_rect(area: Rect) -> Option<Rect> {
    let min_width = DEBUG_PANEL_WIDTH + DEBUG_PANEL_MIN_TRANSCRIPT_WIDTH;
    if area.width < min_width || area.height < DEBUG_PANEL_HEIGHT {
        return None;
    }

    Some(Rect {
        x: area.x + area.width - DEBUG_PANEL_WIDTH,
        y: area.y,
        width: DEBUG_PANEL_WIDTH,
        height: DEBUG_PANEL_HEIGHT,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{EntryKind, MessageRole, Picker, PickerItem};
    use ratatui::backend::TestBackend;
    use ratatui::Terminal;
    use serde_json::Value;

    #[test]
    fn wraps_plain_assistant_message() {
        let entry = Entry {
            id: "a".to_string(),
            kind: EntryKind::Message,
            role: Some(MessageRole::Assistant),
            title: None,
            status: None,
            text: "one two three four".to_string(),
            streaming: false,
        };

        let lines = transcript_lines(&[entry], 8, 0);
        assert!(lines.len() > 2);
    }

    #[test]
    fn applies_message_margin_to_transcript_lines() {
        let entry = Entry {
            id: "a".to_string(),
            kind: EntryKind::Message,
            role: Some(MessageRole::Assistant),
            title: None,
            status: None,
            text: "hello".to_string(),
            streaming: false,
        };

        let lines = transcript_lines(&[entry], 20, 3);
        let rendered = lines
            .into_iter()
            .map(|line| {
                line.spans
                    .into_iter()
                    .map(|span| span.content.into_owned())
                    .collect::<String>()
            })
            .collect::<Vec<_>>();

        assert!(rendered.iter().any(|line| line == "   hello"));
    }

    #[test]
    fn renders_nonblank_demo_ui() {
        let backend = TestBackend::new(80, 20);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.load_demo();

        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let rendered = format!("{:?}", terminal.backend().buffer());

        assert!(rendered.contains("frontend-only"));
        assert!(rendered.contains("Demo thread"));
        assert!(rendered.contains("debug"));
    }

    #[test]
    fn hides_debug_panel_when_terminal_is_narrow() {
        let backend = TestBackend::new(37, 20);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.load_demo();

        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let rendered = format!("{:?}", terminal.backend().buffer());

        assert!(!rendered.contains("debug"));
        assert!(rendered.contains("Build"));
    }

    #[test]
    fn renders_composer_text_white_on_inset_background() {
        let backend = TestBackend::new(80, 20);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.textarea.insert_str("hello");

        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let buffer = terminal.backend().buffer();
        let top_left = buffer.cell((0, 17)).unwrap();
        let typed = buffer.cell((1, 18)).unwrap();

        assert_eq!(top_left.symbol(), " ");
        assert_eq!(top_left.bg, COMPOSER_BG);
        assert_eq!(typed.symbol(), "h");
        assert_eq!(typed.fg, Color::White);
        assert_eq!(typed.bg, COMPOSER_BG);
    }

    #[test]
    fn keeps_empty_composer_placeholder_gray() {
        let backend = TestBackend::new(80, 20);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();

        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let placeholder = terminal.backend().buffer().cell((2, 18)).unwrap();

        assert_eq!(placeholder.symbol(), "M");
        assert_eq!(placeholder.fg, Color::DarkGray);
        assert_eq!(placeholder.bg, COMPOSER_BG);
    }

    #[test]
    fn renders_keymap_overlay_when_requested() {
        let backend = TestBackend::new(80, 20);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.show_keymaps = true;
        app.keymaps = vec![crate::app::KeymapInfo {
            key: "Ctrl-Z",
            description: "custom registered action",
        }];

        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let rendered = format!("{:?}", terminal.backend().buffer());

        assert!(rendered.contains("keymaps"));
        assert!(rendered.contains("Ctrl-Z"));
        assert!(rendered.contains("custom registered action"));
        assert!(!rendered.contains("Ctrl-X"));
        assert!(!rendered.contains("Alt-Q"));
        assert!(!rendered.contains("toggle this keymap panel"));
    }

    #[test]
    fn truncates_picker_rows_to_available_width() {
        let backend = TestBackend::new(50, 10);
        let mut terminal = Terminal::new(backend).unwrap();
        let picker = Picker {
            id: "threads".to_string(),
            title: "threads".to_string(),
            selected: 0,
            items: vec![PickerItem {
                label: "019e4de0-f5c2-7a10-a96f-670dde4945bb".to_string(),
                description: Some(
                    "Ah, good catch. I overgeneralized from sin.2 and this is far too long"
                        .to_string(),
                ),
                status: Some("notLoaded".to_string()),
                value: Value::Null,
            }],
        };

        terminal
            .draw(|frame| render_picker(frame, &picker, Rect::new(0, 0, 36, 5)))
            .unwrap();
        let rendered = format!("{:?}", terminal.backend().buffer());

        assert!(rendered.contains("019e4de0-f5c2-7a10-a96f"));
        assert!(!rendered.contains("overgeneralized"));
    }

    #[test]
    fn renders_runtime_settings_panel_without_startup_settings() {
        let backend = TestBackend::new(80, 20);
        let mut terminal = Terminal::new(backend).unwrap();
        let mut app = App::new();
        app.settings_picker = Some(crate::app::SettingsPicker::default());

        terminal.draw(|frame| render(frame, &mut app)).unwrap();
        let rendered = format!("{:?}", terminal.backend().buffer());

        assert!(rendered.contains("settings"));
        assert!(rendered.contains("Message margin"));
        assert!(!rendered.contains("terminal"));
        assert!(!rendered.contains("embedded"));
    }
}
