# Copyright and Third-Party Notices

Syncthing for HarmonyOS — Copyright (c) 2026 forwardz666 and contributors

This project is licensed under the **Mozilla Public License 2.0 (MPL-2.0)**; the
full license text is in [LICENSE](LICENSE).

The repository combines works from several origins. The applicable terms for each
are as follows.

1. **Embedded Syncthing core** — derived from `github.com/syncthing/syncthing`,
   licensed under the MPL-2.0. Upstream license obligations and copyright notices
   must be retained when redistributing the source or binary.

2. **Code original to this repository** — the ArkTS UI, Harmony NAPI bridge,
   background-sync logic, i18n, diagnostics and related build glue written for
   this port. Copyright (c) 2026 forwardz666 and contributors, licensed under the
   MPL-2.0.

3. **Portions derived from a predecessor project** — some files (for example
   `ARCHITECTURE.md`, `MODULE_DESIGN.md` and the CMake/NAPI scaffolding) originate
   from `github.com/xinjinshao/SyncthingHarmonyOSNext`, the architectural baseline
   for the c-archive + NAPI integration used here. **That repository declares no
   license**, so its copyright remains with its author and is NOT covered by the
   MPL-2.0 grant above. Those files are retained for attribution; reusing them
   elsewhere requires permission from that author.

4. **Syncthing Android** — UI/workflow patterns and the Chinese translations for
   Syncthing terms (for example "Introducer" → "作为中介") are referenced from
   `github.com/syncthing/syncthing-android`, licensed under the MPL-2.0.

5. **Trademarks** — "Syncthing" is a trademark of the Syncthing contributors. This
   project is an independent port and is not officially affiliated with or endorsed
   by the Syncthing project.
