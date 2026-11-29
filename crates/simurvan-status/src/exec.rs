//! Running helper programs (`nmcli`, `brightnessctl`, …) with a deadline.
//!
//! Every external call goes through [`Runner`], so tests replace the
//! machine with a script of expected calls and canned output.

use crate::Error;
use std::io::{Read, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// Runs a program and returns its standard output.
pub trait Runner {
    /// Run `program args…`, feeding `stdin` when given. A non-zero exit is an
    /// error carrying the program's standard error.
    ///
    /// # Errors
    ///
    /// Fails when the program cannot start, exits non-zero, or outlives `timeout`.
    fn run(
        &self,
        program: &str,
        args: &[&str],
        stdin: Option<&[u8]>,
        timeout: Duration,
    ) -> Result<String, Error>;
}

/// Runs real processes.
#[derive(Debug, Default, Clone, Copy)]
pub struct System;

impl Runner for System {
    fn run(
        &self,
        program: &str,
        args: &[&str],
        stdin: Option<&[u8]>,
        timeout: Duration,
    ) -> Result<String, Error> {
        let mut child = Command::new(program)
            .args(args)
            .env("LC_ALL", "C")
            .stdin(if stdin.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;

        if let (Some(bytes), Some(mut pipe)) = (stdin, child.stdin.take()) {
            pipe.write_all(bytes).map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
            // Dropping the pipe closes it so the program sees end of input.
        }

        // Read the pipes on threads so a chatty program cannot block on a
        // full pipe while we wait for it.
        let out = child.stdout.take().map(spawn_reader);
        let err = child.stderr.take().map(spawn_reader);

        let deadline = Instant::now() + timeout;
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) if Instant::now() >= deadline => {
                    // Best effort: the process may have exited in between.
                    let _ = child.kill();
                    let _ = child.wait();
                    return Err(Error::Timeout {
                        program: program.to_owned(),
                        seconds: timeout.as_secs(),
                    });
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(20)),
                Err(source) => {
                    return Err(Error::Spawn {
                        program: program.to_owned(),
                        source,
                    });
                }
            }
        };

        let stdout = out.map(join_reader).unwrap_or_default();
        let stderr = err.map(join_reader).unwrap_or_default();
        if status.success() {
            Ok(stdout)
        } else {
            Err(Error::Failed {
                program: program.to_owned(),
                code: status.code(),
                stderr: stderr.trim().to_owned(),
            })
        }
    }
}

fn spawn_reader<R: Read + Send + 'static>(mut r: R) -> std::thread::JoinHandle<String> {
    std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = r.read_to_end(&mut buf);
        String::from_utf8_lossy(&buf).into_owned()
    })
}

fn join_reader(h: std::thread::JoinHandle<String>) -> String {
    h.join().unwrap_or_default()
}

#[cfg(test)]
pub(crate) mod fake {
    use super::Runner;
    use crate::Error;
    use std::cell::RefCell;
    use std::time::Duration;

    /// One expected call and what it returns.
    pub struct Call {
        pub cmdline: String,
        pub stdin: Option<String>,
        pub result: Result<String, String>,
    }

    /// Replays calls in order and fails the test on anything unexpected.
    #[derive(Default)]
    pub struct Script {
        pub calls: RefCell<Vec<Call>>,
        pub seen: RefCell<Vec<(String, Option<String>)>>,
    }

    impl std::fmt::Debug for Script {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("Script")
        }
    }

    impl Script {
        pub fn expect(self, cmdline: &str, out: &str) -> Self {
            self.calls.borrow_mut().push(Call {
                cmdline: cmdline.to_owned(),
                stdin: None,
                result: Ok(out.to_owned()),
            });
            self
        }

        pub fn expect_fail(self, cmdline: &str, stderr: &str) -> Self {
            self.calls.borrow_mut().push(Call {
                cmdline: cmdline.to_owned(),
                stdin: None,
                result: Err(stderr.to_owned()),
            });
            self
        }

        pub fn done(&self) -> bool {
            self.calls.borrow().is_empty()
        }
    }

    impl Runner for Script {
        fn run(
            &self,
            program: &str,
            args: &[&str],
            stdin: Option<&[u8]>,
            _timeout: Duration,
        ) -> Result<String, Error> {
            let cmdline = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            let stdin = stdin.map(|b| String::from_utf8_lossy(b).into_owned());
            self.seen
                .borrow_mut()
                .push((cmdline.clone(), stdin.clone()));
            let mut calls = self.calls.borrow_mut();
            if calls.is_empty() {
                return Err(Error::Failed {
                    program: format!("unexpected call: {cmdline}"),
                    code: None,
                    stderr: String::new(),
                });
            }
            let call = calls.remove(0);
            if call.cmdline != cmdline || call.stdin != stdin {
                return Err(Error::Failed {
                    program: format!("expected `{}`, got `{cmdline}`", call.cmdline),
                    code: None,
                    stderr: String::new(),
                });
            }
            call.result.map_err(|stderr| Error::Failed {
                program: program.to_owned(),
                code: Some(1),
                stderr,
            })
        }
    }
}
