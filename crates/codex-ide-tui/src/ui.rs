//! Ratatui rendering for the generic agent chat frontend.
//!
//! Rendering is a pure projection of `App` state into terminal widgets. Backend
//! meaning stays outside this module; it only understands generic entry kinds,
//! composer state, status cells, queue items, and picker overlays.

use crate::app::App;
use crate::protocol::{ComposerMode, Entry, EntryKind, MessageRole, Picker};
use ratatui::layout::{Alignment, Constraint, Direction, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span, Text};
use ratatui::widgets::{Block, Borders, Clear, List, ListItem, Paragraph, Wrap};
use ratatui::Frame;

const MIN_COMPOSER_HEIGHT: u16 = 3;
const MAX_COMPOSER_HEIGHT: u16 = 7;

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
    if let Some(picker) = app.picker.as_ref() {
        render_picker(frame, picker, centered_rect(70, 60, area));
    }
}

fn render_transcript(frame: &mut Frame, app: &mut App, area: Rect) {
    let lines = transcript_lines(&app.entries, area.width.saturating_sub(2) as usize);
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
    let mode = match app.composer.mode {
        ComposerMode::Send => "send",
        ComposerMode::Steer => "steer",
        ComposerMode::Queue => "queue",
    };
    let mut cells = app.status_cells();
    cells.insert(0, format!("mode:{mode}"));
    let text = if cells.is_empty() {
        "ready".to_string()
    } else {
        cells.join(" | ")
    };
    let paragraph = Paragraph::new(text).style(Style::default().fg(Color::DarkGray));
    frame.render_widget(paragraph, area);
}

fn render_composer(frame: &mut Frame, app: &mut App, area: Rect) {
    let title = if app.composer.enabled {
        match app.composer.mode {
            ComposerMode::Send => " send ",
            ComposerMode::Steer => " steer ",
            ComposerMode::Queue => " queue ",
        }
    } else {
        " disabled "
    };
    let style = if app.composer.enabled {
        Style::default().fg(Color::White)
    } else {
        Style::default().fg(Color::DarkGray)
    };
    app.textarea
        .set_block(Block::default().borders(Borders::ALL).title(title));
    app.textarea.set_style(style);
    frame.render_widget(&app.textarea, area);
}

fn render_picker(frame: &mut Frame, picker: &Picker, area: Rect) {
    frame.render_widget(Clear, area);
    let items = picker
        .items
        .iter()
        .enumerate()
        .map(|(index, item)| {
            let selected = index == picker.selected;
            let marker = if selected { "> " } else { "  " };
            let mut line = format!("{marker}{}", item.label);
            if let Some(description) = item.description.as_ref() {
                line.push_str(" - ");
                line.push_str(description);
            }
            if let Some(status) = item.status.as_ref() {
                line.push_str(" [");
                line.push_str(status);
                line.push(']');
            }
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

fn transcript_lines(entries: &[Entry], width: usize) -> Vec<Line<'static>> {
    if entries.is_empty() {
        return vec![Line::from(Span::styled(
            "Waiting for host...",
            Style::default().fg(Color::DarkGray),
        ))];
    }

    let mut lines = Vec::new();
    for entry in entries {
        match entry.kind {
            EntryKind::Message => push_message(&mut lines, entry, width),
            EntryKind::Activity => push_activity(&mut lines, entry, width),
            EntryKind::Notice => push_notice(&mut lines, entry, width),
            EntryKind::Divider => push_divider(&mut lines, entry),
            EntryKind::Attachment => push_attachment(&mut lines, entry, width),
        }
        lines.push(Line::raw(""));
    }
    lines
}

fn push_message(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize) {
    match entry.role {
        Some(MessageRole::User) => {
            let style = Style::default().fg(Color::Cyan);
            lines.push(Line::from(Span::styled(
                "  ┌ user",
                style.add_modifier(Modifier::BOLD),
            )));
            for wrapped in wrap_text(&entry.text, width.saturating_sub(4)) {
                lines.push(Line::from(vec![
                    Span::styled("  │ ", style),
                    Span::styled(wrapped, style),
                ]));
            }
            lines.push(Line::from(Span::styled("  └", style)));
        }
        Some(MessageRole::System) => push_notice(lines, entry, width),
        _ => {
            for wrapped in wrap_text(&streaming_text(entry), width) {
                lines.push(Line::raw(wrapped));
            }
        }
    }
}

fn push_activity(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize) {
    let title = entry.title.as_deref().unwrap_or("Activity");
    let status = entry.status.as_deref().unwrap_or("pending");
    let style = Style::default().fg(Color::Magenta);
    lines.push(Line::from(Span::styled(
        format!("  ┌ {title} [{status}]"),
        style.add_modifier(Modifier::BOLD),
    )));
    for wrapped in wrap_text(&streaming_text(entry), width.saturating_sub(4)) {
        lines.push(Line::from(vec![
            Span::styled("  │ ", style),
            Span::raw(wrapped),
        ]));
    }
    lines.push(Line::from(Span::styled("  └", style)));
}

fn push_notice(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize) {
    let style = Style::default().fg(Color::Yellow);
    for wrapped in wrap_text(&entry.text, width.saturating_sub(2)) {
        lines.push(Line::from(vec![
            Span::styled("! ", style.add_modifier(Modifier::BOLD)),
            Span::styled(wrapped, style),
        ]));
    }
}

fn push_divider(lines: &mut Vec<Line<'static>>, entry: &Entry) {
    let text = if entry.text.is_empty() {
        entry.title.as_deref().unwrap_or("section")
    } else {
        entry.text.as_str()
    };
    lines.push(
        Line::from(Span::styled(
            format!("── {text} "),
            Style::default().fg(Color::DarkGray),
        ))
        .alignment(Alignment::Center),
    );
}

fn push_attachment(lines: &mut Vec<Line<'static>>, entry: &Entry, width: usize) {
    let title = entry.title.as_deref().unwrap_or("Attachment");
    lines.push(Line::from(Span::styled(
        format!("  @ {title}"),
        Style::default()
            .fg(Color::Green)
            .add_modifier(Modifier::BOLD),
    )));
    for wrapped in wrap_text(&entry.text, width.saturating_sub(4)) {
        lines.push(Line::from(vec![Span::raw("    "), Span::raw(wrapped)]));
    }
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{EntryKind, MessageRole};
    use ratatui::backend::TestBackend;
    use ratatui::Terminal;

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

        let lines = transcript_lines(&[entry], 8);
        assert!(lines.len() > 2);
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
        assert!(rendered.contains("Bridge"));
    }
}
