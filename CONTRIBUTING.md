# Contributing

Issues are welcome: bugs, rough edges and ideas. Say what you did, what you expected and what happened. Pull requests are welcome too. For anything big, open an issue first so we can agree on it.

## Build and test

You need macOS 26, Xcode with the macOS 26 SDK, and [xcodegen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open Valet.xcodeproj
```

To build with your own Apple team, put your team ID in `Config/Signing.local.xcconfig`. That file is not committed. `Config/Signing.xcconfig` holds the defaults.

Run the tests for the core library:

```sh
cd ValetCore && swift test
```

Keep the tests passing. Add a test for new logic in `ValetCore`.

## Style

- Plain English in the interface. Short sentences. Say what will happen.
- No green. Valet's look is cream, ink and milk chocolate.
- One primary button per screen.
- Anything that changes a file goes through the app's checks, the journal and Undo. Delete means Trash.
- Commit messages: plain, imperative, one line. For example "Fix duplicate finder size limit".
