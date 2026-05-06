use crate::projects::{ProjectError, ProjectRegistry};
use crate::protocol::{Command, HealthResult, Request, SimpleResult, failure, success};
use anyhow::{Context, Result};
use std::io::{BufRead, Write};

pub struct Server {
    projects: ProjectRegistry,
    shutdown: bool,
}

impl Server {
    pub fn new() -> Self {
        Self {
            projects: ProjectRegistry::new(),
            shutdown: false,
        }
    }

    pub fn run<R: BufRead, W: Write>(&mut self, reader: R, mut writer: W) -> Result<()> {
        for line in reader.lines() {
            let line = line.context("failed to read request line")?;
            if line.trim().is_empty() {
                continue;
            }

            let response = self.handle_line(&line)?;
            writeln!(writer, "{response}").context("failed to write response line")?;
            writer.flush().context("failed to flush response line")?;

            if self.shutdown {
                break;
            }
        }

        Ok(())
    }

    fn handle_line(&mut self, line: &str) -> Result<String> {
        let request = match serde_json::from_str::<Request>(line) {
            Ok(request) => request,
            Err(error) => {
                let response =
                    failure(request_id_from_line(line), "bad_request", error.to_string());
                return serde_json::to_string(&response).context("failed to serialize error");
            }
        };

        let id = request.id;
        match self.handle(request) {
            Ok(response) => Ok(response),
            Err(error) => {
                let code = if error
                    .downcast_ref::<ProjectError>()
                    .is_some_and(|error| matches!(error, ProjectError::PathOutsideRoot { .. }))
                {
                    "path_outside_root"
                } else {
                    "request_failed"
                };
                let response = failure(id, code, error.to_string());
                serde_json::to_string(&response).context("failed to serialize request error")
            }
        }
    }

    fn handle(&mut self, request: Request) -> Result<String> {
        match request.command {
            Command::Health => {
                let response = success(
                    request.id,
                    HealthResult {
                        version: env!("CARGO_PKG_VERSION"),
                    },
                );
                serde_json::to_string(&response).context("failed to serialize health response")
            }
            Command::Shutdown => {
                self.shutdown = true;
                let response = success(
                    request.id,
                    SimpleResult {
                        message: "shutdown".to_string(),
                    },
                );
                serde_json::to_string(&response).context("failed to serialize shutdown response")
            }
            Command::Refresh(params) => {
                self.projects.refresh(&params.root)?;
                let response = success(
                    request.id,
                    SimpleResult {
                        message: "refreshed".to_string(),
                    },
                );
                serde_json::to_string(&response).context("failed to serialize refresh response")
            }
            Command::DropProject(params) => {
                let dropped = self.projects.drop_project(&params.root)?;
                let message = if dropped {
                    "dropped"
                } else {
                    "project was not loaded"
                };
                let response = success(
                    request.id,
                    SimpleResult {
                        message: message.to_string(),
                    },
                );
                serde_json::to_string(&response)
                    .context("failed to serialize drop-project response")
            }
            Command::SearchFiles(params) => {
                let project = self.projects.ensure_project(&params.root)?;
                let result = project.search_files(&params)?;
                let response = success(request.id, result);
                serde_json::to_string(&response)
                    .context("failed to serialize search-files response")
            }
            Command::Grep(params) => {
                let project = self.projects.ensure_project(&params.root)?;
                let result = project.grep(&params)?;
                let response = success(request.id, result);
                serde_json::to_string(&response).context("failed to serialize grep response")
            }
            Command::TrackSelection(params) => {
                let project = self.projects.ensure_project(&params.root)?;
                project.track_selection(&params)?;
                let response = success(
                    request.id,
                    SimpleResult {
                        message: "tracked".to_string(),
                    },
                );
                serde_json::to_string(&response)
                    .context("failed to serialize track-selection response")
            }
        }
    }
}

fn request_id_from_line(line: &str) -> u64 {
    serde_json::from_str::<serde_json::Value>(line)
        .ok()
        .and_then(|value| value.get("id").and_then(serde_json::Value::as_u64))
        .unwrap_or(0)
}
