#![forbid(unsafe_code)]

#[macro_use]
pub mod json;
pub mod crypto;
pub mod rt;
pub mod platform;
pub mod acp;
pub mod media;
pub mod text;
pub mod client;
pub mod hub;
pub mod ws;
pub mod tailscale;
pub mod server;
pub mod config;
pub mod localtime;
pub mod handoff;
pub mod team;
pub mod projects;
pub mod router;
pub mod net;
pub mod jev;
pub mod operate;
pub mod phone;
#[forbid(unsafe_code)]
pub mod workspace;
pub mod ext;
pub mod notify;
pub mod agylock;
pub mod protocol;
pub mod quota;
pub mod usage;
pub mod agents;
pub mod cli;
pub mod runtime;
#[cfg(test)]
pub mod golden;
fn main() {
    let code = cli::run(std::env::args().skip(1).collect());
    cli::hold_console_on_failure(code);
    std::process::exit(code)
}
