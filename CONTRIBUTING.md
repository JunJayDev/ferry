# Contributing to Ferry

Issues and pull requests are welcome.

## Issues

Say which macOS version each Mac runs, what you did, what you expected and
what happened. Logs are in `~/Library/Logs/Ferry/` on each Mac (`host.log`
on the host, `client.log` on the other). Check them for anything private
before you attach them: they can hold window titles and host names.

## Pull requests

`FerryKit` and `FerryClientKit` are also used in the Ferry app for iPhone and
iPad, which is not open source. So a pull request that changes code can be
merged only after you agree to a Contributor License Agreement (CLA).

<!-- TODO(owner): link the CLA text here, and say how a contributor signs it. -->
The CLA text will be linked here.

Before you open a pull request:

```sh
swift build
swift test
```

Keep each pull request to one change, and say in it how you checked that the
change works. For a change to what a window looks like or how it behaves, a
run against the mock host (`Scripts/mock-test.sh`) or a description of a test
with two Macs helps.
