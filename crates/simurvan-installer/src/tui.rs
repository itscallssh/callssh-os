//! The guided install on the Linux console (ADR 0022). Five screens:
//! Simurvan (checks), Where (the disk), You (user, computer, time zone,
//! keyboard), Look again (everything that will happen; type the disk's path
//! to begin), Installing; then Done. Nothing is written before Look again.
//!
//! Colours: the console's 16 slots are set to Simurvan's night palette
//! (DESIGN.md, Chini) for as long as the installer runs, and drawn by index,
//! so the Linux console shows them as they are meant.

use crossterm::event::{self, Event as Ev, KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use ratatui::Terminal;
use ratatui::backend::Backend;
use ratatui::layout::{Constraint, Layout, Rect};
use ratatui::style::{Color, Modifier, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, Borders, Padding, Paragraph, Wrap};
use simurvan_install_core::answers::{self, Answers};
use simurvan_install_core::disks::{self, Disk};
use simurvan_install_core::plan::Plan;
use simurvan_install_core::preflight::{self, Check};
use simurvan_install_core::steps::{self, Env, Event};
use simurvan_system::Machine;
use std::io::Write as _;
use std::sync::mpsc;
use std::time::Duration;

/// Night palette (DESIGN.md) by console slot.
const PALETTE: [(u8, &str); 12] = [
    (0, "0C1430"),  // base
    (1, "FF8577"),  // danger
    (2, "62D394"),  // success
    (3, "F2B54A"),  // warning
    (4, "86A8FF"),  // accent (cobalt)
    (5, "22346E"),  // accent soft
    (6, "4FD1C5"),  // turquoise (firuze)
    (7, "EEF1F8"),  // text
    (8, "1B2752"),  // raised
    (9, "2B3B6E"),  // border
    (10, "B6C0DC"), // subtext
    (11, "8E9AC0"), // muted
];
const BASE: Color = Color::Indexed(0);
const DANGER: Color = Color::Indexed(1);
const OK: Color = Color::Indexed(2);
const WARN: Color = Color::Indexed(3);
const ACCENT: Color = Color::Indexed(4);
const SOFT: Color = Color::Indexed(5);
const FIRUZE: Color = Color::Indexed(6);
const TEXT: Color = Color::Indexed(7);
const BORDER: Color = Color::Indexed(9);
const SUB: Color = Color::Indexed(10);
const MUTED: Color = Color::Indexed(11);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Screen {
    Welcome,
    Where,
    You,
    Look,
    Installing,
    Done,
}

const FIELDS: [&str; 6] = [
    "User name",
    "Password",
    "Password again",
    "Computer name",
    "Time zone",
    "Keyboard",
];

/// Everything the screens show; no terminal in here, so it is tested with
/// ratatui's test backend.
#[derive(Debug)]
pub struct App {
    pub screen: Screen,
    pub checks: Vec<Check>,
    pub disks: Vec<Disk>,
    pub disk: usize,
    pub fields: [String; 6],
    pub field: usize,
    pub error: Option<String>,
    pub typed: String,
    pub plan: Option<Plan>,
    pub step: Option<usize>,
    pub done_steps: usize,
    pub outcome: Option<Result<(), String>>,
    pub tick: usize,
    pub quit: bool,
    pub zoneinfo: std::path::PathBuf,
}

impl App {
    pub fn new(checks: Vec<Check>, disks: Vec<Disk>) -> Self {
        let first = disks.iter().position(Disk::installable).unwrap_or(0);
        Self {
            screen: Screen::Welcome,
            checks,
            disks,
            disk: first,
            fields: [
                String::new(),
                String::new(),
                String::new(),
                "simurvan".into(),
                "UTC".into(),
                "us".into(),
            ],
            field: 0,
            error: None,
            typed: String::new(),
            plan: None,
            step: None,
            done_steps: 0,
            outcome: None,
            tick: 0,
            quit: false,
            zoneinfo: "/usr/share/zoneinfo".into(),
        }
    }

    fn answers(&self) -> Answers {
        Answers {
            disk: self
                .disks
                .get(self.disk)
                .map(|d| d.path.clone())
                .unwrap_or_default(),
            username: self.fields[0].clone(),
            password: self.fields[1].clone(),
            hostname: self.fields[3].clone(),
            timezone: self.fields[4].clone(),
            keymap: self.fields[5].clone(),
            erase: String::new(),
        }
    }

    fn check_field(&self, i: usize) -> Result<(), String> {
        let v = &self.fields[i];
        match i {
            0 => answers::check_username(v),
            1 => answers::check_password(v),
            2 if *v != self.fields[1] => Err("the two passwords differ".into()),
            3 => answers::check_hostname(v),
            4 => answers::check_timezone(&self.zoneinfo, v),
            5 => answers::check_keymap(v),
            _ => Ok(()),
        }
    }

    /// One key. Returns a confirmed plan when the user starts the install.
    #[allow(clippy::too_many_lines, reason = "one match arm per screen")]
    pub fn key(&mut self, k: KeyEvent) -> Option<simurvan_install_core::plan::Confirmed> {
        if k.kind != KeyEventKind::Press {
            return None;
        }
        if k.modifiers.contains(KeyModifiers::CONTROL)
            && k.code == KeyCode::Char('c')
            && self.screen != Screen::Installing
        {
            self.quit = true;
            return None;
        }
        match self.screen {
            Screen::Welcome => match k.code {
                KeyCode::Enter if self.checks.iter().all(|c| c.ok) => {
                    self.screen = Screen::Where;
                    self.error = None;
                }
                KeyCode::Enter => self.error = Some("fix what is marked above first".into()),
                KeyCode::Esc => self.quit = true,
                _ => {}
            },
            Screen::Where => match k.code {
                KeyCode::Up => self.disk = self.disk.saturating_sub(1),
                KeyCode::Down => {
                    self.disk = (self.disk + 1).min(self.disks.len().saturating_sub(1));
                }
                KeyCode::Enter => match self.disks.get(self.disk) {
                    Some(d) if d.installable() => {
                        self.screen = Screen::You;
                        self.error = None;
                    }
                    Some(d) => {
                        self.error = Some(format!(
                            "{} cannot be used: {}",
                            d.path,
                            d.refused.clone().unwrap_or_default()
                        ));
                    }
                    None => self.error = Some("no disk was found".into()),
                },
                KeyCode::Esc => self.screen = Screen::Welcome,
                _ => {}
            },
            Screen::You => match k.code {
                KeyCode::Char(c) => {
                    self.fields[self.field].push(c);
                    self.error = None;
                }
                KeyCode::Backspace => {
                    self.fields[self.field].pop();
                }
                KeyCode::Up | KeyCode::BackTab => self.field = self.field.saturating_sub(1),
                KeyCode::Down | KeyCode::Tab => self.field = (self.field + 1).min(FIELDS.len() - 1),
                KeyCode::Enter => match self.check_field(self.field) {
                    Err(e) => self.error = Some(format!("{}: {e}", FIELDS[self.field])),
                    Ok(()) if self.field + 1 < FIELDS.len() => self.field += 1,
                    Ok(()) => {
                        if let Some((i, e)) = (0..FIELDS.len())
                            .find_map(|i| self.check_field(i).err().map(|e| (i, e)))
                        {
                            self.field = i;
                            self.error = Some(format!("{}: {e}", FIELDS[i]));
                        } else {
                            match Plan::new(&self.disks, self.answers()) {
                                Ok(p) => {
                                    self.plan = Some(p);
                                    self.typed.clear();
                                    self.screen = Screen::Look;
                                    self.error = None;
                                }
                                Err(e) => self.error = Some(e.to_string()),
                            }
                        }
                    }
                },
                KeyCode::Esc => self.screen = Screen::Where,
                _ => {}
            },
            Screen::Look => match k.code {
                KeyCode::Char(c) => self.typed.push(c),
                KeyCode::Backspace => {
                    self.typed.pop();
                }
                KeyCode::Esc => {
                    self.screen = Screen::You;
                    self.error = None;
                }
                KeyCode::Enter => {
                    let plan = self.plan.clone()?;
                    match plan.confirm(&self.typed) {
                        Ok(c) => {
                            self.screen = Screen::Installing;
                            self.error = None;
                            return Some(c);
                        }
                        Err(e) => self.error = Some(e.to_string()),
                    }
                }
                _ => {}
            },
            Screen::Installing => {}
            Screen::Done => {
                if matches!(k.code, KeyCode::Enter | KeyCode::Esc) {
                    self.quit = true;
                }
            }
        }
        None
    }

    pub fn event(&mut self, e: &Event) {
        match e {
            Event::Start(i, _) => self.step = Some(*i),
            Event::Done(i) => self.done_steps = *i + 1,
            Event::Note(_) => {}
        }
    }
}

#[allow(
    clippy::comparison_chain,
    reason = "before, at and after the current screen"
)]
fn header(app: &App) -> Paragraph<'static> {
    let names = ["Simurvan", "Where", "You", "Look again", "Installing"];
    let at = match app.screen {
        Screen::Welcome => 0,
        Screen::Where => 1,
        Screen::You => 2,
        Screen::Look => 3,
        Screen::Installing | Screen::Done => 4,
    };
    let mut spans = vec![Span::styled(
        "  S I M U R V A N   ",
        Style::default().fg(ACCENT).add_modifier(Modifier::BOLD),
    )];
    for (i, n) in names.iter().enumerate() {
        let st = if i == at {
            Style::default()
                .fg(BASE)
                .bg(ACCENT)
                .add_modifier(Modifier::BOLD)
        } else if i < at {
            Style::default().fg(FIRUZE)
        } else {
            Style::default().fg(MUTED)
        };
        spans.push(Span::styled(format!(" {n} "), st));
        spans.push(Span::raw(" "));
    }
    Paragraph::new(vec![Line::raw(""), Line::from(spans)]).style(Style::default().bg(BASE))
}

fn card(title: &str) -> Block<'static> {
    Block::default()
        .borders(Borders::ALL)
        .border_style(Style::default().fg(BORDER))
        .title(Span::styled(
            format!(" {title} "),
            Style::default().fg(TEXT).add_modifier(Modifier::BOLD),
        ))
        .padding(Padding::new(2, 2, 1, 1))
        .style(Style::default().bg(BASE).fg(TEXT))
}

fn hint(s: &str) -> Line<'static> {
    Line::styled(s.to_owned(), Style::default().fg(MUTED))
}

/// Draw the current screen.
#[allow(clippy::too_many_lines, reason = "one match arm per screen")]
pub fn draw(f: &mut ratatui::Frame, app: &App) {
    let area = f.area();
    f.render_widget(Block::default().style(Style::default().bg(BASE)), area);
    let [top, body, foot] = Layout::vertical([
        Constraint::Length(3),
        Constraint::Min(5),
        Constraint::Length(2),
    ])
    .areas(area);
    f.render_widget(header(app), top);
    let inner = centre(body, 96);
    let mut lines: Vec<Line> = Vec::new();
    let title = match app.screen {
        Screen::Welcome => {
            lines.push(Line::styled(
                "Welcome. This puts Simurvan on one whole disk of this computer.",
                Style::default().fg(TEXT),
            ));
            lines.push(hint(
                "Nothing is written until you have seen everything and typed the disk's name.",
            ));
            lines.push(Line::raw(""));
            for c in &app.checks {
                let (mark, col) = if c.ok {
                    ("  ok  ", OK)
                } else {
                    ("  no  ", DANGER)
                };
                lines.push(Line::from(vec![
                    Span::styled(mark, Style::default().fg(col).add_modifier(Modifier::BOLD)),
                    Span::styled(format!("{:<10}", c.name), Style::default().fg(TEXT)),
                    Span::styled(c.detail.clone(), Style::default().fg(SUB)),
                ]));
            }
            "Simurvan"
        }
        Screen::Where => {
            lines.push(Line::styled(
                "Which disk becomes Simurvan's? Everything on it will be erased.",
                Style::default().fg(TEXT),
            ));
            lines.push(Line::raw(""));
            for (i, d) in app.disks.iter().enumerate() {
                let sel = i == app.disk;
                let st = if sel {
                    Style::default()
                        .fg(TEXT)
                        .bg(SOFT)
                        .add_modifier(Modifier::BOLD)
                } else if d.installable() {
                    Style::default().fg(TEXT)
                } else {
                    Style::default().fg(MUTED)
                };
                let mark = if sel { " > " } else { "   " };
                lines.push(Line::styled(format!("{mark}{}", d.summary()), st));
                if let Some(r) = &d.refused {
                    lines.push(Line::styled(
                        format!("     not offered: {r}"),
                        Style::default().fg(MUTED),
                    ));
                } else if d.parts.is_empty() {
                    lines.push(Line::styled("     empty", Style::default().fg(SUB)));
                } else {
                    for p in &d.parts {
                        let what = [
                            p.fstype.clone(),
                            p.label.as_ref().map(|l| format!("\"{l}\"")),
                        ]
                        .into_iter()
                        .flatten()
                        .collect::<Vec<_>>()
                        .join(" ");
                        lines.push(Line::styled(
                            format!("     {}  {}  {what}", p.path, disks::human(p.size)),
                            Style::default().fg(SUB),
                        ));
                    }
                }
            }
            if app.disks.is_empty() {
                lines.push(Line::styled(
                    "No disk was found.",
                    Style::default().fg(DANGER),
                ));
            }
            "Where"
        }
        Screen::You => {
            lines.push(Line::styled(
                "You, and this computer.",
                Style::default().fg(TEXT),
            ));
            lines.push(Line::raw(""));
            for (i, name) in FIELDS.iter().enumerate() {
                let v = if i == 1 || i == 2 {
                    "\u{2022}".repeat(app.fields[i].chars().count())
                } else {
                    app.fields[i].clone()
                };
                let sel = i == app.field;
                let cursor = if sel && app.tick.is_multiple_of(2) {
                    "\u{2581}"
                } else {
                    " "
                };
                lines.push(Line::from(vec![
                    Span::styled(
                        format!("  {name:<16}"),
                        Style::default().fg(if sel { ACCENT } else { SUB }),
                    ),
                    Span::styled(
                        format!(" {v}{cursor} "),
                        if sel {
                            Style::default().fg(TEXT).bg(SOFT)
                        } else {
                            Style::default().fg(TEXT)
                        },
                    ),
                ]));
            }
            lines.push(Line::raw(""));
            lines.push(hint(
                "The user is the computer's administrator (sudo). Time zone like Asia/Tehran.",
            ));
            "You"
        }
        Screen::Look => {
            if let Some(p) = &app.plan {
                lines.push(Line::styled(
                    "Erased, all of it:",
                    Style::default().fg(DANGER).add_modifier(Modifier::BOLD),
                ));
                for l in p.erased() {
                    lines.push(Line::styled(format!("   {l}"), Style::default().fg(TEXT)));
                }
                lines.push(Line::raw(""));
                lines.push(Line::styled(
                    "Then:",
                    Style::default().fg(FIRUZE).add_modifier(Modifier::BOLD),
                ));
                for (i, l) in p.actions().iter().enumerate() {
                    lines.push(Line::styled(
                        format!("   {}. {l}", i + 1),
                        Style::default().fg(SUB),
                    ));
                }
                lines.push(Line::raw(""));
                lines.push(Line::from(vec![
                    Span::styled(
                        format!("Type {} to begin: ", p.disk.path),
                        Style::default().fg(WARN).add_modifier(Modifier::BOLD),
                    ),
                    Span::styled(
                        format!(" {}\u{2581} ", app.typed),
                        Style::default().fg(TEXT).bg(SOFT),
                    ),
                ]));
            }
            "Look again"
        }
        Screen::Installing | Screen::Done => {
            let spin = ["\u{25D0}", "\u{25D3}", "\u{25D1}", "\u{25D2}"][app.tick % 4];
            for (i, s) in steps::STEPS.iter().enumerate() {
                let failed = matches!(app.outcome, Some(Err(_)))
                    && app.step == Some(i)
                    && app.done_steps <= i;
                let (mark, col) = if failed {
                    ("  x ", DANGER)
                } else if i < app.done_steps {
                    ("  \u{2713} ", OK)
                } else if app.step == Some(i) {
                    (spin, ACCENT)
                } else {
                    ("  \u{00B7} ", MUTED)
                };
                let mark = if mark.chars().count() == 1 {
                    format!("  {mark} ")
                } else {
                    mark.to_owned()
                };
                lines.push(Line::from(vec![
                    Span::styled(mark, Style::default().fg(col)),
                    Span::styled(
                        (*s).to_owned(),
                        Style::default().fg(if i < app.done_steps { SUB } else { TEXT }),
                    ),
                ]));
            }
            lines.push(Line::raw(""));
            match &app.outcome {
                Some(Ok(())) => {
                    lines.push(Line::styled(
                        "Simurvan is installed.",
                        Style::default().fg(OK).add_modifier(Modifier::BOLD),
                    ));
                    lines.push(Line::styled(
                        "Remove the USB stick, then press Enter to restart.",
                        Style::default().fg(TEXT),
                    ));
                }
                Some(Err(e)) => {
                    lines.push(Line::styled(
                        "The install stopped.",
                        Style::default().fg(DANGER).add_modifier(Modifier::BOLD),
                    ));
                    lines.push(Line::styled(e.clone(), Style::default().fg(TEXT)));
                    lines.push(hint("The disk will not boot as it is. Press Enter, fix the cause, and start the installer again: it begins by erasing the disk."));
                }
                None => lines.push(hint("This takes 10 to 30 minutes, most of it downloading.")),
            }
            if app.screen == Screen::Done {
                "Done"
            } else {
                "Installing"
            }
        }
    };
    if let Some(e) = &app.error {
        lines.push(Line::raw(""));
        lines.push(Line::styled(e.clone(), Style::default().fg(DANGER)));
    }
    f.render_widget(
        Paragraph::new(lines)
            .block(card(title))
            .wrap(Wrap { trim: false }),
        inner,
    );
    let keys = match app.screen {
        Screen::Welcome => "Enter continue    Esc leave",
        Screen::Where => "\u{2191}\u{2193} choose    Enter this disk    Esc back",
        Screen::You => "type    \u{2191}\u{2193} move    Enter next    Esc back",
        Screen::Look => "type the disk's path    Enter begin    Esc change something",
        Screen::Installing => "please wait",
        Screen::Done => "Enter finish",
    };
    f.render_widget(
        Paragraph::new(Line::styled(
            format!("  {keys}"),
            Style::default().fg(MUTED),
        ))
        .style(Style::default().bg(BASE)),
        foot,
    );
}

fn centre(r: Rect, width: u16) -> Rect {
    let w = width.min(r.width);
    Rect {
        x: r.x + (r.width - w) / 2,
        y: r.y,
        width: w,
        height: r.height,
    }
}

fn set_palette(on: bool) {
    if std::env::var("TERM").as_deref() != Ok("linux") {
        return;
    }
    let mut out = std::io::stdout();
    if on {
        for (i, hex) in PALETTE {
            let _ = write!(out, "\x1b]P{i:X}{hex}");
        }
    } else {
        let _ = write!(out, "\x1b]R");
    }
    let _ = out.flush();
}

/// The guided install, on this terminal. With `reboot`, a finished install
/// restarts the machine when the user leaves the last screen; without
/// (`--no-reboot`), it only unmounts the new system and returns to the shell.
pub fn run(reboot: bool) -> Result<(), String> {
    let m = Machine::system();
    let checks = preflight::checks(&m);
    steps::release_previous(&m, &Env::default());
    let boot = disks::boot_disk(&m);
    let found = disks::discover(&m, boot.as_deref()).map_err(|e| e.to_string())?;
    let mut app = App::new(checks, found);
    set_palette(true);
    crossterm::terminal::enable_raw_mode().map_err(|e| e.to_string())?;
    let mut out = std::io::stdout();
    let _ = crossterm::execute!(
        out,
        crossterm::terminal::EnterAlternateScreen,
        crossterm::cursor::Hide
    );
    let mut term = Terminal::new(ratatui::backend::CrosstermBackend::new(std::io::stdout()))
        .map_err(|e| e.to_string())?;
    let r = event_loop(&mut term, &mut app);
    let _ = crossterm::terminal::disable_raw_mode();
    let _ = crossterm::execute!(
        std::io::stdout(),
        crossterm::terminal::LeaveAlternateScreen,
        crossterm::cursor::Show
    );
    set_palette(false);
    r?;
    if app.outcome == Some(Ok(())) {
        crate::finish(&m)?;
        if reboot {
            let _ = simurvan_system::Exec::output(&m.exec, "systemctl", &["reboot"]);
        }
    }
    Ok(())
}

fn event_loop<B: Backend>(term: &mut Terminal<B>, app: &mut App) -> Result<(), String> {
    let (tx, rx) = mpsc::channel::<Result<Event, Result<(), String>>>();
    loop {
        term.draw(|f| draw(f, app)).map_err(|e| e.to_string())?;
        while let Ok(msg) = rx.try_recv() {
            match msg {
                Ok(e) => app.event(&e),
                Err(outcome) => {
                    app.outcome = Some(outcome);
                    app.screen = Screen::Done;
                }
            }
        }
        if app.quit {
            return Ok(());
        }
        if event::poll(Duration::from_millis(250)).map_err(|e| e.to_string())? {
            if let Ev::Key(k) = event::read().map_err(|e| e.to_string())?
                && let Some(confirmed) = app.key(k)
            {
                let tx = tx.clone();
                std::thread::spawn(move || {
                    let m = Machine::system();
                    let txe = tx.clone();
                    let r = steps::install(&m, &Env::default(), &confirmed, &mut |e| {
                        let _ = txe.send(Ok(e));
                    });
                    let _ = tx.send(Err(r.map_err(|e| e.to_string())));
                });
            }
        } else {
            app.tick = app.tick.wrapping_add(1);
        }
    }
}

/// Every screen with example data, as text, into `dir` (`--render DIR`):
/// what the screens look like without a machine, for review and docs.
///
/// # Errors
///
/// Fails when a file cannot be written.
pub fn render_all(dir: &std::path::Path) -> Result<(), String> {
    let d = disks::parse(
        r#"{"blockdevices":[
          {"path":"/dev/sda","type":"disk","size":16106127360,"model":"USB stick","serial":"1","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/sda1","type":"part","size":1300000000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":["/run/archiso/bootmnt"]}]},
          {"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"Example NVMe SSD","serial":"S64EX","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/nvme0n1p1","type":"part","size":536870912,"fstype":"vfat","label":"EFI","mountpoints":[null]},
                       {"path":"/dev/nvme0n1p2","type":"part","size":511000000000,"fstype":"ext4","label":"old-home","mountpoints":[null]}]}]}"#,
        Some("/dev/sda"),
    )
    .map_err(|e| e.to_string())?;
    let ok = |n: &'static str, d: &str| Check {
        name: n,
        ok: true,
        detail: d.into(),
    };
    let mut a = App::new(
        vec![
            ok("root", "running as root"),
            ok("live ISO", "started from the Simurvan ISO"),
            ok("UEFI", "UEFI firmware"),
            ok("x86_64", "this machine is x86_64"),
            ok("memory", "16012 MiB (2048 MiB needed)"),
        ],
        d,
    );
    a.fields = [
        "saman".into(),
        "secret".into(),
        "secret".into(),
        "simurvan".into(),
        "Asia/Tehran".into(),
        "us".into(),
    ];
    a.field = 4;
    let shots: [(&str, Screen); 5] = [
        ("1-simurvan", Screen::Welcome),
        ("2-where", Screen::Where),
        ("3-you", Screen::You),
        ("4-look-again", Screen::Look),
        ("5-installing", Screen::Installing),
    ];
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    for (name, s) in shots {
        a.screen = s;
        if s == Screen::Look {
            a.plan = Plan::new(&a.disks, a.answers()).ok();
            a.typed = "/dev/nvme0n1".into();
        }
        if s == Screen::Installing {
            a.step = Some(5);
            a.done_steps = 5;
        }
        std::fs::write(dir.join(format!("{name}.txt")), render_text(&a, 100, 34))
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// The text of a screen at a size, for tests and [`render_all`].
pub fn render_text(app: &App, w: u16, h: u16) -> String {
    let mut t = match Terminal::new(ratatui::backend::TestBackend::new(w, h)) {
        Ok(t) => t,
        Err(e) => return e.to_string(),
    };
    if t.draw(|f| draw(f, app)).is_err() {
        return String::new();
    }
    let buf = t.backend().buffer().clone();
    let mut s = String::new();
    for y in 0..h {
        for x in 0..w {
            s.push_str(buf[(x, y)].symbol());
        }
        s.push('\n');
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;
    use crossterm::event::KeyEventState;
    use std::path::Path;

    fn key(c: KeyCode) -> KeyEvent {
        KeyEvent {
            code: c,
            modifiers: KeyModifiers::NONE,
            kind: KeyEventKind::Press,
            state: KeyEventState::NONE,
        }
    }
    fn typ(app: &mut App, s: &str) {
        for c in s.chars() {
            let _ = app.key(key(KeyCode::Char(c)));
        }
    }
    fn app(t: &Path) -> App {
        let d = disks::parse(
            r#"{"blockdevices":[
              {"path":"/dev/sda","type":"disk","size":16106127360,"model":"USB stick","serial":"1","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
               "children":[{"path":"/dev/sda1","type":"part","size":1000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":["/run/archiso/bootmnt"]}]},
              {"path":"/dev/vda","type":"disk","size":42949672960,"model":"QEMU HARDDISK","serial":"QM1","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
               "children":[{"path":"/dev/vda1","type":"part","size":42949672960,"fstype":"ext4","label":"old","mountpoints":[null]}]}]}"#,
            Some("/dev/sda"),
        )
        .unwrap_or_default();
        let ok = |n: &'static str| Check {
            name: n,
            ok: true,
            detail: "fine".into(),
        };
        let mut a = App::new(vec![ok("root"), ok("UEFI")], d);
        assert!(std::fs::create_dir_all(t.join("Asia")).is_ok());
        assert!(std::fs::write(t.join("Asia/Tehran"), "TZif").is_ok());
        assert!(std::fs::write(t.join("UTC"), "TZif").is_ok());
        a.zoneinfo = t.to_owned();
        a
    }

    #[test]
    fn the_whole_flow_needs_the_typed_disk_path() {
        let Ok(t) = tempfile::tempdir() else { return };
        let mut a = app(t.path());
        assert_eq!(a.disk, 1, "the USB stick is not preselected");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.screen, Screen::Where);
        // The stick cannot be chosen.
        let _ = a.key(key(KeyCode::Up));
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.error.as_deref().is_some_and(|e| e.contains("ISO runs")));
        let _ = a.key(key(KeyCode::Down));
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::You);
        typ(&mut a, "Saman");
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.error.is_some(), "uppercase user name accepted");
        for _ in 0..5 {
            let _ = a.key(key(KeyCode::Backspace));
        }
        typ(&mut a, "saman");
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "pw");
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "px");
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.error.as_deref().is_some_and(|e| e.contains("differ")));
        let _ = a.key(key(KeyCode::Backspace));
        typ(&mut a, "w");
        for _ in 0..4 {
            let _ = a.key(key(KeyCode::Enter));
        }
        assert_eq!(a.screen, Screen::Look, "{:?}", a.error);
        let text = render_text(&a, 100, 34);
        assert!(text.contains("Erased, all of it"));
        assert!(text.contains("/dev/vda1") && text.contains("\"old\""));
        assert!(!text.contains("pw"), "password shown");
        typ(&mut a, "/dev/vd");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert!(a.error.is_some());
        typ(&mut a, "a");
        let c = a.key(key(KeyCode::Enter));
        assert!(c.is_some_and(
            |c| c.plan().disk.path == "/dev/vda" && c.plan().answers.username == "saman"
        ));
        assert_eq!(a.screen, Screen::Installing);
    }

    #[test]
    fn every_screen_draws_at_console_sizes() {
        let Ok(t) = tempfile::tempdir() else { return };
        let mut a = app(t.path());
        for s in [
            Screen::Welcome,
            Screen::Where,
            Screen::You,
            Screen::Look,
            Screen::Installing,
            Screen::Done,
        ] {
            a.screen = s;
            for (w, h) in [(80, 25), (100, 37), (160, 50)] {
                let text = render_text(&a, w, h);
                assert!(text.contains("S I M U R V A N"), "{s:?} {w}x{h}");
            }
        }
        a.step = Some(6);
        a.done_steps = 6;
        a.outcome = Some(Err("Install the base system: no space".into()));
        a.screen = Screen::Done;
        assert!(render_text(&a, 100, 37).contains("The install stopped."));
    }
}
