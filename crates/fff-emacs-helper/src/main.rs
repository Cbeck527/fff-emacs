mod projects;
mod protocol;
mod server;

use anyhow::Result;
use server::Server;
use std::io::{self, BufReader};

fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "fff_emacs_helper=info".into()),
        )
        .init();

    let stdin = io::stdin();
    let stdout = io::stdout();
    let reader = BufReader::new(stdin.lock());
    let writer = stdout.lock();

    Server::new().run(reader, writer)
}
