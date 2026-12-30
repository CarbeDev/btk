#!/usr/bin/env bash
# Shared temporary Git repository fixture builders for BTK differential conformance.

fixture_git_env() {
    local work="$1"
    export HOME="$work/home"
    export XDG_CONFIG_HOME="$work/xdg_config"
    export XDG_DATA_HOME="$work/xdg_data"
    export XDG_CACHE_HOME="$work/xdg_cache"
    export XDG_STATE_HOME="$work/xdg_state"
    unset RIPGREP_CONFIG_PATH GREP_OPTIONS TIME_STYLE QUOTING_STYLE CLICOLOR_FORCE
    export GIT_CONFIG_NOSYSTEM=1
    export GIT_CONFIG_GLOBAL=/dev/null
    export GIT_CEILING_DIRECTORIES="$work"
    export GIT_AUTHOR_NAME="Test User"
    export GIT_AUTHOR_EMAIL="test@example.com"
    export GIT_COMMITTER_NAME="Test User"
    export GIT_COMMITTER_EMAIL="test@example.com"
    export GIT_AUTHOR_DATE="2026-12-30T10:00:00+00:00"
    export GIT_COMMITTER_DATE="2026-12-30T10:00:00+00:00"
    export RTK_TELEMETRY_DISABLED=1
    export LC_ALL=C
    mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"
}

fixture_init_repo() {
    local dir="$1"
    mkdir -p "$dir"
    git -C "$dir" init -q -b main
    git -C "$dir" config user.name "Test User"
    git -C "$dir" config user.email "test@example.com"
}

fixture_clean_repo() {
    local dir="$1"
    fixture_init_repo "$dir"
    printf 'line 1\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
    printf 'beta original\n' >"$dir/beta.txt"
    git -C "$dir" add alpha.txt beta.txt
    git -C "$dir" commit -q -m "Initial commit"
}

fixture_dirty_repo() {
    local dir="$1"
    fixture_clean_repo "$dir"
    printf 'line 1\nline 2\nline 3\nline 4 modified\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
    printf 'staged content\n' >"$dir/staged.txt"
    git -C "$dir" add staged.txt
    printf 'untracked content\n' >"$dir/untracked.txt"
}

fixture_detached_repo() {
    local dir="$1"
    fixture_clean_repo "$dir"
    git -C "$dir" checkout -q --detach HEAD
    printf 'detached change\n' >>"$dir/alpha.txt"
}

fixture_conflict_repo() {
    local dir="$1"
    fixture_init_repo "$dir"
    printf 'base line\n' >"$dir/shared.txt"
    git -C "$dir" add shared.txt
    git -C "$dir" commit -q -m "Base commit"
    git -C "$dir" checkout -q -b side
    printf 'side branch change\n' >"$dir/shared.txt"
    git -C "$dir" commit -q -am "Side branch edit"
    git -C "$dir" checkout -q main
    printf 'main branch change\n' >"$dir/shared.txt"
    git -C "$dir" commit -q -am "Main branch edit"
    git -C "$dir" merge side >/dev/null 2>&1 || true
    if [[ -z "$(git -C "$dir" ls-files -u)" ]]; then
        echo "FIXTURE ERROR: expected unmerged index entries in $dir" >&2
        return 1
    fi
}

fixture_diff_modified_repo() {
    local dir="$1"
    fixture_clean_repo "$dir"
    printf 'line 1\nline 2\nline 3\nline 4 modified\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
}

fixture_diff_add_del_repo() {
    local dir="$1"
    fixture_clean_repo "$dir"
    printf 'added line\n' >"$dir/added.txt"
    git -C "$dir" add added.txt
    rm "$dir/beta.txt"
    printf 'line 1\nline 2\nline 3\nline 4 updated\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
}

fixture_log_repo() {
    local dir="$1"
    fixture_init_repo "$dir"
    printf 'one\n' >"$dir/file.txt"
    git -C "$dir" add file.txt
    GIT_AUTHOR_DATE="2026-12-28T09:00:00+00:00" GIT_COMMITTER_DATE="2026-12-28T09:00:00+00:00" \
        git -C "$dir" commit -q -m "Initial commit"

    printf 'two\n' >>"$dir/file.txt"
    GIT_AUTHOR_DATE="2026-12-29T10:00:00+00:00" GIT_COMMITTER_DATE="2026-12-29T10:00:00+00:00" \
        git -C "$dir" commit -q -am "Add alpha feature"

    printf 'three\n' >>"$dir/file.txt"
    GIT_AUTHOR_DATE="2026-12-30T11:00:00+00:00" GIT_COMMITTER_DATE="2026-12-30T11:00:00+00:00" \
        git -C "$dir" commit -q -am $'Fix beta edge case\n\nExtra context line 1\nExtra context line 2'
    git -C "$dir" tag v0.1.0
}

fixture_unborn_repo() {
    local dir="$1"
    fixture_init_repo "$dir"
}

fixture_non_repo() {
    local dir="$1"
    mkdir -p "$dir"
}

# --- M2 filesystem and search fixture builders ---

fixture_m2_tree() {
    local dir="$1"
    mkdir -p "$dir/src/sub" "$dir/docs"
    printf 'alpha needle\nbeta bar\ngamma needle baz\n' >"$dir/src/a.txt"
    printf 'needle line 1\nother\nneedle line 3\n' >"$dir/src/sub/b.txt"
    printf 'src helper\n' >"$dir/src/helper.txt"
    printf 'src extra\n' >"$dir/src/extra.txt"
    printf 'doc needle\ndoc second needle\n' >"$dir/docs/readme.md"
    ln -s a.txt "$dir/src/link_a"
}

fixture_m2_empty_dir() {
    local dir="$1"
    mkdir -p "$dir"
}

fixture_m2_unusual_dir() {
    local dir="$1"
    mkdir -p "$dir/sub"
    printf 'needle space\nneedle space 2\n' >"$dir/sub/old file.txt"
    printf 'needle lead\nneedle lead 2\n' >"$dir/sub/ lead.txt"
    printf 'needle dash\nneedle dash 2\n' >"$dir/sub/-dash.txt"
    printf 'needle one\nother\nneedle two\n' >"$dir/sub/café_日本語.txt"
    ln -s "old file.txt" "$dir/sub/link space"
}

fixture_m2_large_dir() {
    local dir="$1"
    mkdir -p "$dir/src/alpha" "$dir/src/beta" "$dir/src/gamma" "$dir/src/delta"
    local i
    for i in $(seq 1 30); do
        printf 'needle a %s\nneedle a %s extra\n' "$i" "$i" >"$dir/src/alpha/file_${i}.txt"
        printf 'needle b %s\nneedle b %s extra\n' "$i" "$i" >"$dir/src/beta/file_${i}.txt"
        printf 'needle c %s\nneedle c %s extra\n' "$i" "$i" >"$dir/src/gamma/file_${i}.txt"
        printf 'needle d %s\nneedle d %s extra\n' "$i" "$i" >"$dir/src/delta/file_${i}.txt"
    done
}

fixture_m2_denied_dir() {
    local dir="$1"
    mkdir -p "$dir/locked"
    printf 'needle visible\n' >"$dir/visible.txt"
    chmod 000 "$dir/locked"
}

fixture_m2_colon_dir() {
    local dir="$1"
    mkdir -p "$dir/7:1" "$dir/7:2"
    printf '128\n' >"$dir/7:1/read_ahead_kb"
    printf '128\n' >"$dir/7:2/read_ahead_kb"
    printf '128\n128\n' >"$dir/a.txt"
}

fixture_show_repo() {
    local dir="$1"
    fixture_init_repo "$dir"
    printf 'context line 01 with enough text\ncontext line 02 with enough text\ncontext line 03 adjacent\nline 4\ncontext line 05 adjacent\ncontext line 06 with enough text\ncontext line 07 with enough text\n' >"$dir/alpha.txt"
    git -C "$dir" add alpha.txt
    git -C "$dir" commit -q -m "Initial commit"
    printf 'context line 01 with enough text\ncontext line 02 with enough text\ncontext line 03 adjacent\nline 4 changed\ncontext line 05 adjacent\ncontext line 06 with enough text\ncontext line 07 with enough text\n' >"$dir/alpha.txt"
    GIT_AUTHOR_DATE="2026-12-30T11:30:00+00:00" GIT_COMMITTER_DATE="2026-12-30T11:30:00+00:00" \
        git -C "$dir" commit -q -am $'Update alpha line 4\n\nBody detail 1\nBody detail 2'
}

fixture_show_merge_cc_repo() {
    local dir="$1"
    fixture_clean_repo "$dir"
    git -C "$dir" checkout -q -b side
    printf 'line 1\nline 2\nline 3\nline 4 side\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
    git -C "$dir" commit -q -am "Side edit"
    git -C "$dir" checkout -q main
    printf 'line 1\nline 2\nline 3\nline 4 main\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
    git -C "$dir" commit -q -am "Main edit"
    git -C "$dir" merge side >/dev/null 2>&1 || true
    printf 'line 1\nline 2\nline 3\nline 4 resolved\nline 5\nline 6\nline 7\n' >"$dir/alpha.txt"
    git -C "$dir" add alpha.txt
    git -C "$dir" commit -q -m "Resolve merge conflict"
}

fixture_git_grep_repo() {
    local dir="$1"
    fixture_init_repo "$dir"
    mkdir -p "$dir/src/sub" "$dir/docs"
    printf 'alpha needle\nbeta bar\ngamma needle baz\n' >"$dir/src/a.txt"
    printf 'needle line 1\nother\nneedle line 3\n' >"$dir/src/sub/b.txt"
    printf 'doc needle\ndoc second needle\n' >"$dir/docs/readme.md"
    git -C "$dir" add src docs
    git -C "$dir" commit -q -m "Seed search corpus"
}

fixture_m2_expanded_dir() {
    local dir="$1"
    mkdir -p "$dir/ignored" "$dir/sub"
    printf 'needle hidden 1\nneedle hidden 2\n' >"$dir/.hidden.txt"
    printf 'needle ignored 1\nneedle ignored 2\n' >"$dir/ignored/skip.txt"
    printf 'needle sub 1\nneedle sub 2\n' >"$dir/sub/keep.txt"
    printf 'needle md 1\nneedle md 2\n' >"$dir/sub/note.md"
}
