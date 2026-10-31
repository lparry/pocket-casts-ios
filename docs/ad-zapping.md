# Ad Zapping: keep it separate from trunk

Ad Zapping is a personal feature that lives on its own branch, `lparry/auto-ad-skip`, and is rebased onto trunk as trunk moves on. It will never be merged, so the most important thing about any change to it is that the next rebase stays easy. Every change must keep it as separate from the rest of the app as it is now.

## The rules

1. **New code goes in new files.** App code goes in `podcasts/Ad Skipping/`, tests in `PocketCastsTests/Tests/Ad Skipping/`. Both are synchronized folders, so new files there need no project file changes.
2. **Trunk's files only get hooks.** When Ad Zapping needs something to happen in trunk's code, add a one-line call into Ad Zapping code, and put the logic behind it in `podcasts/Ad Skipping/`. Look at how `AdZapPlayback`, `AdActivityIndicatorView` and `EpisodeDetailViewController+AdZapping.swift` do it. Never put logic, state or several lines in a trunk file when a call would do.
3. **Add to trunk's code, never rewrite it.** Insert hook lines next to trunk's lines and leave theirs as they are, so trunk can change them without a conflict. Prefer an early `return` from a hook over restructuring trunk's function.
4. **Avoid the busy spots in trunk's files.** The ends of lists, enums and files are where trunk adds things, so they conflict most. Don't touch `FeatureFlag.swift` (Ad Zapping has no feature flag), `Localizable.strings` or the project file.
5. **Strings go in `podcasts/Ad Skipping/AdZapping.strings`,** with an accessor for each in `AdZapping+L10n.swift`, written like the ones there. Use them as `L10n.adSkipping…` as usual. Never add Ad Zapping strings to `Localizable.strings`.
6. **Some trunk files are built into other targets too.** `PlaybackManager.swift` and `PlayerTabsView.swift` are also in the App Clip, Watch and TV apps, which don't include `Ad Skipping/`. Wrap hooks in them in `#if !APPCLIP && !os(watchOS) && !os(tvOS)`, as the existing ones are.
7. **Every hook is tested.** Add a row for a new hook to `AdZappingHookTests.hooks` that names the file, the function it belongs in, the code, and what the listener loses without it. Those tests read the source and tell whoever rebases next exactly what's missing and where.
8. **Only the hooks commit touches trunk's files.** The bottom commit on trunk, "Ad Zapping: hook it into the rest of the app", holds every change to trunk's files and takes any rebase conflicts. Every commit above it changes only Ad Zapping's own files (`podcasts/Ad Skipping/`, its tests, `docs/ad-zapping.md` and `scripts/check-ad-zapping.sh`), so it never conflicts. Above the hooks commit, use as many commits as is useful: a separate feature, like "Ad Zapping: scan the first 3 minutes…", can keep its own commit, and a fix squashes into the commit it fixes. Move any change to a trunk file into the hooks commit, with `jj squash --into <hooks commit> <those files>`.

## Before you finish

Run every Ad Zapping test, including the hook tests:

```bash
scripts/check-ad-zapping.sh
```

Then check the footprint on trunk's files hasn't grown more than the change needs:

```bash
git diff --stat $(git merge-base HEAD origin/trunk) HEAD -- . ':(exclude)podcasts/Ad Skipping' ':(exclude)PocketCastsTests/Tests/Ad Skipping' ':(exclude)docs/ad-zapping.md' ':(exclude)scripts/check-ad-zapping.sh'
```

## After a rebase

Run `scripts/check-ad-zapping.sh`. A build error usually means trunk renamed something a hook calls: fix the hook, not trunk's code. A failing hook test says which hook is missing, what it breaks, and where it belongs.
