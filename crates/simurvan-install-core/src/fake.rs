//! A scripted [`Exec`] for tests: expected calls in order, by prefix.

use simurvan_system::{Error, Exec};
use std::cell::RefCell;

#[derive(Default, Debug)]
pub struct Script {
    pub calls: RefCell<Vec<(String, Result<String, String>)>>,
    pub seen: RefCell<Vec<String>>,
    /// Accept any call not scripted, answering empty output (for long
    /// sequences where only some calls matter).
    pub lenient: bool,
}

impl Script {
    pub fn ok(self, prefix: &str, out: &str) -> Self {
        self.calls
            .borrow_mut()
            .push((prefix.to_owned(), Ok(out.to_owned())));
        self
    }
    pub fn fail(self, prefix: &str, err: &str) -> Self {
        self.calls
            .borrow_mut()
            .push((prefix.to_owned(), Err(err.to_owned())));
        self
    }
    pub fn lenient(mut self) -> Self {
        self.lenient = true;
        self
    }
    pub fn seen(&self) -> Vec<String> {
        self.seen.borrow().clone()
    }
    fn next(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        let cmd = std::iter::once(program)
            .chain(args.iter().copied())
            .collect::<Vec<_>>()
            .join(" ");
        self.seen.borrow_mut().push(cmd.clone());
        let mut calls = self.calls.borrow_mut();
        let pos = if self.lenient {
            calls.iter().position(|(p, _)| cmd.starts_with(p.as_str()))
        } else {
            (!calls.is_empty()).then_some(0)
        };
        let Some(i) = pos else {
            return if self.lenient {
                Ok(String::new())
            } else {
                Err(Error::Invalid(format!("unexpected call: {cmd}")))
            };
        };
        let (want, reply) = calls.remove(i);
        if !cmd.starts_with(want.as_str()) {
            return Err(Error::Invalid(format!("expected `{want}…`, got `{cmd}`")));
        }
        reply.map_err(|stderr| Error::Failed {
            program: program.to_owned(),
            code: Some(1),
            stderr,
        })
    }
}

impl Exec for Script {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        self.next(program, args)
    }
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        Ok(i32::from(self.next(program, args).is_err()))
    }
}
