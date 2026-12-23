//! The cat with headphones in the header, two pixels to a character.

use ratatui::style::{Color, Style};
use ratatui::text::{Line, Span};

use crate::ui::{ACCENT, colors};

pub const WIDTH: u16 = 18;
pub const HEIGHT: u16 = 5;

/// h: headband, c: ear cup, o: body, e: eye or nose, .: nothing
const PIXELS: [&str; 9] = [
    "...oo.....oo..",
    "...ohhhhhhho..",
    ".ccooooooooocc",
    ".ccooeoooeoocc",
    ".ccooooeoooocc",
    "...ooooooooo..",
    "...ooooooooo..",
    "....oo...oo...",
    "....oo...oo...",
];

#[derive(PartialEq, Eq)]
pub struct Pose {
    down: bool,
    blink: bool,
    note: usize,
}

/// Four frames a second: nods to the music, blinks now and then.
pub fn pose(frame: usize) -> Pose {
    Pose { down: frame / 2 % 2 == 1, blink: frame % 18 == 9, note: frame / 4 % 4 }
}

pub fn lines(frame: usize) -> Vec<Line<'static>> {
    let pose = pose(frame);
    let pixel = |x: usize, y: usize| -> Option<Color> {
        // The feet stay on the ground while the rest nods.
        let row = if y >= 8 { y - 1 } else { y.checked_sub(usize::from(pose.down))? };
        let row = if pose.down || y >= 8 { row } else { y };
        match PIXELS.get(row)?.as_bytes()[x] {
            b'h' => Some(Color::Rgb(150, 146, 138)),
            b'c' => Some(Color::Rgb(112, 108, 101)),
            b'o' => Some(ACCENT),
            b'e' if pose.blink => Some(ACCENT),
            // Without colours the eyes are holes.
            b'e' => colors().then_some(Color::Rgb(38, 33, 30)),
            _ => None,
        }
    };
    let notes = [["♪", " "], [" ", "♫"], [" ", "♪"], ["♫", " "]][pose.note];
    (0..usize::from(HEIGHT))
        .map(|line| {
            let mut spans: Vec<Span> = (0..PIXELS[0].len())
                .map(|x| match (pixel(x, line * 2), pixel(x, line * 2 + 1)) {
                    (None, None) => Span::raw(" "),
                    (Some(top), None) => Span::styled("▀", Style::new().fg(top)),
                    (None, Some(bottom)) => Span::styled("▄", Style::new().fg(bottom)),
                    (Some(top), Some(bottom)) if top == bottom || !colors() => Span::styled("█", Style::new().fg(top)),
                    (Some(top), Some(bottom)) => Span::styled("▀", Style::new().fg(top).bg(bottom)),
                })
                .collect();
            if line < 2 {
                spans.push(Span::styled(format!(" {}", notes[line]), Style::new().fg(ACCENT)));
            }
            Line::from(spans)
        })
        .collect()
}
