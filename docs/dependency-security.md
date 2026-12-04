# Dependency security review — updated 2026-12-05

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

These upgrades address 16 of the 17 reported advisories. The remaining Cloak
dependency was removed on December 5 as described below. Swoosh was also updated to 1.30.0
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

## Cloak advisory: dependency removed

Cloak 1.1.4 remains the newest published release at review time. Its
[CVE-2026-95105 advisory](https://cna.erlef.org/cves/CVE-2026-95105.html) affects the
unauthenticated AES-CTR ciphers and lists no fixed release. The documented
mitigation is AES-GCM with all CTR decryptors removed.

On December 5, removed `cloak` and the unused `ash_cloak` dependency entirely.
`App.Vault` now calls Erlang/OTP's `:crypto.crypto_one_time_aead` for AES-256-GCM
directly. There is no CTR implementation or cipher fallback in the application.
The vault is stateless and no longer starts a supervised Cloak process. No
advisory ignores, dependency renaming or private forks were used. Both
`mix deps.get` and the online `mix hex.audit` now pass without advisories.

The adapter retains the exact existing envelope: the fixed `AES.GCM.V1` header,
16-byte random IV, 16-byte authentication tag, ciphertext and `AES256GCM`
authenticated data. A fixture-only rehearsal checked both directions against
Cloak 1.1.4 before removal. Permanent tests include ciphertext captured from that
release, empty values, fresh IVs, modifications to every envelope byte, truncated
data, wrong keys, malformed input and rejection of CTR ciphertext. Failed
authentication always returns an error, never plaintext or an `:error` value as data.

Keep the existing persistent vault key. `CLOAK_KEY` remains a supported environment
alias with the same precedence over `STORAGE_ENCRYPTION_KEY`. This update does not change
encryption format or require re-encrypting the application's GCM records. No live
database records or credentials were inspected during verification.

## Rechecking

Run `mix hex.audit` before deployment and after dependency updates. Review new
findings rather than ignoring them. Restart the running application after installing updated
dependencies so it loads the patched code. Use the disposable database on port
5434 for automated checks; never load the development `.env` for those checks.
