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
}
