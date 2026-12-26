# 项目规则 (AGENTS.md)

本文件为 `agy-statusline` 仓库的持久化项目规则，涉及构建、CI 与发版时必须遵循。

## 构建与 CI 规则

- **macOS 侧检查与构建统一在本地执行**：不要将 `macos-latest` 重新加回 `.github/workflows/ci.yml` 或 `.github/workflows/release.yml`（避免 GitHub 托管 macOS runner 排队超时）。
- **云端 CI**：`.github/workflows/ci.yml` 仅在 `ubuntu-latest` 与 `windows-latest` 上运行格式、语法、Clippy 与单元测试。
- **提交前本地校验**：在 macOS 本地修改代码后，推送前运行：
  ```bash
  cargo fmt --check
  for f in web/*.js; do node --check "$f"; done
  for f in plugin.json hooks.json sidecars/*/sidecar.json data/*.json; do python3 -m json.tool "$f" > /dev/null; done
  bash -n install.sh && bash -n scripts/release-macos.sh
  cargo clippy --locked --all-targets -- -D warnings
  cargo test --locked
  ```

## 发版规则（Windows 云端 + macOS 本地）

后续发版严格按以下流程执行：

1. **同步版本号与变更日志**：
   - 更新 `CHANGELOG.md`（新增 `## [vX.Y.Z] - YYYY-MM-DD` 章节并更新底部对比链接）。
   - 同步升级 `Cargo.toml`、`Cargo.lock`、`plugin.json` 与 `data/meta.json` 中的版本号。
2. **提交并推送主干与标签**：
   - 跑通本地校验后提交到 `main`，打标签 `vX.Y.Z` 并推送 `origin main` 与 `origin vX.Y.Z`。
3. **Windows 侧（GitHub Actions）**：
   - 推送 `vX.Y.Z` 标签自动触发 `.github/workflows/release.yml`，校验版本号与 `CHANGELOG.md`，在 `windows-latest` 构建 `agy-statusline-vX.Y.Z-windows-x64.zip`，生成初始 `SHA256SUMS` 并创建 **Draft** 状态的 GitHub Release。
4. **macOS 侧本地打包与最终发布**：
   - 推送标签后，直接在本机 macOS 运行：
     ```bash
     ./scripts/release-macos.sh vX.Y.Z
     ```
   - 脚本会在本地编译 macOS 二进制并打包 `agy-statusline-vX.Y.Z-macos-universal.tar.gz`（使用 `COPYFILE_DISABLE=1` 避免产生 `._*` 元数据文件；若本机同时安装了 `aarch64-apple-darwin` 与 `x86_64-apple-darwin` 目标则自动 `lipo` 合并为 Universal，否则回退打包当前架构并给出提示）。
   - 脚本自动等待云端 `Release` 工作流产出 Draft Release 与 Windows 产物，合并生成同时包含 macOS 与 Windows 条目的 `SHA256SUMS`，上传 macOS 安装包和合并后的 `SHA256SUMS`，最后将 Release 取消草稿（`--draft=false`）正式发布。
   - **禁止**在未上传 macOS 安装包及合并 `SHA256SUMS` 前手动公开仅含 Windows 产物的 Draft Release，防止 macOS 用户更新检查或安装脚本失败。
