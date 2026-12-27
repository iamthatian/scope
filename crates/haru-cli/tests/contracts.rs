#[test]
fn all_local_operations_over_cli_and_mcp() {
    let status = std::process::Command::new("python3")
        .arg(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../tests/automation/contracts.py"
        ))
        .arg(env!("CARGO_BIN_EXE_haru"))
        .status()
        .expect("run the stdio contract suite");
    assert!(status.success());
}
