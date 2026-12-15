# Security policy

## Report a vulnerability

Use [Report a vulnerability](https://github.com/Omnix-hq/omux/security/advisories/new) to contact the maintainers privately. Use [GitHub Issues](https://github.com/Omnix-hq/omux/issues) for ordinary bugs and feature requests. Keep vulnerabilities on the private advisory route rather than a public issue.

Include the Omux version or commit, platform, affected component, conditions required, and the impact you observed. Share a minimal reproduction in a test workspace you control. Remove tokens, pairing links, account details, private terminal output, and private paths or local URLs from logs and attachments.

### Example report

Use a disposable workspace and describe it with public identifiers only:

```text
Windows version: Windows 11 23H2, build 22631, x64
Omux build: Windows preview 0.1.0 (omux-windows-x64-preview-0.1.0-setup.exe)
Source: commit abc1234, workflow run 1234567890
Workspace: disposable folder created for this report
Component: Web Preview
Conditions: the steps that reproduce the issue
Impact: what you observed
```

For Windows, find the build and installer details in the [Windows guide](https://github.com/Omnix-hq/omux/blob/main/Windows/README.md). Replace usernames and paths with placeholders, and do not attach terminal contents, credentials, account details, or local URLs.

Please give maintainers time to investigate and coordinate disclosure before publishing details.

## Scope

Report issues in the macOS app, the Android or iOS companion in this repository, the Windows desktop preview, pairing and remote input, the local control socket, or the Supabase integration. For the Windows preview, use the [Windows guide](https://github.com/Omnix-hq/omux/blob/main/Windows/README.md) to identify the installed build, installer, and verification record. Maintainers review the current code on `main` and the [latest published preview](https://github.com/Omnix-hq/omux/releases). If you encountered the issue in an older build, include its version and whether you can reproduce it in a current build.

Mobile Access can expose terminal output and accept commands from paired devices. Share pairing credentials only with people you trust and turn off sharing to revoke that session. Report vulnerabilities in external services to the relevant provider.

## Release integrity

Each preview includes SHA-256 checksums for its binaries. The preview archives use an ad-hoc signature on macOS and a debug signature on Android. See the individual release notes for the platforms and signing status of each download.
