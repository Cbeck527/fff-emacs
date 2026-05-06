use serde_json::Value;
use std::fs;
use std::io::Write;
use std::process::{Command, Stdio};

#[test]
fn health_and_shutdown_work_over_jsonl() {
    let helper = env!("CARGO_BIN_EXE_fff-emacs-helper");
    let mut child = Command::new(helper)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();

    {
        let stdin = child.stdin.as_mut().unwrap();
        writeln!(stdin, r#"{{"id":1,"method":"health"}}"#).unwrap();
        writeln!(stdin, r#"{{"id":2,"method":"shutdown"}}"#).unwrap();
    }

    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());

    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(lines.len(), 2);

    let health: Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(health["id"], 1);
    assert_eq!(health["ok"], true);

    let shutdown: Value = serde_json::from_str(lines[1]).unwrap();
    assert_eq!(shutdown["id"], 2);
    assert_eq!(shutdown["ok"], true);
}

#[test]
fn bad_request_preserves_id_when_envelope_has_id() {
    let helper = env!("CARGO_BIN_EXE_fff-emacs-helper");
    let mut child = Command::new(helper)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();

    {
        let stdin = child.stdin.as_mut().unwrap();
        writeln!(
            stdin,
            r#"{{"id":12,"method":"search_files","params":{{"root":"/tmp","query":"main","current_file":{{}}}}}}"#
        )
        .unwrap();
        writeln!(stdin, r#"{{"id":13,"method":"shutdown"}}"#).unwrap();
    }

    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());

    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(lines.len(), 2);

    let response: Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(response["id"], 12);
    assert_eq!(response["ok"], false);
    assert_eq!(response["error"]["code"], "bad_request");
}

#[test]
fn search_files_returns_temp_project_file() {
    let temp = tempfile::tempdir().unwrap();
    let src = temp.path().join("src");
    fs::create_dir_all(&src).unwrap();
    fs::write(src.join("main.rs"), "fn main() {}\n").unwrap();
    fs::write(src.join("lib.rs"), "pub fn lib() {}\n").unwrap();
    fs::write(temp.path().join("README.md"), "# Demo\n").unwrap();

    let helper = env!("CARGO_BIN_EXE_fff-emacs-helper");
    let mut child = Command::new(helper)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();

    {
        let stdin = child.stdin.as_mut().unwrap();
        writeln!(
            stdin,
            r#"{{"id":1,"method":"search_files","params":{{"root":"{}","query":"main","limit":10}}}}"#,
            temp.path().display()
        )
        .unwrap();
        writeln!(stdin, r#"{{"id":2,"method":"shutdown"}}"#).unwrap();
    }

    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());

    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(lines.len(), 2);

    let response: Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(response["id"], 1);
    assert_eq!(response["ok"], true);

    let items = response["result"]["items"].as_array().unwrap();
    assert!(
        items
            .iter()
            .any(|item| item["relative_path"] == "src/main.rs")
    );
}

#[test]
fn grep_returns_temp_project_match() {
    let temp = tempfile::tempdir().unwrap();
    let src = temp.path().join("src");
    fs::create_dir_all(&src).unwrap();
    fs::write(
        src.join("main.rs"),
        "fn main() {\n    println!(\"needle\");\n}\n",
    )
    .unwrap();

    let helper = env!("CARGO_BIN_EXE_fff-emacs-helper");
    let mut child = Command::new(helper)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();

    {
        let stdin = child.stdin.as_mut().unwrap();
        writeln!(
            stdin,
            r#"{{"id":1,"method":"grep","params":{{"root":"{}","query":"needle","limit":10,"mode":"plain_text","smart_case":true}}}}"#,
            temp.path().display()
        )
        .unwrap();
        writeln!(stdin, r#"{{"id":2,"method":"shutdown"}}"#).unwrap();
    }

    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());

    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(lines.len(), 2);

    let response: Value = serde_json::from_str(lines[0]).unwrap();
    assert_eq!(response["id"], 1);
    assert_eq!(response["ok"], true);

    let items = response["result"]["items"].as_array().unwrap();
    let item = items
        .iter()
        .find(|item| item["relative_path"] == "src/main.rs")
        .unwrap();
    assert_eq!(item["line"], 2);
    assert!(item["content"].as_str().unwrap().contains("needle"));
}

#[test]
fn track_selection_records_choice() {
    let temp = tempfile::tempdir().unwrap();
    let src = temp.path().join("src");
    fs::create_dir_all(&src).unwrap();
    let main_rs = src.join("main.rs");
    fs::write(&main_rs, "fn main() {}\n").unwrap();

    let helper = env!("CARGO_BIN_EXE_fff-emacs-helper");
    let mut child = Command::new(helper)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();

    {
        let stdin = child.stdin.as_mut().unwrap();
        writeln!(
            stdin,
            r#"{{"id":1,"method":"search_files","params":{{"root":"{}","query":"main","limit":10}}}}"#,
            temp.path().display()
        )
        .unwrap();
        writeln!(
            stdin,
            r#"{{"id":2,"method":"track_selection","params":{{"root":"{}","query":"main","path":"{}"}}}}"#,
            temp.path().display(),
            main_rs.display()
        )
        .unwrap();
        writeln!(stdin, r#"{{"id":3,"method":"shutdown"}}"#).unwrap();
    }

    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());

    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<&str> = stdout.lines().collect();
    assert_eq!(lines.len(), 3);

    let response: Value = serde_json::from_str(lines[1]).unwrap();
    assert_eq!(response["id"], 2);
    assert_eq!(response["ok"], true);
    assert_eq!(response["result"]["message"], "tracked");
}
