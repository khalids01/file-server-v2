# Dependency security review — updated 2026-12-23

## December 23 recheck

Hex reported EEF-CVE-2026-155471 in Plug 1.20.6. Upgraded to 1.21.0 and required the patched version in `mix.exs`.

## December 21 recheck

Hex reported 13 advisories across six packages, including the retirement of
Postgrex 0.23.0. Published fixes were verified against OSV and the lockfile now
uses compatible patched releases:

| Package | Previous | Updated |
| --- | --- | --- |
| ash | 3.41.0 | 3.42.1 |
| ash_admin | 1.4.0 | 1.5.2 |
| ash_phoenix | 2.3.26 | 2.3.27 |
| cinder | 0.18.1 | 0.18.2 |
| phoenix_live_view | 1.2.16 | 1.2.18 |
| postgrex | 0.23.0 | 0.23.1 |

Minimum dependency versions now require the security fixes, including Cinder
as a dependency of AshAdmin. The LiveView minimum is 1.2.17, which contains the
three reported fixes. Both `mix deps.get` and `mix hex.audit --check-unused-ignores`
completed successfully with no retired packages or advisories. `mix precommit`
passed all 202 tests against disposable PostgreSQL 18. The 16 JavaScript tests,
asset build and Ash codegen check also passed. Existing multipart deprecation
warnings are still emitted by Plug.

## December 13 recheck

The Hex audit flagged six advisories in Mint 1.11.0. The lockfile now uses
Mint 1.12.0. A fresh `mix hex.audit` reported no retired packages or security
advisories.

## December 12 recheck

The pre-push online Hex audit found ten new advisories in six locked packages,
including critical OAuth account-resolution behavior in AshAuthentication and high
memory-exhaustion risk in Phoenix socket decoding. Updated compatible releases:

| Package | Previous | Updated |
| --- | --- | --- |
| ash | 3.39.1 | 3.41.0 |
| ash_authentication | 4.15.2 | 4.15.4 |
| phoenix | 1.8.17 | 1.8.18 |
| phoenix_live_view | 1.2.15 | 1.2.16 |
| hpax | 1.1.0 | 1.1.1 |
| decimal | 3.2.0 | 3.2.1 |

OSV records list fixes for the three Ash issues at 3.39.2/3.40.0/3.40.1,
[authentication at 4.15.3](https://osv.dev/vulnerability/EEF-CVE-2026-142372),
[Phoenix at 1.8.18](https://osv.dev/vulnerability/EEF-CVE-2026-121807),
[LiveView at 1.2.16](https://osv.dev/vulnerability/EEF-CVE-2026-144442),
HPAX at 1.1.1 and Decimal at 3.2.1. Direct dependency constraints now exclude the
vulnerable Ash, authentication, Phoenix and LiveView versions. Supporting AshSql,
Bandit, Plug, Spark and WebSock versions resolved within existing compatible ranges.
No advisory ignores or weakened authorization were introduced. The patched lockfile
passes `mix hex.audit` without retired or advisory packages. Verification also
passed mix precommit (201 tests), 16 JavaScript tests, assets and the Ash codegen
check. New Plug deprecation messages originate in multipart decoder integration;
functionality remains covered by the upload/API tests. Restart running Phoenix
processes after pulling so they load the patched modules.

## December 5 baseline


The Hex advisories reported on December 4 were checked against OSV/CNA records and
the committed lockfile. The December 5 baseline versions were:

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

AshAuthentication 4.15.4 still requires Assent below 0.3. The application explicitly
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
`mix deps.get` and the online `mix hex.audit` passed without advisories at that review.
The latest recheck is recorded above.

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
