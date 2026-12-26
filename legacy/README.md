# legacy/: imported trees that are not part of the platform

These 21 `exprsn-*` service trees and `shared/` came in with the
unrelated-histories merge (`89ff0ef`, 2026-08-10). They used to sit under `src/`
and moved here for BUG-081, because their 6,323 lint errors kept the required
`lint` gate red.

- Nothing in the gateway, the 14 modules in `src/modules/registry.js`, the
  workers, Docker, CI or `package.json` loads this code.
- It is outside the lint globs (`src`, `services`) on purpose. Don't add
  platform code here, and don't import from here into `src/` or `services/`.
- The platform's own modules live in `services/`. Its shared package is the
  repo-root `shared/`, not `legacy/shared/`.
- `exprsn-dbadmin` is the predecessor of the planned database editor
  (`docs/plans/Design.md` §11 and §14 DB-1). Keep it until that module ships.
- The only code that still points here arrived in the same merge (`cli/`,
  `admin/`, `seeders/`, `setup.sh`, `tools/`, `test-ipc-communication.js` and
  some of `scripts/`), plus the old standalone launcher
  `services/moderator/start-moderator.sh`.
- Markdown files inside these trees still show the old `src/` paths.
