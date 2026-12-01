//! Running programs.

use crate::Error;
use std::process::{Command, Stdio};

/// Runs programs. Tests replace it with a script of expected calls.
pub trait Exec {
    /// Run and capture standard output. A non-zero exit is an error carrying
    /// standard error.
    ///
    /// # Errors
    ///
    /// Fails when the program cannot start or exits non-zero.
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error>;

    /// Run attached to this terminal (pacman's progress and questions go
    /// straight to the user) and return the exit code; a program killed by
    /// a signal reports `-1`.
    ///
    /// # Errors
    ///
    /// Fails only when the program cannot start.
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error>;

    /// Like [`Exec::output`], and each line of standard output also goes to
    /// `line` as it is written (the installer's details view). The default
    /// hands the lines over once the program has ended, which is what a
    /// script in a test gives anyway.
    ///
    /// # Errors
    ///
    /// As [`Exec::output`].
    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, Error> {
        let out = self.output(program, args)?;
        for l in out.lines() {
            line(l);
        }
        Ok(out)
    }
}

/// Runs real processes, with `LC_ALL=C` for captured output so parsing does
/// not depend on the user's language.
#[derive(Debug, Default, Clone, Copy)]
pub struct System;

impl Exec for System {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        let out = Command::new(program)
            .args(args)
            .env("LC_ALL", "C")
            .stdin(Stdio::null())
            .output()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
        if out.status.success() {
            Ok(String::from_utf8_lossy(&out.stdout).into_owned())
        } else {
            Err(Error::Failed {
                program: program.to_owned(),
                code: out.status.code(),
                stderr: String::from_utf8_lossy(&out.stderr).trim().to_owned(),
            })
        }
    }

    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        let status = Command::new(program)
            .args(args)
            .status()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
        Ok(status.code().unwrap_or(-1))
    }

    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, Error> {
        use std::io::{BufRead as _, Read as _};
        let mut child = Command::new(program)
            .args(args)
            .env("LC_ALL", "C")
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
        // Standard error is read on its own thread, so a program that fills
        // that pipe never stalls the one read here.
        let err = child.stderr.take().map(|mut e| {
            std::thread::spawn(move || {
                let mut b = Vec::new();
                let _ = e.read_to_end(&mut b);
                b
            })
        });
        let mut all = String::new();
        if let Some(o) = child.stdout.take() {
            let mut r = std::io::BufReader::new(o);
            let mut b = Vec::new();
            loop {
                b.clear();
                match r.read_until(b'\n', &mut b) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {
                        let l = String::from_utf8_lossy(&b);
                        all.push_str(&l);
                        // A progress bar redraws with \r: its last state counts.
                        let shown = l.trim_end_matches(['\n', '\r']);
                        let shown = shown.rsplit('\r').next().unwrap_or(shown);
                        line(shown);
                    }
                }
            }
        }
        let status = child.wait().map_err(|source| Error::Spawn {
            program: program.to_owned(),
            source,
        })?;
        let stderr = err.and_then(|t| t.join().ok()).unwrap_or_default();
        if status.success() {
            Ok(all)
        } else {
            Err(Error::Failed {
                program: program.to_owned(),
                code: status.code(),
                stderr: String::from_utf8_lossy(&stderr).trim().to_owned(),
            })
        }
    }
}

/// A borrowed runner runs the same programs (a [`crate::Machine`] for a
/// mounted new system shares the installer's runner).
impl<T: Exec + ?Sized> Exec for &T {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        (**self).output(program, args)
    }
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        (**self).live(program, args)
    }
    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, Error> {
        (**self).stream(program, args, line)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stream_hands_over_each_line_and_returns_the_whole_output() {
        let mut got = Vec::new();
        let out = System.stream(
            "sh",
            &[
                "-c",
                "printf 'one\\ntwo\\n'; printf '10%%\\r50%%\\r100%%\\n'; printf last",
            ],
            &mut |l| got.push(l.to_owned()),
        );
        assert_eq!(out.ok().as_deref(), Some("one\ntwo\n10%\r50%\r100%\nlast"));
        assert_eq!(got, ["one", "two", "100%", "last"]);
    }

    #[test]
    fn stream_fails_like_output_with_standard_error() {
        let r = System.stream("sh", &["-c", "echo out; echo why >&2; exit 3"], &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Failed { code: Some(3), stderr, .. }) if stderr == "why"),
            "{r:?}"
        );
        assert!(matches!(
            System.stream("/nonexistent/program", &[], &mut |_| {}),
            Err(Error::Spawn { .. })
        ));
    }
}
