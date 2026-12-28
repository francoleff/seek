# Security Policy

Seek is a native web browser. It loads untrusted pages, stores browsing data, and keeps password metadata for a local vault (secrets live in the platform credential store, such as the macOS Keychain). Please report security issues privately.

## Supported versions

Security fixes are applied to the latest release on `main`.

| Version | Supported |
| --- | --- |
| 1.0.x | Yes |
| < 1.0 | No |

## Reporting a vulnerability

**Do not open a public GitHub issue for security reports.**

Use one of these private channels:

1. [GitHub private vulnerability reporting](https://github.com/francoleff/seek/security/advisories/new) for [francoleff/seek](https://github.com/francoleff/seek)
2. If private reporting is unavailable, contact the maintainers through GitHub and ask for a private channel before sending details

Include as much of the following as you can:

- A description of the issue and its impact
- The Seek version, OS, and CPU architecture
- Steps to reproduce, or a proof of concept
- Whether the issue affects page loading, the password vault, local files, downloads, or the update/install path
- Any suggested fix, if you have one

You should receive an acknowledgement within 7 days. We will keep you informed as we investigate and coordinate a fix and disclosure.

## Scope

Reports we are especially interested in:

- Remote code execution or sandbox escapes from web content
- Bypasses of content blocking, navigation policy, or origin isolation
- Exposure of vault secrets, cookies, history, or local files
- Unsafe handling of downloads, custom CSS, or imported browser data
- Supply-chain issues in release artifacts or the Blood toolchain pin

Please avoid privacy-invasive testing against other people's data, and do not exfiltrate more information than needed to demonstrate the issue.

## Safe harbor

We will not pursue legal action against researchers who:

- Make a good-faith effort to follow this policy
- Avoid privacy violations, data destruction, and service disruption
- Give us a reasonable time to remediate before public disclosure

Thank you for helping keep Seek users safe.
