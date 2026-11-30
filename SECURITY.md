# Security Policy

## Supported versions

Only the latest release receives security fixes.

## Reporting a vulnerability

Please **do not** open a public issue for security problems.

Instead, use the **"Report a vulnerability"** button in the [Security tab](https://github.com/Jo-ReverseLab/kindle-storage-filler/security) of this repository. This sends a private report that only the maintainer can see.

Helpful details:
- KindleFill version, macOS version and Kindle model
- Steps to reproduce or a proof of concept
- The possible impact

Examples of what counts as a security problem here:
- KindleFill writes to or deletes files outside the Kindle volume or outside the Kindle root
- Device data such as serial numbers ends up in the app, the log file or command output
- The helper tools can be tricked into running or loading untrusted code

## What happens next

- I will confirm receipt within 7 days.
- I will investigate, prepare a fix and publish a new release as soon as possible.
- You will be credited in the release notes unless you prefer to stay anonymous.

## Out of scope

- Vulnerabilities in third-party libraries such as `libmtp` – please report them to the respective project. I will update the dependency once a fix is available.
- Risks of jailbreaking itself or of firmware changes made by other tools.
