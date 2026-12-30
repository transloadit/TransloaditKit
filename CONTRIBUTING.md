# Contributing

Build, run the tests, and validate the pod on macOS with Xcode and CocoaPods installed:

```sh
swift build
swift test
pod lib lint Transloadit.podspec --allow-warnings
```

`--allow-warnings` is used only to accept deployment-target warnings from TUSKit
3.6.0's published podspec (iOS 10.0 / macOS 10.11), until TUSKit publishes newer
minimums or TransloaditKit leaves CocoaPods. Xcode 27 rejects those targets with
build errors, so the flag alone does not make lint pass on that toolchain; see
[CocoaPods](#cocoapods).

## Releasing

Release preparation and publication are separate steps. Prepare a PR that:

- Updates `s.version` in `Transloadit.podspec`.
- Updates `TransloaditAPI.clientHeader` in `Sources/TransloaditKit/TransloaditAPI.swift` to the same version.
- Moves the release notes from `## Next` into a `## VERSION` section in `CHANGELOG.md`, leaving `## Next` for future changes.

Merge the preparation PR into `main` and confirm its build and tests pass before publishing.
For 3.6.0, the preparation PR was #47 and the merged commit was
`d6628f3d7fe5b90bc8271f4912d7cadb25360a27`.

### Tag and GitHub release

The commands below show 3.6.0. For a new release, replace the version and commit
with those from its merged preparation PR. From the repository checkout, create
an annotated tag and use the matching changelog section, including its heading,
as the GitHub release body. Continue only after each command block succeeds.

```sh
(
  set -e
  RELEASE_VERSION=3.6.0
  RELEASE_COMMIT=d6628f3d7fe5b90bc8271f4912d7cadb25360a27
  git fetch origin main --tags
  git merge-base --is-ancestor "$RELEASE_COMMIT" origin/main
  git tag -a "$RELEASE_VERSION" "$RELEASE_COMMIT" -m "$RELEASE_VERSION"
  git push origin "refs/tags/$RELEASE_VERSION"

  RELEASE_NOTES="$(mktemp)"
  trap 'rm -f "$RELEASE_NOTES"' EXIT
  git show "$RELEASE_COMMIT:CHANGELOG.md" | awk -v version="$RELEASE_VERSION" '
    /^## / {
      if (release) exit
      release = ($0 == "## " version)
    }
    release { print }
  ' > "$RELEASE_NOTES"
  test -s "$RELEASE_NOTES"
  gh release create "$RELEASE_VERSION" --repo transloadit/TransloaditKit \
    --verify-tag --title "$RELEASE_VERSION" --notes-file "$RELEASE_NOTES"
)
```

Confirm the published release has the expected notes and that the tag points to
the merged preparation commit.

If the tag was pushed but GitHub release creation failed, fetch the tags and
confirm `git rev-parse 3.6.0^{commit}` matches the preparation commit. Rerun the
block with the `git tag -a` line omitted. If the release already exists, inspect
it with `gh release view 3.6.0` instead of recreating it.

### CocoaPods

CocoaPods trunk is [read-only](https://blog.cocoapods.org/CocoaPods-Specs-Repo/), so
3.6.0 is the last version there. Apps that use CocoaPods install newer versions
from the Git tag, as shown in the README. Keep `Transloadit.podspec` working and
update the tag in the README with each release.

[TUSKit 3.6.0](https://github.com/tus/TUSKit/blob/3.7.0/CHANGELOG.md) is the last
version of our dependency on CocoaPods. Its podspec declares iOS 10.0 and macOS
10.11, which Xcode 27 rejects.

A release is complete when its tag and GitHub release are published.
