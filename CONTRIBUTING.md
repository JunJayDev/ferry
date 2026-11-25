# Contributing to Ferry

Bug reports and ideas are welcome. Code contributions are not accepted for
now: `FerryKit` and `FerryClientKit` are also used in the Ferry app for iPhone
and iPad, which is not open source, so pull requests that change code cannot
be merged yet. This may change later.

## Issues

Say which macOS version each Mac runs, what you did, what you expected and
what happened. Logs are in `~/Library/Logs/Ferry/` on each Mac (`host.log`
on the host, `client.log` on the other). Check them for anything private
before you attach them: they can hold window titles and host names.

## Building and testing

To try a change on your own Macs, see [BUILDING.md](BUILDING.md). Before you
report a bug found in your own build, check that it also happens with

```sh
swift build
swift test
```

and say in the issue how to see it, for example with a run against the mock
host (`Scripts/mock-test.sh`).
