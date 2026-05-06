use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Debug, Deserialize)]
pub struct Request {
    pub id: u64,
    #[serde(flatten)]
    pub command: Command,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "method", content = "params", rename_all = "snake_case")]
pub enum Command {
    Health,
    SearchFiles(SearchFilesParams),
    Grep(GrepParams),
    TrackSelection(TrackSelectionParams),
    Refresh(ProjectParams),
    DropProject(ProjectParams),
    Shutdown,
}

#[derive(Debug, Deserialize)]
pub struct ProjectParams {
    pub root: PathBuf,
}

#[derive(Debug, Deserialize)]
pub struct SearchFilesParams {
    pub root: PathBuf,
    pub query: String,
    #[serde(default = "default_limit")]
    pub limit: usize,
    #[serde(default)]
    pub current_file: Option<String>,
}

#[derive(Debug, Deserialize)]
pub struct GrepParams {
    pub root: PathBuf,
    pub query: String,
    #[serde(default = "default_limit")]
    pub limit: usize,
    #[serde(default = "default_grep_mode")]
    pub mode: GrepMode,
    #[serde(default = "default_true")]
    pub smart_case: bool,
    #[allow(dead_code)]
    #[serde(default)]
    pub current_file: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GrepMode {
    PlainText,
    Regex,
    Fuzzy,
}

#[derive(Debug, Deserialize)]
pub struct TrackSelectionParams {
    pub root: PathBuf,
    pub query: String,
    pub path: PathBuf,
}

#[derive(Debug, Serialize)]
pub struct Response<T: Serialize> {
    pub id: u64,
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<ErrorBody>,
}

#[derive(Debug, Serialize)]
pub struct ErrorBody {
    pub code: String,
    pub message: String,
}

#[derive(Debug, Serialize)]
pub struct HealthResult {
    pub version: &'static str,
}

#[derive(Debug, Serialize)]
pub struct SearchFilesResult {
    pub items: Vec<FileCandidate>,
    pub total_matched: usize,
    pub total_files: usize,
}

#[derive(Debug, Serialize)]
pub struct FileCandidate {
    pub path: PathBuf,
    pub relative_path: String,
    pub file_name: String,
    pub git_status: Option<String>,
    pub score: i32,
    pub line: Option<u32>,
    pub column: Option<u32>,
}

#[derive(Debug, Serialize)]
pub struct GrepResult {
    pub items: Vec<GrepCandidate>,
    pub total_matched: usize,
    pub total_files: usize,
    pub next_file_offset: usize,
}

#[derive(Debug, Serialize)]
pub struct GrepCandidate {
    pub path: PathBuf,
    pub relative_path: String,
    pub file_name: String,
    pub git_status: Option<String>,
    pub line: u64,
    pub column: usize,
    pub byte_offset: u64,
    pub content: String,
    pub ranges: Vec<MatchRange>,
}

#[derive(Debug, Serialize)]
pub struct MatchRange {
    pub start: u32,
    pub end: u32,
}

#[derive(Debug, Serialize)]
pub struct SimpleResult {
    pub message: String,
}

pub fn success<T: Serialize>(id: u64, result: T) -> Response<T> {
    Response {
        id,
        ok: true,
        result: Some(result),
        error: None,
    }
}

pub fn failure(
    id: u64,
    code: impl Into<String>,
    message: impl Into<String>,
) -> Response<SimpleResult> {
    Response {
        id,
        ok: false,
        result: None,
        error: Some(ErrorBody {
            code: code.into(),
            message: message.into(),
        }),
    }
}

fn default_limit() -> usize {
    50
}

fn default_grep_mode() -> GrepMode {
    GrepMode::PlainText
}

fn default_true() -> bool {
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_search_files_request() {
        let input =
            r#"{"id":7,"method":"search_files","params":{"root":"/tmp/demo","query":"main"}}"#;
        let request: Request = serde_json::from_str(input).unwrap();
        assert_eq!(request.id, 7);
        match request.command {
            Command::SearchFiles(params) => {
                assert_eq!(params.root, PathBuf::from("/tmp/demo"));
                assert_eq!(params.query, "main");
                assert_eq!(params.limit, 50);
                assert!(params.current_file.is_none());
            }
            other => panic!("expected search_files, got {other:?}"),
        }
    }

    #[test]
    fn serializes_success_response() {
        let response = success(2, HealthResult { version: "0.1.0" });
        let json = serde_json::to_string(&response).unwrap();
        assert_eq!(json, r#"{"id":2,"ok":true,"result":{"version":"0.1.0"}}"#);
    }

    #[test]
    fn serializes_error_response() {
        let response = failure(9, "bad_request", "broken input");
        let json = serde_json::to_string(&response).unwrap();
        assert_eq!(
            json,
            r#"{"id":9,"ok":false,"error":{"code":"bad_request","message":"broken input"}}"#
        );
    }

    #[test]
    fn rejects_unknown_method() {
        let input = r#"{"id":1,"method":"missing","params":{}}"#;
        assert!(serde_json::from_str::<Request>(input).is_err());
    }
}
