//! The render test: the real LockView with synthetic data through every state
//! the view must handle, with a capture of each.

use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::{app, host, png, studio, styles, video};

const SHELL: &str = include_str!("render.qml");
/// The languages the plugin ships catalogs for: render runs each of them
/// unless `--language` picks one (a long translation can overflow the field).
const SHIPPED: [&str; 2] = ["en", "no"];
/// How many states render.qml captures (capture-0.png and on).
const CAPTURES: usize = 9;

/// An Omarchy language code such as `no` or `pt-BR`.
fn valid_language(code: &str) -> bool {
    let (base, region) = code.split_once('-').unwrap_or((code, ""));
    (2..=3).contains(&base.len())
        && base.bytes().all(|b| b.is_ascii_lowercase())
        && (code.len() == base.len()
            || (region.len() == 2 && region.bytes().all(|b| b.is_ascii_alphabetic())))
}

pub fn run(args: &[String]) -> Result<(), String> {
    let mut choice = host::DEFAULT.to_string();
    let mut language = None;
    let mut rest = args.iter();
    while let Some(arg) = rest.next() {
        let mut value = || rest.next().cloned().ok_or(format!("{arg} needs a value"));
        match arg.as_str() {
            "--host" => choice = value()?,
            "--language" => language = Some(value()?),
            other => return Err(format!("unknown argument {other:?}")),
        }
    }
    let languages = match language {
        Some(code) if valid_language(&code) => vec![code],
        Some(code) => return Err(format!("not a language code: {code:?}")),
        None => SHIPPED.map(String::from).to_vec(),
    };
    let hosts = host::selected(&choice)?;
    let mut failed = Vec::new();
    for (name, shell) in &hosts {
        if hosts.len() > 1 {
            println!("== host {name}: {}", shell.display());
        }
        for (at, language) in languages.iter().enumerate() {
            // The still frames don't depend on the language: the first run only.
            let stills = at == 0;
            match run_host(name, shell, language, stills) {
                Ok(app) => {
                    let mut out = PathBuf::new();
                    if choice == "both" {
                        out.push(name);
                    }
                    if languages.len() > 1 {
                        out.push(language);
                    }
                    keep_captures(&app, &out, stills)?;
                }
                Err(message) => {
                    eprintln!("{message}");
                    failed.push(format!("{name} {language}"));
                }
            }
        }
        // And a video background's switching (see video.rs).
        if let Err(message) = video::run_host(name, shell) {
            eprintln!("{message}");
            failed.push(format!("{name} video"));
        }
    }
    if failed.is_empty() {
        Ok(())
    } else {
        Err(format!("render failed on host {}", failed.join(", ")))
    }
}

fn run_host(name: &str, shell: &Path, language: &str, stills: bool) -> Result<PathBuf, String> {
    let base = app::temp_dir("foamy-lock-render")?;
    let dir = base.join("app");
    app::prepare(&dir, shell)?;
    // The view receives only a generated thumbnail, exactly as in production.
    let pixels: Vec<u8> = (0..256u32)
        .flat_map(|y| (0..256u32).flat_map(move |x| [30 + x / 3, 70 + y / 2, 130 + x / 4]))
        .map(|channel| channel as u8)
        .collect();
    fs::write(dir.join("artwork.png"), png::encode_rgb(256, 256, &pixels))
        .map_err(app::io("artwork.png"))?;
    let scene = SHELL.replace("__STILLS__", if stills { "yes" } else { "no" });
    fs::write(dir.join("shell.qml"), scene).map_err(app::io("shell.qml"))?;
    app::register_types(&dir)?;
    let (success, output) =
        app::run_quickshell(&base, &dir, shell, language, Duration::from_secs(40))?;
    print!("{output}");
    // Plugin warnings fail it (a binding loop or TypeError in one of the
    // states). The scene asks for a missing thumbnail on purpose: Qt's
    // warning about that one file is the error path under test.
    let warnings: Vec<&str> = styles::qml_warnings(&output)
        .into_iter()
        .filter(|line| !(line.contains("Cannot open: ") && line.contains("/missing-thumbnail.png")))
        .collect();
    if !success || !output.contains("PASS:") || !warnings.is_empty() {
        return Err(format!(
            "render failed ({name} {}, language {language}){}; log: {}",
            shell.display(),
            warnings
                .iter()
                .map(|line| format!("\n  {line}"))
                .collect::<String>(),
            base.display()
        ));
    }
    // What the user reads, in the languages the plugin ships (other
    // languages: any text; render.qml refuses an empty or undrawn one).
    let (title, failure, busy) = match language {
        "en" => ("Preview", "Authentication failed (1)", "Checking…"),
        "no" => (
            "Forhåndsvisning",
            "Godkjenning mislyktes (1)",
            "Kontrollerer…",
        ),
        _ => ("", "", ""),
    };
    for (what, text) in [
        ("preview banner", title),
        ("failure", failure),
        ("busy", busy),
    ] {
        if !output.contains(&format!("PASS: {what} reads \"{text}")) {
            return Err(format!(
                "the {what} text doesn't read {text:?} ({name}, language {language}); log: {}",
                base.display()
            ));
        }
    }
    if stills {
        check_stills(&output, &base, &dir)?;
    }
    check_artwork_drawn(&output, &dir)?;
    println!(
        "Renders ({name} {}, language {language}): {}",
        shell.display(),
        dir.display()
    );
    Ok(dir)
}

/// Every animation's still frame, the same twice (deterministic).
fn check_stills(output: &str, base: &Path, dir: &Path) -> Result<(), String> {
    if !output.contains("PASS: every animation's still frame") {
        return Err(format!(
            "the animations' still frames are missing; log: {}",
            base.display()
        ));
    }
    for name in app::drawn_sources()? {
        let path = dir.join(format!("capture-animation-{name}.png"));
        let bytes = fs::read(&path).map_err(app::io(path.display()))?;
        let again = dir.join(format!("capture-animation-{name}-again.png"));
        if fs::read(&again).map_err(app::io(again.display()))? != bytes {
            return Err(format!(
                "the {name} still frame differs when drawn again: {}",
                dir.display()
            ));
        }
    }
    Ok(())
}

/// The media card's cover thumbnail actually renders under software rendering
/// (not blanked out by an unguarded MultiEffect layer).
fn check_artwork_drawn(output: &str, dir: &Path) -> Result<(), String> {
    let line = output
        .lines()
        .find_map(|line| line.split("RENDER_ART ").nth(1))
        .ok_or("no RENDER_ART line")?;
    let nums: Vec<i64> = line
        .split_whitespace()
        .filter_map(|v| v.parse().ok())
        .collect();
    let [x, y, w, h] = nums[..] else {
        return Err(format!("bad RENDER_ART line: {line}"));
    };
    let path = dir.join("capture-0.ppm");
    let bytes = fs::read(&path).map_err(app::io(path.display()))?;
    let (width, height, pixels) =
        studio::read_ppm(&bytes).ok_or(format!("{} isn't a P6 PPM", path.display()))?;
    let (x0, y0) = (x.max(0) as usize, y.max(0) as usize);
    let (x1, y1) = (
        ((x + w).max(0) as usize).min(width),
        ((y + h).max(0) as usize).min(height),
    );
    let mut blue_sum = 0f64;
    let mut count = 0f64;
    for py in y0..y1 {
        for px in x0..x1 {
            blue_sum += f64::from(pixels[(py * width + px) * 3 + 2]);
            count += 1.0;
        }
    }
    let mean_blue = if count > 0.0 { blue_sum / count } else { 0.0 };
    let std = studio::contrast(width, height, pixels, (x, y, w, h));
    if mean_blue < 110.0 || std < 4.0 {
        return Err(format!(
            "the media card's artwork looks blank under software rendering (mean blue {mean_blue:.1}, contrast {std:.1}); {}",
            path.display()
        ));
    }
    Ok(())
}

/// With FOAMY_RENDER_OUT set, copy the captures there, into `sub` (the
/// host with `both`, the language when several run).
fn keep_captures(app: &Path, sub: &Path, stills: bool) -> Result<(), String> {
    let Some(out) = std::env::var_os("FOAMY_RENDER_OUT").filter(|value| !value.is_empty()) else {
        return Ok(());
    };
    let out = PathBuf::from(out).join(sub);
    fs::create_dir_all(&out).map_err(app::io(out.display()))?;
    for index in 0..CAPTURES {
        let name = format!("capture-{index}.png");
        fs::copy(app.join(&name), out.join(&name)).map_err(app::io(&name))?;
    }
    fs::copy(
        app.join("capture-banner.png"),
        out.join("capture-banner.png"),
    )
    .map_err(app::io("capture-banner.png"))?;
    if !stills {
        return Ok(());
    }
    for name in app::drawn_sources()? {
        let file = format!("capture-animation-{name}.png");
        fs::copy(app.join(&file), out.join(&file)).map_err(app::io(&file))?;
    }
    Ok(())
}
