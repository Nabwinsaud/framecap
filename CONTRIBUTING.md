# Contributing to Framecap

Thanks for helping. Framecap is a small, native app, so please keep changes focused.

## Build

```sh
./scripts/make-local-cert.sh   # once: stable local signing, so permissions persist across rebuilds
./build.sh install             # build, install to /Applications and launch
```

Or open `Framecap.xcodeproj` in Xcode. If you change `project.yml`, run `xcodegen`.

The code must build with **zero warnings** under Swift 6 strict concurrency. CI checks this on every pull request.

## Commit messages

Framecap uses [Conventional Commits](https://www.conventionalcommits.org): `type(scope): summary`

| Type | Use for |
|---|---|
| `feat` | A new feature |
| `fix` | A bug fix |
| `docs` | README, guides, comments |
| `refactor` | A code change that doesn't change behaviour |
| `perf` | A performance improvement |
| `build` | `build.sh`, the Xcode project, signing |
| `ci` | GitHub Actions |
| `chore` | Maintenance (version bumps, cleanup) |

Scopes: `capture`, `audio`, `camera`, `area`, `ui`, `release`.

Examples:

```
feat(camera): add rectangle bubble shape
fix(area): let clicks pass through the recording frame
docs: add install instructions for Homebrew
```

## Releasing (maintainers)

1. Bump `VERSION` in `build.sh` and `MARKETING_VERSION` in `project.yml`, then add a section to `CHANGELOG.md`.
2. Commit with `chore(release): v<version>` and push.
3. Run `./scripts/release.sh --publish` to build the universal zip and create the GitHub release.
4. Update `version` and `sha256` in `Casks/framecap.rb` in [homebrew-tap](https://github.com/Nabwinsaud/homebrew-tap).
