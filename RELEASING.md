# Releasing (iOS)

The SDK is released through Swift Package Manager only. **A release is a version
tag.** CocoaPods is no longer used.

## Cut a release

1. Set `s.version` in `KYCWidget.podspec` to the new version. Nothing installs
   from that file any more, but the pre-push hook compares it with the tag.
2. Commit on `main`, tag that commit with the same number, and push both:

```bash
git tag -a 1.0.6 -m 1.0.6
git push origin main 1.0.6
```

GitLab CI then copies `main` and the tag to the GitHub repository that apps
install from.

## What apps depend on

```swift
.package(url: "https://github.com/talktothelaw/kyc-insight.git", from: "1.0.6")
```

The React Native SDK pins one exact tag, so it needs a tag before it can use a
new iOS version.

## Consequences worth knowing

**`main` is live too.** An app that follows the `main` branch gets every merge on
its next update, before any tag.

**A tag is permanent.** Apps lock to the commit behind it, so never move or reuse
one. Fix a bad release with a higher version.

**CI does not build or test iOS.** The `validate` job needs a macOS runner and is
off until `IOS_VALIDATE_ENABLED=true` is set, so run the tests before tagging.

## Verify a release

```bash
git ls-remote --tags https://github.com/talktothelaw/kyc-insight.git
```
