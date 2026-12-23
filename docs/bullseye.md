# Debian 11 (Bullseye) — Frozen Support

**Status: FROZEN** (as of Debianito `e7b474a`+, 2026-12)

Debian 11 (Bullseye) support in Debianito is **frozen**. The branch accepts only
critical and security fixes. No new features, no new packages, no UX changes.

---

## Why

| Fact | Consequence |
|------|-------------|
| Bullseye LTS ended on **31 Aug 2026** | No further security updates from Debian |
| Repositories moved to `archive.debian.org` | APT metadata is stale; signatures may be expired |
| `nvidia-driver` 470 and `nvidia-legacy-390xx` are terminal branches | No upstream fixes arrive |
| The branch is 1.071 lines duplicating 12/13 functionality | Every behaviour change costs two implementations |

The archive phase is detected and applied automatically by
[`check_bullseye_archive_phase()`](../modules/bullseye/legacy.sh:8):
from September 2026 onward, `/etc/apt/sources.list` is offered a rewrite to
`archive.debian.org` with a timestamped backup ( [`legacy.sh:39-49`](../modules/bullseye/legacy.sh:39)).

---

## What "frozen" means in practice

**Allowed**

- Security fixes affecting Debian 11 users.
- Fixes for crashes or data loss specific to the Bullseye path.
- Corrections to incorrect package names still present in the archive.

**Not allowed**

- New installable software, new menu entries, new categories.
- Refactors that only improve style.
- New dependencies.

---

## Scope of the frozen branch

| File | Lines | Responsibility |
|------|-------|----------------|
| `modules/bullseye/legacy.sh` | 234 | Hardware detection, archive phase, NVIDIA legacy drivers (Kepler → 470, Fermi → 390), lightweight gaming |
| `modules/bullseye/extras.sh` | 816 | Software catalogue using official repositories only |
| `modules/bullseye/repos.sh` | 21 | Classic `sources.list` configuration |

These modules are sourced eagerly and conditionally by the entry point
( [`debianito.sh:86-90`](../debianito.sh:86)) and dispatched by `DEBIAN_VERSION = "11"`
checks in [`debianito.sh:159`](../debianito.sh:159), `:168`, `:200`, `:225`.

---

## Driver policy on Bullseye

| GPU generation | Package | Notes |
|----------------|---------|-------|
| Fermi | `nvidia-legacy-390xx-driver` | Final branch for Fermi |
| Kepler | `nvidia-driver` (470) | Bullseye ships 470 as the standard driver |
| Everything else | `nvidia-driver` | No open-module path on Bullseye |

Installation failures now abort with a red dialog instead of a false success
( [`legacy.sh:93-99`](../modules/bullseye/legacy.sh:93)).

---

## Migration guidance

Users still on Debian 11 who need current drivers, Mesa or security updates
should upgrade to Debian 12 or 13. Debianito supports both without restriction.

Bullseye users remain able to run the script; they simply receive the frozen
feature set described above.

---

## Related

- [Repository configuration](repos_config.md)
- [GPU / drivers](gpu.md)
- [Codebase analysis and ADRs](../specs/debianito_analisis.md) — ADR-3
