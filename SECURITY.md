# Security policy

This page explains which Mankai versions get security fixes, and how to report a vulnerability
privately.

## Supported versions

The maintainers fix security issues in the latest release of each gem. Older releases might not get
fixes.

## Report a vulnerability

Don't open a public issue for a security problem. Instead,
[report it privately on GitHub](https://github.com/thisisibrahimd/mankai/security/advisories/new),
and include the following:

- The gem and the affected version
- A description of the issue and its impact
- Steps to reproduce the issue, including a minimal script if possible

The maintainers acknowledge reports within a few days. They release a fix before anyone discloses
details publicly.

## Scope

Reports about the gems in `gems/` and about the demo app are in scope. Report vulnerabilities in
dependencies to those projects' maintainers. After a dependency releases a fix, Mankai updates to
it.
