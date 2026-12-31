# Releasing adto-ios

Nobody publishes a version without being asked.

**The tag `v<version>` is the release.** Xcode finds it as soon as it is pushed, before any check has run on it.
So everything is checked before the tag.

## Every release

1. In a pull request, set the version in `Sources/AdtoSDK/SDKVersion.swift` and in the install text of
   `README.md`. `CHANGELOG.md` starts with `## [<version>] - <date>`, the date as `2027-01-31`. It takes the
   place of `## [Unreleased]`. Where `README.md` says that something comes with "the next version", take that out.
2. Merge it, and wait until CI on `main` is green.
3. On that commit, check and tag:
   ```bash
   tag=v1.2.3
   git fetch && git switch --detach origin/main
   tool/check_release.sh "$tag" && git tag "$tag" && git push origin "$tag"
   ```
4. [The release workflow](.github/workflows/release.yml) checks the tag again, runs CI and makes the GitHub
   release. A version with a suffix, such as `1.0.0-beta.1`, is marked as a pre-release.
5. Add the package to a new app in Xcode, with the new version.

An app has to name a pre-release: `from: "1.0.0"` does not find `1.0.0-beta.1`. In Xcode use the rule
**Exact Version**, in a `Package.swift` write `exact: "1.0.0-beta.1"`.

## When the workflow fails

The version is out already. For a problem of the runner or the network, re-run the failed jobs. For a mistake in
the code, publish the next version. If the workflow stopped before the GitHub release, make that one by hand, so that
it can say which version to use instead:

```bash
gh release create v1.2.3 --verify-tag --prerelease --notes "Use 1.2.4 instead."
```

## A bad version

A tag never moves and is never deleted: Swift Package Manager remembers which commit a version was, and refuses
another one. Fix the mistake and publish the next version. Say in the changelog and in the GitHub release of the
bad one which version to use instead.

## What must be set up

Before the first tag, a rule in the repository: only an admin makes a tag `v*`, and nobody moves or deletes one.
There is no secret.
