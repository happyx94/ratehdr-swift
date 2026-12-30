# Contributing

Bug reports and PRs are welcome. Small focused PRs are easiest to review.

## Before you start

- For a new header scheme or a behavior change, open an issue first so we can agree on the shape.
- Issues labeled `good first issue` are small and have the relevant code and docs linked.
- Please link the API's official docs for any header you add or change. Blog posts and SDK source
  are fine as extra context, but the docs are what the parser follows.

## Running the checks

Swift 6.0 is the oldest supported toolchain, and the package builds in Swift 6 language mode. CI
runs Linux (6.0 and latest), macOS, an Android build and DocC with warnings as errors:

```sh
swift build -c release -Xswiftc -warnings-as-errors
swift test
```

Add a test in `Tests/RateHdrTests` for every header form you touch, using real header values from
the docs where you can. If you change public API, update the DocC comments too. The package has no
dependencies; please keep it that way.

## Other ports

This is a port of the Go library [ratehdr](https://github.com/happyx94/ratehdr). A
[TypeScript](https://github.com/happyx94/ratehdr-js) port exists too. Behavior changes usually land
in Go first and the matching Go commit is linked from the issue; its tests are a good template. You
don't need to port your change to the other repos. If it changes what gets parsed, say so in the
PR and I'll carry it over so all ports keep giving the same answers.

## Releases

Add a line for your change at the top of `CHANGELOG.md` under an `Unreleased` heading. Releases
are tagged from `main`.

## Security

Please report security problems privately, as described in [SECURITY.md](SECURITY.md).
