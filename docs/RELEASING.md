# Releasing BTK

This checklist covers pre-release verification and maintainer release
publication steps.

## 1. Pre-Release Verification

Run these checks on the release commit before tagging:

1. Confirm `VERSION_LINE` in `src/cli/args.blood` matches the intended release
   version (e.g. `btk 0.3.0\n` for tag `v0.3.0`).
2. Run build, tests, and local validation:
   - NixOS:
     ```sh
     nix-shell --run scripts/build.sh
     nix-shell --run scripts/test.sh
     nix-shell --run scripts/validate_local.sh
     ```
   - Non-NixOS Linux / Apple Silicon macOS:
     ```sh
     scripts/build.sh
     scripts/test.sh
     scripts/validate_local.sh
     ```
3. Build and smoke-test the local release archive and checksums:
   ```sh
   nix-shell --run "scripts/package_release.sh 0.3.0"
   ```
   Verify `SHA256SUMS`, inspect ELF portability (`INTERP`, `NEEDED`, `RUNPATH`,
   glibc versions), and smoke-test the extracted binary.
4. Validate GitHub Actions workflow syntax locally:
   ```sh
   actionlint .github/workflows/ci.yml .github/workflows/release.yml
   ```
   Confirm workflow permissions stay least-privilege (`contents: read` by
   default; `contents: write` only on the `release` job).
5. Confirm `README.md`, `docs/INSTALL.md`, `docs/LIMITATIONS.md`,
   `docs/BENCHMARKS.md`, and `packaging/homebrew/btk.rb.template` accurately
   reflect current CI validation, benchmark scope, and release asset names.

## 2. Release Publication Steps

> [!IMPORTANT]
> **Do not execute publication steps automatically.** Tagging, publishing a
> GitHub Release, and updating the Homebrew tap require explicit maintainer
> approval.

1. **Verify GitHub Actions and branch protection**: Confirm default branch
   protections and workflow permissions (`contents: read` default; `release.yml`
   grants `contents: write` only on its `release` job).
2. **Create and push the annotated release tag**:
   ```sh
   git checkout main
   git pull --ff-only origin main
   git tag -a v0.3.0 -m "BTK v0.3.0"
   git push origin refs/tags/v0.3.0
   ```
   Pushing `v*` triggers `.github/workflows/release.yml` to run the full test
   suite and build release tarballs across `linux-x86_64` (`ubuntu-24.04`),
   `linux-aarch64` (`ubuntu-24.04-arm`), and `darwin-arm64` (`macos-15`),
   compute and verify `SHA256SUMS`, validate the rendered Homebrew formula, and
   create a **draft** GitHub Release (`gh release create --draft --verify-tag`).
   The workflow never publishes the release automatically.
3. **Review and manually publish the draft GitHub Release**: Inspect the draft
   release in GitHub: verify the uploaded `btk-<version>-<os>-<arch>.tar.gz`
   archives (including `LICENSE`, `NOTICE`, and `licenses/BLOOD-LICENSE.txt`),
   download the assets and run `sha256sum -c SHA256SUMS`, verify the release
   notes accurately reflect platform validation and benchmark scope, and publish
   the draft release manually.
4. **Update the Homebrew tap (`CarbeDev/homebrew-tap`)**:
   - Render `Formula/btk.rb` from the release `SHA256SUMS`:
     ```sh
     scripts/render_homebrew_formula.sh --from-sha256sums 0.3.0 SHA256SUMS -o Formula/btk.rb
     ```
   - Verify with `ruby -c Formula/btk.rb` and (where Homebrew is installed)
     `brew audit --strict Formula/btk.rb` and `brew install carbedev/tap/btk` /
     `brew test btk`.
   - Commit and push `Formula/btk.rb` to `CarbeDev/homebrew-tap`.
