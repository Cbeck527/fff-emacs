use anyhow::{Context, Result, anyhow};
use fff_search::{
    FFFMode, FilePicker, FilePickerOptions, FrecencyTracker, FuzzySearchOptions, GrepConfig,
    GrepSearchOptions, Location, PaginationArgs, QueryParser, QueryTracker, SharedFilePicker,
    SharedFrecency, SharedQueryTracker,
};
use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::protocol::{
    FileCandidate, GrepCandidate, GrepMode, GrepParams, GrepResult, MatchRange, SearchFilesParams,
    SearchFilesResult, TrackSelectionParams,
};

#[derive(Debug, thiserror::Error)]
pub enum ProjectError {
    #[error("selected path is outside project root: {path}")]
    PathOutsideRoot { path: PathBuf },
}

pub struct ProjectRegistry {
    indexes: HashMap<PathBuf, ProjectIndex>,
}

pub struct ProjectIndex {
    pub root: PathBuf,
    pub picker: SharedFilePicker,
    pub frecency: SharedFrecency,
    pub query_tracker: SharedQueryTracker,
}

impl ProjectRegistry {
    pub fn new() -> Self {
        Self {
            indexes: HashMap::new(),
        }
    }

    pub fn ensure_project(&mut self, root: &Path) -> Result<&ProjectIndex> {
        let canonical_root = fs::canonicalize(root)
            .with_context(|| format!("project root does not exist: {}", root.display()))?;

        if !self.indexes.contains_key(&canonical_root) {
            let index = ProjectIndex::new(canonical_root.clone())?;
            self.indexes.insert(canonical_root.clone(), index);
        }

        self.indexes
            .get(&canonical_root)
            .ok_or_else(|| anyhow!("project index disappeared: {}", canonical_root.display()))
    }

    pub fn drop_project(&mut self, root: &Path) -> Result<bool> {
        let canonical_root = fs::canonicalize(root)
            .with_context(|| format!("project root does not exist: {}", root.display()))?;

        Ok(self.indexes.remove(&canonical_root).is_some())
    }

    pub fn refresh(&mut self, root: &Path) -> Result<()> {
        let project = self.ensure_project(root)?;
        project
            .picker
            .trigger_full_rescan_async(&project.frecency)
            .context("failed to trigger project rescan")?;
        project
            .picker
            .refresh_git_status(&project.frecency)
            .context("failed to refresh git status")?;
        Ok(())
    }
}

impl ProjectIndex {
    fn new(root: PathBuf) -> Result<Self> {
        let picker = SharedFilePicker::default();
        let frecency = SharedFrecency::default();
        let query_tracker = SharedQueryTracker::default();
        let data_paths = ProjectDataPaths::new(&root)?;

        fs::create_dir_all(&data_paths.project_dir).with_context(|| {
            format!(
                "failed to create project cache directory: {}",
                data_paths.project_dir.display()
            )
        })?;

        frecency
            .init(FrecencyTracker::open(&data_paths.frecency)?)
            .context("failed to initialize frecency tracker")?;
        query_tracker
            .init(QueryTracker::open(&data_paths.queries)?)
            .context("failed to initialize query tracker")?;

        FilePicker::new_with_shared_state(
            picker.clone(),
            frecency.clone(),
            FilePickerOptions {
                base_path: root.to_string_lossy().into_owned(),
                mode: FFFMode::Ai,
                enable_mmap_cache: false,
                enable_content_indexing: false,
                watch: true,
                cache_budget: None,
            },
        )
        .context("failed to initialize file picker")?;

        Ok(Self {
            root,
            picker,
            frecency,
            query_tracker,
        })
    }

    pub fn search_files(&self, params: &SearchFilesParams) -> Result<SearchFilesResult> {
        if !self.picker.wait_for_scan(Duration::from_secs(10)) {
            return Err(anyhow!("timed out waiting for project scan"));
        }

        let picker_guard = self.picker.read().context("failed to read file picker")?;
        let picker = picker_guard
            .as_ref()
            .ok_or_else(|| anyhow!("file picker is not initialized"))?;
        let query_tracker_guard = self
            .query_tracker
            .read()
            .context("failed to read query tracker")?;

        let parser = QueryParser::default();
        let query = parser.parse(&params.query);
        let result = picker.fuzzy_search(
            &query,
            query_tracker_guard.as_ref(),
            FuzzySearchOptions {
                max_threads: 0,
                current_file: params.current_file.as_deref(),
                project_path: Some(&self.root),
                combo_boost_score_multiplier: 100,
                min_combo_count: 3,
                pagination: PaginationArgs {
                    offset: 0,
                    limit: params.limit,
                },
            },
        );

        let (line, column) = location_to_line_column(result.location);
        let items = result
            .items
            .iter()
            .zip(result.scores.iter())
            .map(|(item, score)| {
                let relative_path = item.relative_path(picker);
                FileCandidate {
                    path: self.root.join(&relative_path),
                    file_name: item.file_name(picker),
                    relative_path,
                    git_status: item.git_status.map(|status| format!("{status:?}")),
                    score: score.total,
                    line,
                    column,
                }
            })
            .collect();

        Ok(SearchFilesResult {
            items,
            total_matched: result.total_matched,
            total_files: result.total_files,
        })
    }

    pub fn grep(&self, params: &GrepParams) -> Result<GrepResult> {
        if !self.picker.wait_for_scan(Duration::from_secs(10)) {
            return Err(anyhow!("timed out waiting for project scan"));
        }

        let picker_guard = self.picker.read().context("failed to read file picker")?;
        let picker = picker_guard
            .as_ref()
            .ok_or_else(|| anyhow!("file picker is not initialized"))?;

        let parser = QueryParser::new(GrepConfig);
        let query = parser.parse(&params.query);
        let result = picker.grep(
            &query,
            &GrepSearchOptions {
                smart_case: params.smart_case,
                page_limit: params.limit,
                mode: to_fff_grep_mode(&params.mode),
                time_budget_ms: 100,
                before_context: 0,
                after_context: 0,
                classify_definitions: false,
                trim_whitespace: false,
                ..Default::default()
            },
        );

        let items = result
            .matches
            .iter()
            .map(|match_item| {
                let file = result.files[match_item.file_index];
                let relative_path = file.relative_path(picker);
                GrepCandidate {
                    path: self.root.join(&relative_path),
                    file_name: file.file_name(picker),
                    relative_path,
                    git_status: file.git_status.map(|status| format!("{status:?}")),
                    line: match_item.line_number,
                    column: match_item.col,
                    byte_offset: match_item.byte_offset,
                    content: match_item.line_content.clone(),
                    ranges: match_item
                        .match_byte_offsets
                        .iter()
                        .map(|(start, end)| MatchRange {
                            start: *start,
                            end: *end,
                        })
                        .collect(),
                }
            })
            .collect();

        Ok(GrepResult {
            items,
            total_matched: result.matches.len(),
            total_files: result.total_files,
            next_file_offset: result.next_file_offset,
        })
    }

    pub fn track_selection(&self, params: &TrackSelectionParams) -> Result<()> {
        let path = fs::canonicalize(&params.path)
            .with_context(|| format!("selected path does not exist: {}", params.path.display()))?;

        if !path.starts_with(&self.root) {
            return Err(ProjectError::PathOutsideRoot { path }.into());
        }

        let mut tracker_guard = self
            .query_tracker
            .write()
            .context("failed to write query tracker")?;
        let tracker = tracker_guard
            .as_mut()
            .ok_or_else(|| anyhow!("query tracker is not initialized"))?;

        tracker
            .track_query_completion(&params.query, &self.root, &path)
            .context("failed to track query completion")?;

        Ok(())
    }
}

fn to_fff_grep_mode(mode: &GrepMode) -> fff_search::GrepMode {
    match mode {
        GrepMode::PlainText => fff_search::GrepMode::PlainText,
        GrepMode::Regex => fff_search::GrepMode::Regex,
        GrepMode::Fuzzy => fff_search::GrepMode::Fuzzy,
    }
}

fn location_to_line_column(location: Option<Location>) -> (Option<u32>, Option<u32>) {
    match location {
        Some(Location::Line(line)) => (positive_u32(line), None),
        Some(Location::Position { line, col }) => (positive_u32(line), positive_u32(col)),
        Some(Location::Range { start, .. }) => (positive_u32(start.0), positive_u32(start.1)),
        None => (None, None),
    }
}

fn positive_u32(value: i32) -> Option<u32> {
    u32::try_from(value).ok().filter(|value| *value > 0)
}

struct ProjectDataPaths {
    project_dir: PathBuf,
    frecency: PathBuf,
    queries: PathBuf,
}

impl ProjectDataPaths {
    fn new(root: &Path) -> Result<Self> {
        let root_hash = blake3::hash(root.to_string_lossy().as_bytes()).to_hex();
        let project_dir = cache_home()?.join("fff-emacs").join(root_hash.as_str());

        Ok(Self {
            frecency: project_dir.join("frecency"),
            queries: project_dir.join("queries"),
            project_dir,
        })
    }
}

fn cache_home() -> Result<PathBuf> {
    if let Some(cache_home) = env::var_os("XDG_CACHE_HOME") {
        return Ok(PathBuf::from(cache_home));
    }

    let home = env::var_os("HOME").ok_or_else(|| anyhow!("HOME is not set"))?;
    Ok(PathBuf::from(home).join(".cache"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[test]
    fn creates_project_index_for_temp_root() {
        let temp = tempfile::tempdir().unwrap();
        let src = temp.path().join("src");
        fs::create_dir_all(&src).unwrap();
        fs::write(src.join("main.rs"), "fn main() {}\n").unwrap();
        fs::write(temp.path().join("README.md"), "# Demo\n").unwrap();

        let mut registry = ProjectRegistry::new();
        let project = registry.ensure_project(temp.path()).unwrap();

        assert!(project.picker.wait_for_scan(Duration::from_secs(5)));
        assert_eq!(project.root, temp.path().canonicalize().unwrap());
    }
}
