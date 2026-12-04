# Dependency security review — 2026-12-04

The Hex advisories reported on December 4 were checked against OSV/CNA records and
the committed lockfile. Patched dependencies are now locked as follows:

| Package | Previous | Updated |
| --- | --- | --- |
| ash | 3.37.4 | 3.39.1 |
| ash_authentication | 4.15.1 | 4.15.2 |
| ash_sql | 0.8.8 | 0.9.1 |
| assent | 0.2.13 | 0.3.2 |
| db_connection | 2.10.2 | 2.10.3 |
| idna | 7.1.0 | 8.0.0 |
| phoenix | 1.8.16 | 1.8.17 |
| phoenix_live_view | 1.2.13 | 1.2.15 |
| plug | 1.20.3 | 1.20.4 |
| yaml_elixir | 2.12.2 | 2.13.0 |

These address 16 of the 17 reported advisories. Swoosh was also updated to 1.30.0
to support idna 8 without overriding its requirements. Other supporting dependencies
were resolved within the application's existing major version ranges.

## Assent compatibility override

AshAuthentication 4.15.2 still requires Assent below 0.3. The application explicitly
overrides that constraint with Assent `~> 0.3.2`, which fixes
[CVE-2026-117656](https://osv.dev/vulnerability/EEF-CVE-2026-117656).
Assent 0.3 normalizes GitHub subjects to strings; its changes are documented in the
[upstream changelog](https://github.com/pow-auth/assent/blob/v0.3.2/CHANGELOG.md).
The regression suite exercises the actual Assent GitHub code/state/token/user/email
callback with simulated HTTP, then registers through AshAuthentication and checks
the verified email, subject and discarded OAuth credentials. Only GitHub is enabled;
Apple and other OAuth providers are not configured. Remove the override when a
compatible stable AshAuthentication release declares support for patched Assent.

## Remaining Cloak advisory: mitigated, still reported

Cloak 1.1.4 remains the newest published release at review time. Its
[CVE-2026-95105 advisory](https://cna.erlef.org/cves/CVE-2026-95105.html) affects the
unauthenticated AES-CTR ciphers and lists no fixed release. The documented
mitigation is AES-GCM with all CTR decryptors removed.

This application's runtime configuration already uses only
`Cloak.Ciphers.AES.GCM`. It does not configure current or deprecated CTR ciphers.
The existing vault wrapper also rejects GCM authentication failures. Tests enforce
the GCM-only configuration, reject CTR ciphertext and detect modified GCM data.
This is an application-level mitigation, not a patched Cloak package. No advisory
ignore was added: `mix hex.audit` intentionally continues to report this one finding
and exit nonzero until upstream provides a package fix or its advisory changes.

Keep the existing persistent vault key. This dependency update does not change
encryption format or require re-encrypting the application's GCM records. No live
database records or credentials were inspected during verification.

## Rechecking

Run `mix hex.audit` before deployment and after dependency updates. Review new
findings rather than ignoring all findings or assuming today's mitigation applies
to future advisories. Restart the running application after installing updated
dependencies so it loads the patched code. Use the disposable database on port
5434 for automated checks; never load the development `.env` for those checks.
