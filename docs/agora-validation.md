# Agora startup validation

Implementation: `c12-v1.8.1`, alongside Agora `main`. C12's existing `main`
has a different, unreleased upstream base; this change does not merge that
base into the installed 1.8.1 fork.

Completed checks:

- `sh scripts/test-agora-service-client.sh`: 17 runtime checks, including
  native configuration, Finder's tool PATH, versioned catalog validation,
  stable view keys, typed descriptor serialization, registry identity,
  read-only command construction, a real subprocess client and shell quoting.
- Agora `python3 test/desktop.py`: 10 checks. Six concurrent clients create
  exactly one service; subsequent callers reuse it. Retained participants
  are catalogued without capabilities; viewers follow replacement logs;
  closing them leaves the service running. Historical markets are not started.
  Report: `../agora/.agora/desktop-1795158147922507000/report.json`.
- Agora `scripts/check`: the existing 47 adapter checks and 44 kernel policy
  examples pass with the desktop commands compiled in.
- C12's full Release application builds for native arm64 under
  `scripts/with-build-lock.sh`. The universal incremental attempt encountered
  an x86_64 SwiftDriver failure without a diagnostic; that architecture is not
  certified by this validation. Existing Ghostty/browser warnings remain.

The isolated live test uses a separately signed bundle, its own socket and
preferences, a real retained/stopped model-free Pantheon market, and a private
Agora registry. All 16 live checks now pass, including automatic creation of
the Agora group and its four views; selection of an ungrouped home terminal;
the **Agora backend** workspace and **Agora service** tab names; live terminal
output; duplicate prevention; native workspace/group identity reuse after a
restart and preferences-cache loss; and restored terminals following new
output. C12 leaves the service running, and stopped markets stay stopped.
No model calls are made. Report:
`.build/agora-startup-1795198792985441000/report.json`.

The earlier locked-display blocker is resolved. An unlocked display is still
required for Ghostty terminal allocation. To rerun:

```sh
python3 tests/agora_startup.py --app "$HOME/Library/Developer/Xcode/DerivedData/c12-release/Build/Products/Release/c11.app"
```

This checks native group/workspace ID reuse even after deleting only the
test bundle's preferences binding, then verifies that restored observer
terminals follow newly appended output. It makes no model calls and never
targets the installed C12/C11 app.

The built update is installed and reopened at `/Applications/c12.app`.
The previous app is preserved under
`.build/c12-before-agora-1795159979990651000.app` for rollback.
