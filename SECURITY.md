# Security policy

## Supported versions

Security fixes go into the latest release. Please update to it before reporting.

| Version          | Supported |
| ---------------- | --------- |
| Latest release   | Yes       |
| Older releases   | No        |

## Report a vulnerability

**Please don't open a public issue, discussion or pull request for a security problem.**

Report it privately on GitHub instead: open the repository's **Security** tab and click **Report a vulnerability**
([direct link](https://github.com/mkhafaga/make4k/security/advisories/new)). Only the maintainer sees it.

Include what you can of:

- the Make4K version (the (i) button in the app) and whether you use the installer or the portable zip,
- what the problem is and what an attacker could do with it,
- steps or a file that reproduce it (a crafted image is fine, but no personal photos),
- any idea for a fix.

You'll get a reply as soon as possible, usually within a week. Once the problem is confirmed, it is fixed in a new
release and published as a GitHub security advisory, crediting you unless you'd rather not be named.

## Scope

In scope: the Make4K app, its installer and portable zip, the right-click menu entry, the face helper
(`make4k_faces.exe`), and the build and release workflows in this repository.

Out of scope: problems in the bundled third-party software (Real-ESRGAN, ncnn, ONNX Runtime, DirectML and the others
in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)) that aren't caused by how Make4K uses them; report those to
their projects. Also out of scope: Windows SmartScreen warnings, since the downloads aren't code-signed yet.
