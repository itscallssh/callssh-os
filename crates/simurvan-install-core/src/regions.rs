//! Time zones by country, and console keymaps, as lists to pick from
//! (ADR 0024 decisions 2 and 3). Read from the live ISO's own tzdata and
//! kbd, so the list always matches the zones and keymaps that exist.

use std::path::Path;

/// One row of the region list: a country and one of its zones.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Zone {
    pub country: String,
    /// ISO 3166 two-letter code.
    pub code: String,
    pub city: String,
    /// The tz name (`Asia/Tehran`).
    pub zone: String,
    /// Other names people type for the country.
    pub aliases: &'static [&'static str],
}

impl Zone {
    /// `Iran — Tehran (Asia/Tehran)`, or `UTC`.
    pub fn label(&self) -> String {
        if self.code.is_empty() {
            self.zone.clone()
        } else {
            format!("{} \u{2014} {} ({})", self.country, self.city, self.zone)
        }
    }
}

fn aliases(code: &str) -> &'static [&'static str] {
    match code {
        "IR" => &["persia", "\u{627}\u{6cc}\u{631}\u{627}\u{646}"],
        "US" => &["usa", "america"],
        "GB" => &["uk", "england", "britain"],
        "AE" => &["uae", "emirates", "dubai"],
        "DE" => &["deutschland"],
        "NL" => &["holland"],
        "KR" => &["korea"],
        "CZ" => &["czechia"],
        "TR" => &["turkiye"],
        _ => &[],
    }
}

/// Fold what people do not type: case, the accents of Latin letters, and
/// the `_` and `/` of zone names.
pub fn fold(s: &str) -> String {
    s.chars()
        .flat_map(char::to_lowercase)
        .map(|c| match c {
            '\u{e0}'..='\u{e5}' => 'a',
            '\u{e7}' => 'c',
            '\u{e8}'..='\u{eb}' => 'e',
            '\u{ec}'..='\u{ef}' => 'i',
            '\u{f1}' => 'n',
            '\u{f2}'..='\u{f6}' | '\u{f8}' => 'o',
            '\u{f9}'..='\u{fc}' => 'u',
            '\u{fd}' | '\u{ff}' => 'y',
            '_' | '/' | '-' => ' ',
            other => other,
        })
        .collect()
}

/// The region list from `zoneinfo`'s `iso3166.tab` and `zone1970.tab`: UTC
/// first, then one row per country and zone, by country then city. A zone
/// shared by several countries appears under each.
pub fn zones(zoneinfo: &Path) -> Vec<Zone> {
    let mut out = vec![Zone {
        country: String::new(),
        code: String::new(),
        city: String::new(),
        zone: "UTC".into(),
        aliases: &["utc", "gmt"],
    }];
    let names = std::fs::read_to_string(zoneinfo.join("iso3166.tab")).unwrap_or_default();
    let country = |code: &str| {
        names
            .lines()
            .filter(|l| !l.starts_with('#'))
            .find_map(|l| {
                let (c, n) = l.split_once('\t')?;
                (c == code).then(|| n.trim().to_owned())
            })
            .unwrap_or_else(|| code.to_owned())
    };
    let tab = std::fs::read_to_string(zoneinfo.join("zone1970.tab")).unwrap_or_default();
    let mut rows = Vec::new();
    for l in tab.lines().filter(|l| !l.starts_with('#')) {
        let f: Vec<&str> = l.split('\t').collect();
        let (Some(codes), Some(zone)) = (f.first(), f.get(2)) else {
            continue;
        };
        // A zone named here must exist as a file: the installer links it.
        if !zoneinfo.join(zone).is_file() {
            continue;
        }
        let city = zone.rsplit('/').next().unwrap_or(zone).replace('_', " ");
        for code in codes.split(',') {
            rows.push(Zone {
                country: country(code),
                code: code.to_owned(),
                city: city.clone(),
                zone: (*zone).to_owned(),
                aliases: aliases(code),
            });
        }
    }
    rows.sort_by(|a, b| (fold(&a.country), &a.city).cmp(&(fold(&b.country), &b.city)));
    out.extend(rows);
    out
}

/// The rows matching `query`, best first: a country (or alias) that starts
/// with it, then a city that does, then anything containing it (country,
/// code, city, zone). An empty query keeps the list as it is.
pub fn filter(zones: &[Zone], query: &str) -> Vec<usize> {
    let q = fold(query.trim());
    if q.is_empty() {
        return (0..zones.len()).collect();
    }
    let mut ranked: Vec<(u8, usize)> = Vec::new();
    for (i, z) in zones.iter().enumerate() {
        let country = fold(&z.country);
        let city = fold(&z.city);
        let zone = fold(&z.zone);
        let rank = if country.starts_with(&q)
            || z.aliases.iter().any(|a| fold(a).starts_with(&q))
            || fold(&z.code) == q
        {
            0
        } else if city.starts_with(&q) {
            1
        } else if country.contains(&q) || city.contains(&q) || zone.contains(&q) {
            2
        } else {
            continue;
        };
        ranked.push((rank, i));
    }
    ranked.sort_unstable();
    ranked.into_iter().map(|(_, i)| i).collect()
}

/// Layouts most people look for, shown first.
const COMMON: [&str; 10] = [
    "us", "uk", "de", "fr", "es", "it", "ru", "tr", "br-abnt2", "dvorak",
];

/// The console keymaps under `kbd` (`/usr/share/kbd/keymaps`), common
/// layouts first, then the rest by name; never the `include` fragments.
pub fn keymaps(kbd: &Path) -> Vec<String> {
    let mut found = Vec::new();
    let mut stack = vec![kbd.to_path_buf()];
    while let Some(d) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&d) else {
            continue;
        };
        for e in rd.flatten() {
            let p = e.path();
            let name = e.file_name().to_string_lossy().into_owned();
            if p.is_dir() {
                if name != "include" {
                    stack.push(p);
                }
            } else if let Some(n) = name
                .strip_suffix(".map.gz")
                .or_else(|| name.strip_suffix(".map"))
            {
                found.push(n.to_owned());
            }
        }
    }
    found.sort();
    found.dedup();
    let mut out: Vec<String> = COMMON
        .iter()
        .filter(|c| found.iter().any(|f| f == *c))
        .map(|c| (*c).to_owned())
        .collect();
    out.extend(found.into_iter().filter(|f| !COMMON.contains(&f.as_str())));
    out
}

/// The keymaps containing `query` (folded), those starting with it first.
pub fn filter_keymaps(maps: &[String], query: &str) -> Vec<usize> {
    let q = fold(query.trim());
    let mut v: Vec<(bool, usize)> = maps
        .iter()
        .enumerate()
        .filter(|(_, m)| fold(m).contains(&q))
        .map(|(i, m)| (!fold(m).starts_with(&q), i))
        .collect();
    v.sort_by_key(|(later, _)| *later);
    v.into_iter().map(|(_, i)| i).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tzdata(t: &Path) {
        let w = |p: &str, s: &str| {
            let p = t.join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
            assert!(std::fs::write(p, s).is_ok());
        };
        w(
            "iso3166.tab",
            "# comment\nIR\tIran\nUS\tUnited States\nDE\tGermany\nCH\tSwitzerland\nCI\tC\u{f4}te d'Ivoire\n",
        );
        w(
            "zone1970.tab",
            "#codes\tcoordinates\tTZ\tcomments\nIR\t+3540+05126\tAsia/Tehran\nUS\t+404251-0740023\tAmerica/New_York\tEastern (most areas)\nUS\t+340308-1181434\tAmerica/Los_Angeles\tPacific\nCH,DE\t+4723+00832\tEurope/Zurich\tBüsingen\nDE\t+5230+01322\tEurope/Berlin\nCI,BF\t+0519-00402\tAfrica/Abidjan\nXX\t+0000+00000\tEurope/Nowhere\n",
        );
        for z in [
            "Asia/Tehran",
            "America/New_York",
            "America/Los_Angeles",
            "Europe/Zurich",
            "Europe/Berlin",
            "Africa/Abidjan",
            "UTC",
        ] {
            w(z, "TZif");
        }
    }

    #[test]
    fn typing_iran_finds_tehran_first_in_any_spelling() {
        let Ok(t) = tempfile::tempdir() else { return };
        tzdata(t.path());
        let z = zones(t.path());
        assert_eq!(z[0].zone, "UTC");
        for q in [
            "Iran",
            "iran",
            "IR",
            "ir",
            "persia",
            "tehran",
            "Asia/Teh",
            "\u{627}\u{6cc}\u{631}\u{627}\u{646}",
        ] {
            let f = filter(&z, q);
            assert_eq!(
                f.first().map(|i| z[*i].zone.as_str()),
                Some("Asia/Tehran"),
                "{q}"
            );
        }
        assert_eq!(
            z[filter(&z, "Iran")[0]].label(),
            "Iran \u{2014} Tehran (Asia/Tehran)"
        );
    }

    #[test]
    fn countries_with_many_zones_and_zones_with_many_countries() {
        let Ok(t) = tempfile::tempdir() else { return };
        tzdata(t.path());
        let z = zones(t.path());
        let us: Vec<&str> = filter(&z, "united states")
            .iter()
            .map(|i| z[*i].city.as_str())
            .collect();
        assert_eq!(us, ["Los Angeles", "New York"]);
        // Zurich is listed under Germany and Switzerland.
        assert_eq!(z.iter().filter(|r| r.zone == "Europe/Zurich").count(), 2);
        // Accents are not needed; a zone missing from zoneinfo is not offered.
        assert!(
            filter(&z, "cote")
                .iter()
                .any(|i| z[*i].zone == "Africa/Abidjan")
        );
        assert!(!z.iter().any(|r| r.zone == "Europe/Nowhere"));
        assert_eq!(filter(&z, "atlantis"), Vec::<usize>::new());
        assert_eq!(filter(&z, "").len(), z.len());
    }

    #[test]
    fn keymaps_common_first_and_searchable() {
        let Ok(t) = tempfile::tempdir() else { return };
        for p in [
            "i386/qwerty/us.map.gz",
            "i386/qwerty/de-latin1.map.gz",
            "i386/qwertz/de.map.gz",
            "i386/azerty/fr.map.gz",
            "i386/include/compose.map",
            "i386/qwerty/uk.map.gz",
            "sun/sunt5-us-cz.map.gz",
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, "x").is_ok());
        }
        let k = keymaps(t.path());
        assert_eq!(&k[..4], ["us", "uk", "de", "fr"]);
        assert!(!k.iter().any(|m| m == "compose"));
        let f: Vec<&str> = filter_keymaps(&k, "de")
            .iter()
            .map(|i| k[*i].as_str())
            .collect();
        assert_eq!(f, ["de", "de-latin1"]);
        assert!(
            filter_keymaps(&k, "us")
                .iter()
                .any(|i| k[*i] == "sunt5-us-cz")
        );
    }
}
