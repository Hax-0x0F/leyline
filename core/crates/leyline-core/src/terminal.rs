//! The terminal's look on this computer: a light and a dark palette, the
//! font and its size (ADR 0033, section 7).
//!
//! **Local settings of this computer, never workspace data**: a shared
//! workspace has no field for them and cannot change anyone's terminal. The
//! core does no I/O: it holds the values, checks them, and encodes and
//! decodes them as JSON for a shell to keep (macOS: its preferences, not
//! the keychain, since nothing here is secret).
//!
//! The defaults are SF Mono at 13 pt, the macOS default size, and two
//! palettes whose contrast the tests below check (WCAG 2.x contrast ratio):
//!
//! | Pair | Light | Dark |
//! |---|---|---|
//! | foreground on background | 16.83 | 14.92 |
//! | cursor on background | 16.83 | 14.92 |
//! | foreground on selection | 13.30 | 9.58 |
//! | each ANSI colour on background | at least 5.06 | at least 4.84 |
//!
//! A coloured ANSI text on the selection is lower (at least 4.00 in the
//! light palette and 3.83 in the dark one, not counting black and bright
//! black).
//!
//! Each default palette has a fixed **Increase Contrast** variant
//! ([`Palette::light_contrast`], [`Palette::dark_contrast`]). A variant keeps
//! the hue and saturation of each colour and changes only its lightness; the
//! dark one is on black. The variants are not part of the stored settings:
//! the shell shows them instead of the stored palettes while the system asks
//! for more contrast.
//!
//! | Pair | Light, increased | Dark, increased |
//! |---|---|---|
//! | foreground on background | 21.00 | 21.00 |
//! | cursor on background | 21.00 | 21.00 |
//! | foreground on selection | 13.70 | 12.87 |
//! | each ANSI colour on background | at least 7.53 | at least 7.53 |
//!
//! A coloured ANSI text on the selection is at least 4.5 in both variants,
//! black and bright black not counted.

use std::fmt;

use serde::{Deserialize, Serialize};

/// The format of the stored settings. A newer one is not read.
pub const TERMINAL_FORMAT: &str = "leyline.terminal/1";

/// The default font: the system's monospaced font.
pub const DEFAULT_FONT: &str = "SF Mono";

/// The default size in points.
pub const DEFAULT_SIZE: f64 = 13.0;

/// The smallest and the largest size in points.
pub const SIZE_RANGE: (f64, f64) = (8.0, 48.0);

/// The longest font name, in bytes.
pub const MAX_FONT_NAME: usize = 128;

/// The largest stored settings that are read, in bytes.
pub const MAX_TERMINAL_SETTINGS: usize = 16 * 1024;

/// A colour, kept as `#rrggbb`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Rgb(pub u8, pub u8, pub u8);

impl Rgb {
    /// Reads `#rrggbb`, with upper or lower case digits.
    #[must_use]
    pub fn parse(text: &str) -> Option<Rgb> {
        let digits = text.strip_prefix('#')?;
        if digits.len() != 6 || !digits.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let byte = |i: usize| u8::from_str_radix(&digits[i..i + 2], 16).ok();
        Some(Rgb(byte(0)?, byte(2)?, byte(4)?))
    }

    fn channel(value: u8) -> f64 {
        let c = f64::from(value) / 255.0;
        if c <= 0.039_28 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    }

    /// The relative luminance, 0 (black) to 1 (white).
    #[must_use]
    pub fn luminance(self) -> f64 {
        0.2126 * Rgb::channel(self.0)
            + 0.7152 * Rgb::channel(self.1)
            + 0.0722 * Rgb::channel(self.2)
    }

    /// The WCAG contrast ratio with another colour, 1 to 21.
    #[must_use]
    pub fn contrast(self, other: Rgb) -> f64 {
        let (a, b) = (self.luminance(), other.luminance());
        let (light, dark) = if a >= b { (a, b) } else { (b, a) };
        (light + 0.05) / (dark + 0.05)
    }
}

impl fmt::Display for Rgb {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "#{:02x}{:02x}{:02x}", self.0, self.1, self.2)
    }
}

impl Serialize for Rgb {
    fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for Rgb {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Rgb, D::Error> {
        let text = String::deserialize(deserializer)?;
        Rgb::parse(&text).ok_or_else(|| serde::de::Error::custom("a colour is `#rrggbb`"))
    }
}

/// One palette: the 16 ANSI colours (0 to 7 normal, 8 to 15 bright), the
/// background, the foreground, the cursor and the selection.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Palette {
    /// ANSI colours 0 to 15.
    pub ansi: [Rgb; 16],
    /// The background.
    pub background: Rgb,
    /// The text colour.
    pub foreground: Rgb,
    /// The cursor.
    pub cursor: Rgb,
    /// The background of selected text.
    pub selection: Rgb,
}

const fn rgb(hex: u32) -> Rgb {
    let [_, r, g, b] = hex.to_be_bytes();
    Rgb(r, g, b)
}

impl Palette {
    /// The default light palette.
    #[must_use]
    pub fn light() -> Palette {
        Palette {
            ansi: [
                rgb(0x1D_1D1F),
                rgb(0xB3_261E),
                rgb(0x1B_7A2B),
                rgb(0x8A_5A00),
                rgb(0x1A_5FB4),
                rgb(0x8E_3FA8),
                rgb(0x0B_7A87),
                rgb(0x5C_5C60),
                rgb(0x5C_5C60),
                rgb(0xC4_271B),
                rgb(0x1B_7A2B),
                rgb(0x7A_5200),
                rgb(0x1A_5FB4),
                rgb(0x8E_3FA8),
                rgb(0x0B_7A87),
                rgb(0x3A_3A3C),
            ],
            background: rgb(0xFF_FFFF),
            foreground: rgb(0x1D_1D1F),
            cursor: rgb(0x1D_1D1F),
            selection: rgb(0xD6_E6FD),
        }
    }

    /// The default dark palette.
    #[must_use]
    pub fn dark() -> Palette {
        Palette {
            ansi: [
                rgb(0x8A_8A8F),
                rgb(0xFF_6B62),
                rgb(0x5F_D26F),
                rgb(0xE5_B53C),
                rgb(0x6F_A8FF),
                rgb(0xD5_8CF0),
                rgb(0x4F_D1DD),
                rgb(0xD1_D1D6),
                rgb(0xA0_A0A6),
                rgb(0xFF_8A80),
                rgb(0x7B_E38A),
                rgb(0xFF_D060),
                rgb(0x8F_BBFF),
                rgb(0xE3_A6F7),
                rgb(0x74_E1EA),
                rgb(0xFF_FFFF),
            ],
            background: rgb(0x1E_1E20),
            foreground: rgb(0xF2_F2F7),
            cursor: rgb(0xF2_F2F7),
            selection: rgb(0x2A_3F5C),
        }
    }

    /// The light palette with Increase Contrast.
    #[must_use]
    pub fn light_contrast() -> Palette {
        Palette {
            ansi: [
                rgb(0x14_1416),
                rgb(0x9A_211A),
                rgb(0x15_6122),
                rgb(0x75_4C00),
                rgb(0x16_519A),
                rgb(0x79_3690),
                rgb(0x08_5D67),
                rgb(0x4F_4F52),
                rgb(0x4F_4F52),
                rgb(0xA3_2016),
                rgb(0x15_6122),
                rgb(0x69_4600),
                rgb(0x16_519A),
                rgb(0x79_3690),
                rgb(0x08_5D67),
                rgb(0x31_3133),
            ],
            background: rgb(0xFF_FFFF),
            foreground: rgb(0x00_0000),
            cursor: rgb(0x00_0000),
            selection: rgb(0xB4_D3FF),
        }
    }

    /// The dark palette with Increase Contrast.
    #[must_use]
    pub fn dark_contrast() -> Palette {
        Palette {
            ansi: [
                rgb(0x9B_9B9F),
                rgb(0xFF_6B62),
                rgb(0x5F_D26F),
                rgb(0xE5_B53C),
                rgb(0x6F_A8FF),
                rgb(0xD5_8CF0),
                rgb(0x4F_D1DD),
                rgb(0xD1_D1D6),
                rgb(0xA0_A0A6),
                rgb(0xFF_8A80),
                rgb(0x7B_E38A),
                rgb(0xFF_D060),
                rgb(0x8F_BBFF),
                rgb(0xE3_A6F7),
                rgb(0x74_E1EA),
                rgb(0xFF_FFFF),
            ],
            background: rgb(0x00_0000),
            foreground: rgb(0xFF_FFFF),
            cursor: rgb(0xFF_FFFF),
            selection: rgb(0x16_3258),
        }
    }
}

/// The terminal's settings on this computer.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TerminalSettings {
    /// The palette used in a light appearance.
    pub light: Palette,
    /// The palette used in a dark appearance.
    pub dark: Palette,
    /// The font's name. The shell offers monospaced fonts only and checks
    /// that the font exists; the core checks only that it is plain text.
    pub font: String,
    /// The size in points.
    pub size: f64,
}

impl Default for TerminalSettings {
    fn default() -> TerminalSettings {
        TerminalSettings {
            light: Palette::light(),
            dark: Palette::dark(),
            font: DEFAULT_FONT.to_owned(),
            size: DEFAULT_SIZE,
        }
    }
}

/// Why settings are refused.
#[derive(Clone, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum TerminalSettingsError {
    /// The font's name is empty, too long or has a control character.
    BadFont,
    /// The size is not a number in [`SIZE_RANGE`].
    BadSize,
    /// More than [`MAX_TERMINAL_SETTINGS`] bytes.
    TooLarge,
    /// A newer format than this version reads.
    NewerFormat(String),
    /// Not settings in this format: damaged, or with a field that this
    /// version does not know.
    Damaged,
}

impl fmt::Display for TerminalSettingsError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            TerminalSettingsError::BadFont => {
                f.write_str("the font name is empty, over 128 bytes or has a control character")
            }
            TerminalSettingsError::BadSize => {
                write!(
                    f,
                    "the size must be from {} to {} points",
                    SIZE_RANGE.0, SIZE_RANGE.1
                )
            }
            TerminalSettingsError::TooLarge => f.write_str("the stored settings are too large"),
            TerminalSettingsError::NewerFormat(format) => {
                write!(f, "the settings are in a newer format ({format})")
            }
            TerminalSettingsError::Damaged => f.write_str("the stored settings are damaged"),
        }
    }
}

impl std::error::Error for TerminalSettingsError {}

impl TerminalSettings {
    /// Checks the font and the size. Colours are checked as they are read.
    ///
    /// # Errors
    ///
    /// See [`TerminalSettingsError`].
    pub fn check(&self) -> Result<(), TerminalSettingsError> {
        let font = self.font.trim();
        if font.is_empty() || font.len() > MAX_FONT_NAME || self.font.chars().any(char::is_control)
        {
            return Err(TerminalSettingsError::BadFont);
        }
        if !self.size.is_finite() || self.size < SIZE_RANGE.0 || self.size > SIZE_RANGE.1 {
            return Err(TerminalSettingsError::BadSize);
        }
        Ok(())
    }

    /// The settings in their stored form: a JSON object with `format` and
    /// the fields.
    ///
    /// # Panics
    ///
    /// Never: the settings are plain data with text keys.
    #[must_use]
    pub fn encode(&self) -> Vec<u8> {
        let mut value = serde_json::to_value(self).expect("plain data");
        if let Some(map) = value.as_object_mut() {
            map.insert("format".to_owned(), TERMINAL_FORMAT.into());
        }
        serde_json::to_vec_pretty(&value).expect("plain data")
    }

    /// Reads stored settings, strictly: any field this version does not know
    /// refuses them, as does a colour that is not `#rrggbb`.
    ///
    /// # Errors
    ///
    /// See [`TerminalSettingsError`].
    pub fn decode(bytes: &[u8]) -> Result<TerminalSettings, TerminalSettingsError> {
        if bytes.len() > MAX_TERMINAL_SETTINGS {
            return Err(TerminalSettingsError::TooLarge);
        }
        let mut value: serde_json::Value =
            serde_json::from_slice(bytes).map_err(|_| TerminalSettingsError::Damaged)?;
        let map = value
            .as_object_mut()
            .ok_or(TerminalSettingsError::Damaged)?;
        match map.remove("format") {
            Some(serde_json::Value::String(format)) if format == TERMINAL_FORMAT => {}
            Some(serde_json::Value::String(format)) if format.starts_with("leyline.terminal/") => {
                return Err(TerminalSettingsError::NewerFormat(format));
            }
            _ => return Err(TerminalSettingsError::Damaged),
        }
        let settings: TerminalSettings =
            serde_json::from_value(value).map_err(|_| TerminalSettingsError::Damaged)?;
        settings.check()?;
        Ok(settings)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all(palette: &Palette) -> impl Iterator<Item = (String, Rgb)> + '_ {
        palette
            .ansi
            .iter()
            .enumerate()
            .map(|(i, c)| (format!("ansi {i}"), *c))
    }

    #[test]
    fn the_defaults_are_sf_mono_at_13_points() {
        let settings = TerminalSettings::default();
        assert_eq!(settings.font, "SF Mono");
        assert!((settings.size - 13.0).abs() < f64::EPSILON);
        assert_eq!(settings.check(), Ok(()));
    }

    #[test]
    fn the_contrast_of_the_known_pairs_is_computed_as_wcag_says() {
        let black = Rgb(0, 0, 0);
        let white = Rgb(255, 255, 255);
        assert!((black.contrast(white) - 21.0).abs() < 1e-9);
        assert!((white.contrast(white) - 1.0).abs() < 1e-9);
        // A well-known value: #767676 on white is 4.54.
        assert!((Rgb(0x76, 0x76, 0x76).contrast(white) - 4.54).abs() < 0.01);
    }

    #[test]
    fn both_palettes_have_readable_contrast() {
        for (name, palette) in [("light", Palette::light()), ("dark", Palette::dark())] {
            let bg = palette.background;
            assert!(palette.foreground.contrast(bg) >= 7.0, "{name} text");
            assert!(palette.cursor.contrast(bg) >= 3.0, "{name} cursor");
            assert!(
                palette.foreground.contrast(palette.selection) >= 4.5,
                "{name} text on selection"
            );
            for (what, colour) in all(&palette) {
                assert!(
                    colour.contrast(bg) >= 4.5,
                    "{name} {what}: {}",
                    colour.contrast(bg)
                );
            }
            // Coloured text on the selection stays at 3.8 or more, black and
            // bright black excepted: they are backgrounds more than text.
            for (i, colour) in palette.ansi.iter().enumerate() {
                if matches!(i, 0 | 8) {
                    continue;
                }
                let ratio = colour.contrast(palette.selection);
                assert!(ratio >= 3.8, "{name} ansi {i} on selection: {ratio}");
            }
        }
    }

    /// The hue in degrees, or `None` for a grey.
    fn hue(Rgb(r, g, b): Rgb) -> Option<f64> {
        let (r, g, b) = (f64::from(r), f64::from(g), f64::from(b));
        let (max, min) = (r.max(g).max(b), r.min(g).min(b));
        // The greys of the palettes are slightly blue.
        if max - min <= 8.0 {
            return None;
        }
        let sixth = if (max - r).abs() < f64::EPSILON {
            (g - b) / (max - min)
        } else if (max - g).abs() < f64::EPSILON {
            (b - r) / (max - min) + 2.0
        } else {
            (r - g) / (max - min) + 4.0
        };
        Some((sixth * 60.0).rem_euclid(360.0))
    }

    #[test]
    fn the_increase_contrast_palettes_reach_their_ratios() {
        for (name, palette, usual) in [
            ("light", Palette::light_contrast(), Palette::light()),
            ("dark", Palette::dark_contrast(), Palette::dark()),
        ] {
            let bg = palette.background;
            assert!(palette.foreground.contrast(bg) >= 12.0, "{name} text");
            assert!(palette.cursor.contrast(bg) >= 7.0, "{name} cursor");
            assert!(
                palette.foreground.contrast(palette.selection) >= 7.0,
                "{name} text on selection"
            );
            for (i, colour) in palette.ansi.iter().enumerate() {
                let ratio = colour.contrast(bg);
                assert!(ratio >= 7.0, "{name} ansi {i}: {ratio}");
                // Always more than the default palette gives.
                assert!(
                    ratio > usual.ansi[i].contrast(usual.background),
                    "{name} ansi {i} is not above the default"
                );
                if !matches!(i, 0 | 8) {
                    let ratio = colour.contrast(palette.selection);
                    assert!(ratio >= 4.5, "{name} ansi {i} on selection: {ratio}");
                }
                match (hue(*colour), hue(usual.ansi[i])) {
                    (Some(a), Some(b)) => {
                        assert!((a - b).abs() <= 2.0, "{name} ansi {i} hue: {b} to {a}");
                    }
                    (a, b) => assert_eq!(a, b, "{name} ansi {i} hue"),
                }
            }
        }
    }

    #[test]
    fn the_numbers_in_the_module_text_are_the_measured_ones() {
        let (light, dark) = (Palette::light(), Palette::dark());
        let round = |x: f64| (x * 100.0).round() / 100.0;
        assert!((round(light.foreground.contrast(light.background)) - 16.83).abs() < 1e-9);
        assert!((round(dark.foreground.contrast(dark.background)) - 14.92).abs() < 1e-9);
        assert!((round(light.foreground.contrast(light.selection)) - 13.30).abs() < 1e-9);
        assert!((round(dark.foreground.contrast(dark.selection)) - 9.58).abs() < 1e-9);
        let least = |p: &Palette| {
            p.ansi
                .iter()
                .map(|c| c.contrast(p.background))
                .fold(f64::MAX, f64::min)
        };
        assert!((round(least(&light)) - 5.06).abs() < 1e-9);
        assert!((round(least(&dark)) - 4.84).abs() < 1e-9);

        for (palette, on_selection) in [
            (Palette::light_contrast(), 13.70),
            (Palette::dark_contrast(), 12.87),
        ] {
            let p = &palette;
            assert!((round(p.foreground.contrast(p.background)) - 21.0).abs() < 1e-9);
            assert!((round(p.cursor.contrast(p.background)) - 21.0).abs() < 1e-9);
            assert!((round(p.foreground.contrast(p.selection)) - on_selection).abs() < 1e-9);
            assert!((round(least(p)) - 7.53).abs() < 1e-9);
        }
    }

    #[test]
    fn settings_round_trip_through_their_stored_form() {
        let mut settings = TerminalSettings {
            font: "Menlo".to_owned(),
            size: 15.5,
            ..TerminalSettings::default()
        };
        settings.dark.cursor = Rgb(0x12, 0xab, 0xEF);
        let bytes = settings.encode();
        assert_eq!(TerminalSettings::decode(&bytes), Ok(settings));
        let text = String::from_utf8(bytes).expect("text");
        assert!(text.contains("\"format\": \"leyline.terminal/1\""));
        assert!(
            text.contains("#12abef"),
            "colours are `#rrggbb` in lower case"
        );
        let defaults = TerminalSettings::default();
        assert_eq!(TerminalSettings::decode(&defaults.encode()), Ok(defaults));
    }

    #[test]
    fn bad_values_and_unknown_fields_are_refused() {
        let good = TerminalSettings::default();
        let with = |edit: &dyn Fn(&mut serde_json::Value)| {
            let mut v: serde_json::Value = serde_json::from_slice(&good.encode()).expect("json");
            edit(&mut v);
            TerminalSettings::decode(&serde_json::to_vec(&v).expect("json"))
        };
        assert_eq!(with(&|_| {}), Ok(good.clone()));
        assert_eq!(
            with(&|v| v["size"] = 7.9.into()),
            Err(TerminalSettingsError::BadSize)
        );
        assert_eq!(
            with(&|v| v["size"] = 49.into()),
            Err(TerminalSettingsError::BadSize)
        );
        assert_eq!(
            with(&|v| v["font"] = "".into()),
            Err(TerminalSettingsError::BadFont)
        );
        assert_eq!(
            with(&|v| v["font"] = "A\nB".into()),
            Err(TerminalSettingsError::BadFont)
        );
        assert_eq!(
            with(&|v| v["light"]["background"] = "red".into()),
            Err(TerminalSettingsError::Damaged)
        );
        assert_eq!(
            with(&|v| v["light"]["cursor"] = "#fff".into()),
            Err(TerminalSettingsError::Damaged)
        );
        assert_eq!(
            with(&|v| v["light"]["ansi"] = serde_json::json!(["#000000"])),
            Err(TerminalSettingsError::Damaged)
        );
        assert_eq!(
            with(&|v| v["shell"] = "/bin/sh".into()),
            Err(TerminalSettingsError::Damaged)
        );
        assert_eq!(
            with(&|v| v["format"] = "leyline.terminal/2".into()),
            Err(TerminalSettingsError::NewerFormat(
                "leyline.terminal/2".to_owned()
            ))
        );
        assert_eq!(
            with(&|v| {
                v.as_object_mut().expect("map").remove("format");
            }),
            Err(TerminalSettingsError::Damaged)
        );
        assert_eq!(
            TerminalSettings::decode(b"not json"),
            Err(TerminalSettingsError::Damaged)
        );
        assert_eq!(
            TerminalSettings::decode(&vec![b' '; MAX_TERMINAL_SETTINGS + 1]),
            Err(TerminalSettingsError::TooLarge)
        );
    }
}
