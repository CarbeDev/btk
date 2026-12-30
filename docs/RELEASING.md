# Releasing BTK

This checklist separates automated/local pre-release checks from the
publication actions that require explicit approval from Kevin Carbeti.

## 1. Pre-Release Verification (Safe While Repository Is Private)

Run these checks on the release commit before requesting publication:

1. Confirm `VERSION_LINE` in `src/cli/args.blood` matches the intended release
   version (e.g. `btk 0.1.0\n` for tag `v0.1.0`).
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
   nix-shell --run "scripts/package_release.sh 0.1.0"
   ```
   Verify `SHA256SUMS`, inspect ELF portability (`INTERP`, `NEEDED`, `RUNPATH`,
   glibc versions), and smoke-test the extracted binary.
4. Validate GitHub Actions workflow syntax locally:
   ```sh
   actionlint .github/workflows/ci.yml .github/workflows/release.yml
   ```
   Confirm every job still contains `if: ${{ !github.event.repository.private }}`
   so private-repo Actions minutes are never consumed accidentally.
5. (Optional, when hardware is available) Run `scripts/validate_local.sh` on
   Apple Silicon macOS (`darwin-arm64`) and/or Linux `aarch64`, and update
   platform validation claims in `README.md`, `docs/INSTALL.md`,
   `docs/LIMITATIONS.md`, and `packaging/homebrew/btk.rb.template` only after
   those runs succeed.

## 2. Publication Steps Requiring Kevin's Explicit Approval

> [!IMPORTANT]
> **Do not execute any step in this section automatically.** Each action below
> requires Kevin's explicit approval.

1. **Make the repository public**: Change `CarbeDev/btk` visibility from
   private to public in GitHub repository settings (this also enables the
   job-gated CI and release workflows).
2. **Verify GitHub Actions and branch protection**: Confirm default branch
   protections and workflow permissions (`contents: read` default; `release.yml`
   grants `contents: write` only on its `release` job).
3. **Create and push the release tag**:
   ```sh
   git checkout main
   git pull --ff-only origin main
   git tag -a v0.1.0 -m "Release v0.1.0"
   git push origin v0.1.0
   ```
   On a public repository, pushing `v*` triggers `.github/workflows/release.yml`
   to build release tarballs, compute and verify `SHA256SUMS`, and create a
   **draft** GitHub Release (`gh release create --draft --verify-tag`). The
   workflow never publishes the release automatically.
4. **Review and manually publish the draft GitHub Release**: Inspect the draft
   release in GitHub: verify the uploaded `btk-<version>-<os>-<arch>.tar.gz`
   archives (including `LICENSE`, `NOTICE`, and `licenses/BLOOD-LICENSE.txt`),
   verify `SHA256SUMS` against downloaded assets, verify the release notes
   accurately state which platforms were validated vs. unvalidated, and publish
   the draft release manually only after Kevin's explicit approval.
5. **Create and populate the Homebrew tap repository**:
   - Create `CarbeDev/homebrew-tap` (public, Apache-2.0 or standard tap
     layout).
   - Render `Formula/btk.rb` from the published `SHA256SUMS`:
     ```sh
     scripts/render_homebrew_formula.sh --from-sha256sums 0.1.0 SHA256SUMS -o Formula/btk.rb
     ```
   - Verify with `ruby -c Formula/btk.rb` and (where Homebrew is installed)
     `brew audit --strict Formula/btk.rb` and `brew install --build-from-source` /
     `brew test btk`.
   - Commit and push `Formula/btk.rb` to `CarbeDev/homebrew-tap`, then update
     the Homebrew note in `docs/INSTALL.md`.
