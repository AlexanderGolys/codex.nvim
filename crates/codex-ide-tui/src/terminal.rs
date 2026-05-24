//! Terminal lifecycle wrapper.
//!
//! This module contains raw-mode and alternate-screen ownership so the rest of
//! the app can render frames without worrying about cleanup.

use crate::app::App;
use anyhow::Result;
use crossterm::execute;
use crossterm::terminal::{
    disable_raw_mode, enable_raw_mode, size as terminal_size, EnterAlternateScreen,
    LeaveAlternateScreen,
};
use ratatui::backend::CrosstermBackend;
use ratatui::layout::Rect;
use ratatui::{Terminal, TerminalOptions, Viewport};
use std::io::{self, Stdout};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TerminalMode {
    Fullscreen,
    Embedded,
}

pub struct TerminalSession {
    terminal: Terminal<CrosstermBackend<Stdout>>,
    area: Rect,
    alternate_screen: bool,
}

impl TerminalSession {
    /// Create the terminal backend selected by startup settings.
    pub fn start(mode: TerminalMode) -> Result<Self> {
        enable_raw_mode()?;

        let alternate_screen = mode == TerminalMode::Fullscreen;
        let mut stdout = io::stdout();
        if alternate_screen {
            execute!(stdout, EnterAlternateScreen)?;
        }

        let area = current_terminal_area()?;
        let backend = CrosstermBackend::new(stdout);
        let terminal = Terminal::with_options(
            backend,
            TerminalOptions {
                viewport: viewport_for_mode(mode, area),
            },
        )?;

        Ok(Self {
            terminal,
            area,
            alternate_screen,
        })
    }

    /// Draw one frame from the current frontend state.
    pub fn draw(&mut self, app: &mut App) -> Result<()> {
        let next_area = current_terminal_area()?;
        if next_area != self.area {
            self.terminal.resize(next_area)?;
            self.area = next_area;
        }
        self.terminal.draw(|frame| crate::ui::render(frame, app))?;
        Ok(())
    }
}

fn viewport_for_mode(mode: TerminalMode, area: Rect) -> Viewport {
    match mode {
        TerminalMode::Fullscreen => Viewport::Fullscreen,
        TerminalMode::Embedded => Viewport::Fixed(area),
    }
}

fn current_terminal_area() -> io::Result<Rect> {
    let (width, height) = terminal_size()?;
    Ok(fixed_terminal_area(width, height))
}

fn fixed_terminal_area(width: u16, height: u16) -> Rect {
    Rect::new(0, 0, width.max(1), height.max(1))
}

impl Drop for TerminalSession {
    fn drop(&mut self) {
        let _ = disable_raw_mode();
        if self.alternate_screen {
            let _ = execute!(self.terminal.backend_mut(), LeaveAlternateScreen);
        }
        let _ = self.terminal.show_cursor();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fixed_terminal_area_never_collapses_to_zero() {
        assert_eq!(fixed_terminal_area(0, 0), Rect::new(0, 0, 1, 1));
    }

    #[test]
    fn viewport_mode_is_the_only_startup_rendering_difference() {
        let area = Rect::new(0, 0, 80, 24);

        assert_eq!(
            viewport_for_mode(TerminalMode::Fullscreen, area),
            Viewport::Fullscreen
        );
        assert_eq!(
            viewport_for_mode(TerminalMode::Embedded, area),
            Viewport::Fixed(area)
        );
    }
}
