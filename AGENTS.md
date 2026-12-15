# Omux repository instructions

Prefix shell commands with `rtk` in this checkout.

## Working from this checkout

Use the checkout the user opens. When the task needs isolation to protect existing edits, create or select a worktree yourself and run the task there. The user can keep working from this checkout and does not need to open the other worktree to start a task.

## Android app link in releases

For each Omux release, include a **Get the Android app on GitHub** link in the release notes, instructions, and handoff. Point it to the [latest Omnix-App release page](https://github.com/bibek200620/Omnix-App/releases/latest), where users can download the APK. Verify that the release page opens and lists an APK. Omit direct APK download links from Omux release materials. Keep Omux GitHub release assets and checksums scoped to desktop packages and their supporting files. Use the standalone companions in this repository for local builds and CI.

## GitHub Desktop handoff

Leave staging, committing, pushing, and creating or merging pull requests to the user.

- For GitHub Desktop, give the repository or worktree, branch, exact files to select, and separate copy-paste blocks for the commit Summary and Description.
- Include copy-paste `git add` and `git commit` commands scoped to the files changed for the task.
- When a pull request is needed, give the base and compare branches, a copy-ready title and body, and the verification results.
- When the user asks to merge a pull request, verify its current checks and review status, then give the exact `gh pr merge` command and identify any pending requirements.
